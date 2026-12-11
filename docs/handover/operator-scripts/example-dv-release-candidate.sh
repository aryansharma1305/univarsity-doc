#!/bin/bash
# Production release candidate (PR #72 + #73 + #74); NO migrations (30 stays 30).
# Run ONLY after explicit approval, and only after example-dv-prep-candidate.sh finished cleanly:
#   sudo bash /tmp/dv-release-candidate.sh
# Order: baseline gate -> fresh capture -> precheck -> migrate (no pending; records the snapshot)
#        -> api+web switch (automatic image-only rollback if unhealthy) -> verify -> post-state.
# Never: down, -v, prune, migrate reset/down, DB restore, worker/postgres/redis/minio/proxy changes,
#        payment or verification-policy changes. Prints no secrets.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

SHA=FILL_40_CHAR_MERGE_COMMIT                 # same value as the prep script
case "$SHA" in *FILL*) echo "ABORT: fill in SHA"; exit 1;; esac
[ "${#SHA}" = 40 ] || { echo "ABORT: SHA must be the full 40-character merge commit"; exit 1; }

REL=${SHA:0:7}
D=/opt/docversity/release-$REL
P=docversity-university-407e5ed2
U=/opt/docversity/university-2efcea18-20261114/university
EXPECT_SERVICES=6
EXPECT_MIGRATIONS=30   # unchanged by this release

h() { echo; echo "=== $(date -u +%H:%M:%SZ) $*"; }
svc() { docker ps -q --no-trunc --filter "label=com.docker.compose.project=$P" --filter "label=com.docker.compose.service=$1"; }
img_of() { docker inspect -f '{{.Image}}' "$(svc "$1")"; }
containers() { for c in $(docker ps --filter "label=com.docker.compose.project=$P" --format '{{.Names}}' | sort); do
  docker inspect -f '{{.Name}} {{.Image}} {{if .State.Health}}{{.State.Health.Status}}{{end}} restarts={{.RestartCount}}' "$c"; done; }

h "0. baseline gate"
[ -f "$D/deploy.env" ] && [ -f "$D/backup.env" ] && [ -f "$D/fingerprints.env" ] \
  || { echo "ABORT: $D is not prepared — run the prep script first"; exit 1; }
containers
n=$(docker ps --filter "label=com.docker.compose.project=$P" -q | wc -l)
[ "$n" = "$EXPECT_SERVICES" ] && [ -n "$(docker ps -q --filter name=$P-public-proxy-1)" ] \
  || { echo "ABORT: expected $EXPECT_SERVICES project services + public proxy, got $n"; exit 1; }
set -a; . "$D/deploy.env"; set +a
# The rollback target recorded at preparation must still be exactly what is running now.
[ "$(img_of api)" = "$PREV_API" ] || { echo "ABORT: api is not the prepared rollback target $PREV_API"; exit 1; }
[ "$(img_of uniweb-407e5ed2)" = "$PREV_WEB" ] || { echo "ABORT: web is not the prepared rollback target $PREV_WEB"; exit 1; }
WORKER_BEFORE=$(img_of worker)
[ "$EXPECT_BEFORE" = "$EXPECT_MIGRATIONS" ] && [ "$MIGRATIONS_ADDED" = 0 ] \
  || { echo "ABORT: deploy.env says before=$EXPECT_BEFORE added=$MIGRATIONS_ADDED; this release expects $EXPECT_MIGRATIONS and adds none"; exit 1; }
for i in "$NEW_API" "$NEW_WEB" "$NEW_TOOLS" "$PREV_API" "$PREV_WEB"; do
  docker image inspect -f '{{.Id}} present' "$i" >/dev/null || { echo "ABORT: image $i missing — rollback capability is not intact"; exit 1; }
