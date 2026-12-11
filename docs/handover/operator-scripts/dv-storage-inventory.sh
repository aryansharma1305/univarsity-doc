#!/bin/bash
# Docversity VPS storage inventory — READ ONLY.
# Run as: sudo bash /tmp/dv-storage-inventory.sh [--require-gib N]
#
# Reports free space, Docker usage, release directories, backups, and which images are protected
# (running, previous releases still referenced by a compose snapshot, or named in a prepared
# deploy.env). Anything left over is listed as a *proposal* for a separately reviewed cleanup.
#
# It deletes nothing. It runs no prune. It touches no volume, backup or image.
# Sizes and counts only — no student data, no secrets.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

REQUIRE_GIB=0
[ "${1:-}" = "--require-gib" ] && REQUIRE_GIB=${2:-0}

P=docversity-university-407e5ed2
OPT=/opt/docversity

step() { echo; echo "=== $*"; }

step "1. filesystem"
df -h / | tail -1 | sed 's/^/root: /'
df -i / | tail -1 | sed 's/^/inodes: /'
ROOT_FREE_GIB=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
ROOT_PCT=$(df -P / | awk 'NR==2 {sub("%","",$5); print $5}')
echo "free: ${ROOT_FREE_GIB}GiB, used: ${ROOT_PCT}%"
DATA_ROOT=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)
echo "docker data root: $DATA_ROOT"
[ "$DATA_ROOT" = "/" ] || df -h "$DATA_ROOT" 2>/dev/null | tail -1 | sed 's/^/docker fs: /'

step "2. docker usage"
docker system df -v 2>/dev/null | sed -n '1,/^Containers space usage/p' | head -40

step "3. images on this host"
docker images --format '{{.ID}}\t{{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedSince}}' | sort -k2 | column -t -s"$(printf '\t')"
echo "total images: $(docker images -q | wc -l)"

step "4. protected images (never remove any of these)"
PROTECTED=$(mktemp); trap 'rm -f "$PROTECTED" "$ALL" "$SPARE" 2>/dev/null || true' EXIT
# a. images of every running container, in every project on this host
docker ps -q | xargs -r docker inspect -f '{{.Image}}' >> "$PROTECTED"
# b. images named by any compose snapshot kept for rollback
find "$OPT" -maxdepth 3 -name 'compose*.json' -print0 2>/dev/null | while IFS= read -r -d '' f; do
  python3 - "$f" <<'PY' >> "$PROTECTED" || true
import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: raise SystemExit
for s in (d.get('services') or {}).values():
    if isinstance(s, dict) and s.get('image'): print(s['image'])
PY
done
# c. images named by a prepared or past release env file
find "$OPT" -maxdepth 3 -name '*.env' -print0 2>/dev/null | xargs -0 -r grep -hoE 'sha256:[0-9a-f]{64}' >> "$PROTECTED" || true
sort -u "$PROTECTED" -o "$PROTECTED"
echo "protected image references: $(wc -l < "$PROTECTED")"
while read -r ref; do
  [ -n "$ref" ] || continue
  docker image inspect -f '{{.Id}} {{if .RepoTags}}{{index .RepoTags 0}}{{else}}<untagged>{{end}} {{.Size}}B' "$ref" 2>/dev/null \
    || echo "$ref MISSING  <-- a rollback target is not on this host"
done < "$PROTECTED"

step "5. images not protected (PROPOSAL ONLY — nothing is removed)"
ALL=$(mktemp); SPARE=$(mktemp)
docker images -q --no-trunc | sort -u > "$ALL"
# Resolve every protected reference to its image ID before comparing.
: > "$SPARE"
while read -r ref; do
  [ -n "$ref" ] || continue
  docker image inspect -f '{{.Id}}' "$ref" 2>/dev/null >> "$SPARE" || true
done < "$PROTECTED"
sort -u "$SPARE" -o "$SPARE"
comm -23 "$ALL" "$SPARE" | while read -r id; do
  [ -n "$id" ] || continue
  docker image inspect -f '{{.Id}} {{if .RepoTags}}{{join .RepoTags ","}}{{else}}<untagged>{{end}} {{.Created}} {{.Size}}B' "$id"
done | sort -k3 | sed 's/^/candidate: /'
n=$(comm -23 "$ALL" "$SPARE" | grep -c . || true)
echo "unprotected images: $n"
echo "These are a PROPOSAL. Review each line against the release record before any removal, and"
echo "remove them one by one with 'docker image rm <id>' — never 'docker system prune' or '-a'."

step "6. release directories"
du -sh "$OPT"/release-* 2>/dev/null | sort -k2 || echo "none"

step "7. backups (never delete from this script)"
find "$OPT" -maxdepth 3 -type d -name '20*' -printf '%TY-%Tm-%Td %p\n' 2>/dev/null | sort | tail -20 || true
du -sh "$OPT"/backups 2>/dev/null || true
echo "backup pruning has its own reviewed script: deploy/ops/backup/prune-backups.sh"

step "8. volumes (listed only; never removed)"
docker volume ls --format '{{.Driver}}\t{{.Name}}' | sort
echo "project volumes in use: $(docker ps -a --filter "label=com.docker.compose.project=$P" -q | xargs -r docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}' | tr ' ' '\n' | grep -c . || true)"

step "9. verdict"
echo "free: ${ROOT_FREE_GIB}GiB; required for this run: ${REQUIRE_GIB}GiB"
if [ "$REQUIRE_GIB" -gt 0 ] && [ "$ROOT_FREE_GIB" -lt "$REQUIRE_GIB" ]; then
  echo "INSUFFICIENT DISK — do not start the release preparation."
  echo "Use section 5 to build a reviewed, itemised cleanup plan; run no broad prune."
  exit 1
fi
echo "INVENTORY COMPLETE — nothing was changed, removed or pruned"