done
[ ! -e "$U/compose.pre-release-$REL.json" ] || { echo "ABORT: compose.pre-release-$REL.json already exists (earlier attempt?) — stop and review"; exit 1; }
. "$D/backup.env"; PREP_BACKUP=$BACKUP_DIR
(cd "$PREP_BACKUP" && python3 -c "
import json,hashlib
m=json.load(open('manifest.json')); bad=[f for f,h in m.items() if hashlib.sha256(open(f,'rb').read()).hexdigest()!=h]
print('preparation backup retained:',len(m),'files, mismatches:',len(bad)); assert not bad") || { echo "ABORT: preparation backup missing or changed"; exit 1; }
PG0=$(svc postgres)
sq0() { docker exec -e PGOPTIONS='-c default_transaction_read_only=on' "$PG0" psql -U docversity_owner -d docversity_university -Atc "$1" </dev/null; }
# Report only: the university may activate disclosure (two-person approval) before or after this release.
echo "policies approved/publicDisclosure: $(sq0 "select count(*) filter (where status='APPROVED')||'/'||count(*) filter (where definition ? 'publicDisclosure') from verification_policies") (this release changes no policy)"
echo "baseline OK: api/web on the prepared rollback images; new images present; deploy.env pinned; +0 migrations"
BEFORE_OTHERS=$(for s in worker postgres redis minio; do echo "$s $(svc $s) $(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$(svc $s)")"; done; docker inspect -f 'public-proxy {{.Id}} {{.State.StartedAt}} {{.RestartCount}}' $P-public-proxy-1)

h "1. fresh capture"
BK=$(sh "$D/vps-capture.sh" | tee /dev/stderr | tail -1)
(cd "$BK" && python3 -c "
import json,hashlib
m=json.load(open('manifest.json')); bad=[f for f,x in m.items() if hashlib.sha256(open(f,'rb').read()).hexdigest()!=x]
print('manifest verified:',len(m),'files, mismatches:',len(bad)); assert not bad")
echo "pre-release backup: $BK"

h "2. precheck";  (cd "$D" && bash vps-deploy-portal.sh precheck)
h "3. migrate (no pending migrations; records the rollback snapshot)"; (cd "$D" && bash vps-deploy-portal.sh migrate)
SW=0
h "4. switch api + web (auto image rollback on failed health)"; (cd "$D" && bash vps-deploy-portal.sh switch) || SW=$?
[ $SW = 0 ] || echo "SWITCH FAILED rc=$SW — automatic image rollback was attempted; schema kept"
h "5. verify"; (cd "$D" && bash vps-deploy-portal.sh verify) || echo "verify reported a problem"

h "6. post-state"
containers
echo "api=$(img_of api) web=$(img_of uniweb-407e5ed2) worker=$(img_of worker)"
[ "$(img_of api)" = "$NEW_API" ] && [ "$(img_of uniweb-407e5ed2)" = "$NEW_WEB" ] \
  && echo "RELEASE ACTIVE: api/web on the approved $REL images" || echo "NOT ON NEW IMAGES (rolled back?)"
[ "$(img_of worker)" = "$WORKER_BEFORE" ] && echo "worker image unchanged (this release changes no worker code)" || echo "WARNING: the worker image changed"
AFTER_OTHERS=$(for s in worker postgres redis minio; do echo "$s $(svc $s) $(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$(svc $s)")"; done; docker inspect -f 'public-proxy {{.Id}} {{.State.StartedAt}} {{.RestartCount}}' $P-public-proxy-1)
[ "$BEFORE_OTHERS" = "$AFTER_OTHERS" ] && echo "worker/postgres/redis/minio/public-proxy untouched (same IDs, start times, restarts)" || { echo "WARNING: an unchanged service changed:"; diff <(echo "$BEFORE_OTHERS") <(echo "$AFTER_OTHERS") || true; }
PG=$(svc postgres)
sq() { docker exec -e PGOPTIONS='-c default_transaction_read_only=on' "$PG" psql -U docversity_owner -d docversity_university -Atc "$1" </dev/null; }
echo "migrations finished=$(sq "select count(*) from _prisma_migrations where finished_at is not null") failed=$(sq "select count(*) from _prisma_migrations where finished_at is null or rolled_back_at is not null") (expect finished=$EXPECT_MIGRATIONS failed=0)"
echo "latest migration: $(sq "select migration_name from _prisma_migrations order by migration_name desc limit 1")"

h "7. records unchanged by this release"
students=; documents_issued=; policy_fingerprint=
# shellcheck source=/dev/null
. "$D/fingerprints.env"
[ -n "$students" ] && [ -n "$policy_fingerprint" ] || { echo "ABORT: fingerprints.env is incomplete"; exit 1; }
now_students=$(sq 'select count(*) from students')
now_policy=$(sq "select coalesce(md5(string_agg(id::text||':'||status||':'||version, ',' order by id)),'none') from verification_policies")
now_issued=$(sq "select count(*) from certificates where status='ISSUED'")
echo "students before=$students now=$now_students"
echo "issued documents before=$documents_issued now=$now_issued"
echo "policy fingerprint before=$policy_fingerprint now=$now_policy"
[ "$now_students" -ge "$students" ] || echo "WARNING: fewer students than before the release — investigate before accepting"
[ "$now_policy" = "$policy_fingerprint" ] && echo "verification policies identical" || echo "NOTE: a policy changed during the window (staff action, not this release) — confirm with the university"
echo "students=$now_students registrations=$(sq 'select count(*) from student_registrations') users=$(sq 'select count(*) from users')"
h "done (switch rc=$SW)"
