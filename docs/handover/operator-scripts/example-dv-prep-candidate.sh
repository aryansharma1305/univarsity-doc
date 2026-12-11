#!/bin/bash
# Docversity release candidate (PR #72 guided certificate issuance, #73 university admission-letter
# format with the QR inside the PDF, #74 dashboard activity feed removed). NO migrations: 30 stays 30.
# PREPARATION ONLY. Run as: sudo bash /tmp/dv-prep-candidate.sh
# Does: stage + verify artifact, docker load (adds images only), record the current production images
# as the rollback target, fresh capture, isolated DB restore, isolated MinIO restore, schema check on
# the restored copy, policy/student fingerprints, disk gate, deploy precheck.
# Never: compose up/down, container switch, production migration, prune, rm images.
#
# Fill in SHA, ZIP_DIGEST and EXPECT from the CI artifact of the merge commit before running; the
# script aborts while they are placeholders. Everything else is derived on the host.
set -euo pipefail
umask 077
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

# ---- fill in from the release's CI run (artifact docversity-linux-amd64-<sha>) -------------------
SHA=FILL_40_CHAR_MERGE_COMMIT
ZIP_DIGEST=FILL_GITHUB_ARTIFACT_ZIP_SHA256
RUN_ID=FILL_GITHUB_ACTIONS_RUN_ID
declare -A EXPECT=([api]=FILL_sha256:...
                   [web]=FILL_sha256:...
                   [tools]=FILL_sha256:...
                   [worker]=FILL_sha256:...)
OLD=/opt/docversity/release-ec2a7ff          # directory of the release currently in production
# -------------------------------------------------------------------------------------------------

REL=${SHA:0:7}
D=/opt/docversity/release-$REL
SRC=/home/dvops/release-$REL
P=docversity-university-407e5ed2
U=/opt/docversity/university-2efcea18-20261114/university
EXPECT_BEFORE=30
MIGRATIONS_ADDED=0
LATEST_MIGRATION=20261203090000_student_nationality
MIN_FREE_GIB=8

# First run for a release: use --discover. It verifies the artifact and loads the images
# (additive only), prints the engine image IDs as release.env, and stops. Paste those four
# values into EXPECT and run again without --discover for the full preparation.
DISCOVER=0
[ "${1:-}" = "--discover" ] && DISCOVER=1

case "$SHA$ZIP_DIGEST$RUN_ID" in
  *FILL*) echo "ABORT: fill in SHA, ZIP_DIGEST and RUN_ID from the CI artifact"; exit 1;;
esac
if [ "$DISCOVER" = 0 ]; then
  case "${EXPECT[api]}${EXPECT[web]}${EXPECT[tools]}${EXPECT[worker]}" in
    *FILL*) echo "ABORT: EXPECT is unfilled. Run once with --discover, then paste the four"
            echo "       engine image IDs it prints into EXPECT and run again."; exit 1;;
  esac
fi
[ "${#SHA}" = 40 ] || { echo "ABORT: SHA must be the full 40-character merge commit"; exit 1; }
[ -d "$OLD" ] || { echo "ABORT: $OLD does not exist — set OLD to the release directory now in production"; exit 1; }

step() { echo; echo "=== $*"; }
running() { docker ps -q --no-trunc | sort | sha256sum | cut -c1-16; }
svc() { docker ps -q --no-trunc --filter "label=com.docker.compose.project=$P" --filter "label=com.docker.compose.service=$1"; }
BEFORE=$(running)

step "0. production services and the rollback target"
docker ps --filter "label=com.docker.compose.project=$P" --format '{{.Names}} {{.Status}}' | sort
docker ps --format '{{.Names}} {{.Status}}' | grep -c "(healthy)" | sed 's/^/healthy containers: /'
# The rollback target is whatever production runs right now; it is never typed in by hand.
PREV_API=$(docker inspect -f '{{.Image}}' "$(svc api)")
PREV_WEB=$(docker inspect -f '{{.Image}}' "$(svc uniweb-407e5ed2)")
PREV_WORKER=$(docker inspect -f '{{.Image}}' "$(svc worker)")
echo "rollback target: api=$PREV_API web=$PREV_WEB (worker stays on $PREV_WORKER)"
[ -n "$PREV_API" ] && [ -n "$PREV_WEB" ] || { echo "ABORT: could not read the running api/web images"; exit 1; }

step "1. disk gate (not assumed from the previous release)"
df -h / /var/lib/docker 2>/dev/null | sed '1!b' ; df -h / | tail -1
FREE_GIB=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
echo "free on /: ${FREE_GIB}GiB (minimum for this release: ${MIN_FREE_GIB}GiB)"
[ "$FREE_GIB" -ge "$MIN_FREE_GIB" ] || { echo "ABORT: not enough free disk for the artifact, image load and backup"; exit 1; }
docker system df

step "2. stage artifact"
mkdir -p "$D"; chmod 700 "$D"
[ -f "$D/artifact.zip" ] || install -m 600 -o root -g root "$SRC/artifact.zip" "$D/artifact.zip"
got=$(sha256sum "$D/artifact.zip" | cut -d' ' -f1)
[ "$got" = "$ZIP_DIGEST" ] || { echo "ABORT: zip sha256 $got != GitHub artifact digest"; exit 1; }
echo "zip sha256 matches GitHub artifact $RUN_ID digest"
rm -rf "$D/release"; python3 - "$D" <<'PY'
import zipfile,pathlib,sys
d=pathlib.Path(sys.argv[1]); z=zipfile.ZipFile(d/'artifact.zip')
for i in z.infolist():
    p=pathlib.PurePosixPath(i.filename); assert not p.is_absolute() and '..' not in p.parts, i.filename
z.extractall(d/'release')
PY
(cd "$D/release" && sha256sum -c SHA256SUMS)
python3 -c "import json;m=json.load(open('$D/release/images.json'));assert m['commit']=='$SHA',m['commit'];assert m['architecture']=='linux/amd64';print('images.json commit',m['commit'],m['architecture'])"
# Every image in the artifact must be linux/amd64, and the manifest must name this run.
# images.json records the *index* identity of each image ("id"); the engine reports its own
# config digest after loading, so EXPECT is compared later against the loaded images, never
# against this file.
python3 - "$D/release/images.json" "$SHA" "$RUN_ID" <<'PY'
import json,sys
d=json.load(open(sys.argv[1])); sha,run=sys.argv[2],sys.argv[3]
assert d["commit"]==sha, f"images.json commit {d['commit']} != {sha}"
assert str(d["runId"])==run, f"images.json runId {d['runId']} != {run}"
assert d["architecture"]=="linux/amd64", d["architecture"]
for role in ("api","web","tools","worker"):
    i=d["images"][role]
    assert i["architecture"]=="amd64" and i["os"]=="linux", f"{role}: {i['os']}/{i['architecture']}"
    print(f"  images.json {role}: {i['id']}  ({i['os']}/{i['architecture']})")
print("images.json: commit, run and linux/amd64 confirmed for all four images")
PY
# rehearsal.json is CI's own evidence that this exact artifact was load- and rollback-tested.
python3 - "$D/release/rehearsal.json" "$SHA" "$EXPECT_BEFORE" <<'PY'
import json,sys
d=json.load(open(sys.argv[1])); sha,expect=sys.argv[2],int(sys.argv[3])
assert d["commit"]==sha, d["commit"]
fin,failed=(int(x) for x in d["migrations"].split("|"))
assert fin==expect and failed==0, d["migrations"]
for k in ("brokenImageRefused","failedProxyStayedStopped","retainedImageIdsRestored",
          "tableFingerprintsEqual","privateObjectsReadable","productionSmokePassed"):
    assert d[k] is True, k
print(f"rehearsal.json: {fin} migrations, 0 failed; rollback by exact image ID rehearsed and passed")
PY

step "3. scripts, verify + load"
for f in vps-deploy-portal.sh vps-capture.sh vps-restore-test.sh; do install -m 700 "$OLD/$f" "$D/$f"; done
echo "migrations: none in this release (packages/database identical to ec2a7ff)"
# Each release needs its own pre-release compose snapshot: an earlier snapshot name would roll back
# to the wrong images.
sed -i -e "s/compose\\.pre-release-[0-9a-f]*\\.json/compose.pre-release-$REL.json/" \
       -e 's/\$((EXPECT_BEFORE + 1))/$((EXPECT_BEFORE + MIGRATIONS_ADDED))/g' "$D/vps-deploy-portal.sh"
grep -q "compose.pre-release-$REL.json" "$D/vps-deploy-portal.sh" && ! grep -q 'EXPECT_BEFORE + 1' "$D/vps-deploy-portal.sh" \
  || { echo "ABORT: deploy script patch failed"; exit 1; }
[ ! -e "$U/compose.pre-release-$REL.json" ] || { echo "ABORT: snapshot for this release already exists"; exit 1; }
echo "deploy script: snapshot compose.pre-release-$REL.json, expects +$MIGRATIONS_ADDED migrations"
T=$(awk '$2=="images.tar.gz"{print $1}' "$D/release/SHA256SUMS"); J=$(awk '$2=="images.json"{print $1}' "$D/release/SHA256SUMS")
python3 - "$OLD/verify-classic-release.py" "$D/verify-classic-release.py" "$SHA" "$T" "$J" <<'PY'
import re,sys
src,dst,sha,t,j=sys.argv[1:]; s=open(src).read()
s=re.sub(r"SHA='[0-9a-f]{40}'",f"SHA='{sha}'",s,count=1)
s=re.sub(r"PINS=\{'images.tar.gz':'[0-9a-f]+',\n(\s+)'images.json':'[0-9a-f]+'\}",lambda m:f"PINS={{'images.tar.gz':'{t}',\n{m.group(1)}'images.json':'{j}'}}",s)
assert sha in s and t in s and j in s; open(dst,'w').write(s)
PY
(cd "$D" && python3 verify-classic-release.py --release release --output classic 2>&1 | tail -1)
docker load -i "$D/release/images.tar.gz" </dev/null | tail -4
(cd "$D" && python3 verify-classic-release.py --release release --output classic-engine --verify-engine 2>&1 | tail -1)
python3 - "$D" <<'PY'
import json,sys
d=sys.argv[1]; m=json.load(open(f'{d}/classic-engine/classic-image-mapping.json'))['images']
open(f'{d}/release.env','w').write(''.join(f'NEW_{k.upper()}={m[k]["configID"]}\n' for k in ('api','web','tools','worker')))
PY
cat "$D/release.env"
if [ "$DISCOVER" = 1 ]; then
  for k in api web tools worker; do
    v=$(sed -n "s/^NEW_${k^^}=//p" "$D/release.env")
    docker image inspect -f "$k {{.Id}} {{.Architecture}} user={{.Config.User}}" "$v"
  done
  echo
  echo "DISCOVER COMPLETE — images loaded, nothing else changed. Review the four values above,"
  echo "paste them into EXPECT at the top of this script, and run it again without --discover."
  exit 0
fi
for k in api web tools worker; do
  v=$(sed -n "s/^NEW_${k^^}=//p" "$D/release.env")
  [ "$v" = "${EXPECT[$k]}" ] || {
    echo "ABORT: $k loaded $v != expected ${EXPECT[$k]}"
    echo "  If EXPECT was copied from images.json, note that the engine reports its own config"
    echo "  digest. Re-run with --discover, review the printed values, and re-pin EXPECT."
    exit 1; }
  docker image inspect -f "$k {{.Id}} {{.Architecture}} user={{.Config.User}}" "$v"
done
echo "loaded image IDs = CI-recorded config digests for $REL (worker image loaded but NOT deployed:"
echo "  apps/worker, deploy/ and packages/database are byte-identical to ec2a7ff in this release)"

step "4. fresh capture"
BK=$(sh "$D/vps-capture.sh" | tee /dev/stderr | tail -1)
[ -f "$BK/database.dump" ] || { echo "ABORT: capture failed"; exit 1; }
(cd "$BK" && python3 -c "
import json,hashlib
m=json.load(open('manifest.json')); bad=[f for f,h in m.items() if hashlib.sha256(open(f,'rb').read()).hexdigest()!=h]
print('manifest verified:',len(m),'files, mismatches:',len(bad)); assert not bad")
echo "BACKUP_DIR=$BK" > "$D/backup.env"

step "5. isolated database restore"
sh "$D/vps-restore-test.sh" "$BK"

step "6. restored copy: schema already at this release's $EXPECT_BEFORE migrations"
IMG=$(docker inspect -f '{{.Config.Image}}' $P-postgres-1); N=dv-migtest-$$
docker run -d --rm --name $N --network none -e POSTGRES_PASSWORD=migration-test-only -e POSTGRES_USER=docversity_owner -e POSTGRES_DB=docversity_university "$IMG" >/dev/null </dev/null
trap 'docker rm -f $N >/dev/null 2>&1 || true' EXIT
i=0; until docker exec $N pg_isready -U docversity_owner -d docversity_university >/dev/null 2>&1 </dev/null; do i=$((i+1)); [ $i -lt 60 ]; sleep 1; done; sleep 2
docker exec -i $N pg_restore --no-owner --no-acl -U docversity_owner -d docversity_university --exit-on-error < "$BK/database.dump"
q(){ docker exec -i $N psql -v ON_ERROR_STOP=1 -U docversity_owner -d docversity_university -Atq "$@"; }
m=$(q -c "select 'finished='||count(*) filter (where finished_at is not null)||' failed='||count(*) filter (where finished_at is null or rolled_back_at is not null) from _prisma_migrations" </dev/null)
echo "restored migrations: $m (expect finished=$EXPECT_BEFORE failed=0)"
[ "$m" = "finished=$EXPECT_BEFORE failed=0" ] || { echo "ABORT: restored schema is not at $EXPECT_BEFORE migrations"; exit 1; }
last=$(q -c "select migration_name from _prisma_migrations order by migration_name desc limit 1" </dev/null)
echo "latest migration: $last"; [ "$last" = "$LATEST_MIGRATION" ] || { echo "ABORT: unexpected latest migration"; exit 1; }
# This release adds no migration, so the new images must run against exactly this schema.
docker rm -f $N >/dev/null; trap - EXIT

step "7. isolated MinIO restore of $BK/objects"
IMGM=$(python3 -c "import json;print(json.load(open('$U/compose.json'))['services']['storage-tools']['image'])")
W=$(mktemp -d /opt/docversity/minio-restore-test.XXXXXX); NM=dv-minio-restore-$$
trap 'docker rm -f $NM >/dev/null 2>&1 || true; rm -rf "$W"' EXIT
cp -a "$BK/objects" "$W/src"; chmod -R a+rX "$W/src"; mkdir -m 777 "$W/data" "$W/out"
docker run -d --rm --name $NM --network none -v "$W/data:/data" -v "$W/src:/src:ro" -v "$W/out:/out" \
  -e MINIO_ROOT_USER=restoretest -e MINIO_ROOT_PASSWORD=restore-test-only-$$ --entrypoint minio "$IMGM" server /data --address 127.0.0.1:9000 >/dev/null
mcx() { docker exec -e MC_CONFIG_DIR=/tmp/.mc -e "MC_HOST_t=http://restoretest:restore-test-only-$$@127.0.0.1:9000" $NM mc "$@"; }
i=0; until mcx ready t >/dev/null 2>&1; do i=$((i+1)); [ $i -lt 60 ] || { echo "minio not ready"; exit 1; }; sleep 1; done
mcx mb --quiet t/restore >/dev/null; mcx mirror --quiet /src t/restore >/dev/null; mcx mirror --quiet t/restore /out >/dev/null
src=$(find "$W/src" -type f | wc -l); bad=$(cd "$BK/objects" && find . -type f | while read -r f; do cmp -s "$f" "$W/out/$f" || echo x; done | wc -l)
prod=$(docker compose -p $P -f $U/compose.json --profile operator run --rm --no-deps storage-tools ls --recursive local/docversity-university 2>/dev/null | wc -l)
echo "objects backup=$src restored-mismatches=$bad production=$prod"
[ "$bad" = 0 ] && [ "$src" = "$prod" ] && echo "MINIO RESTORE: PASS" || { echo "MINIO RESTORE: FAIL"; exit 1; }
docker rm -f $NM >/dev/null; rm -rf "$W"; trap - EXIT

step "8. production fingerprints (read-only; recorded for the post-release comparison)"
PG=$(svc postgres)
sq() { docker exec -e PGOPTIONS='-c default_transaction_read_only=on' "$PG" psql -U docversity_owner -d docversity_university -Atc "$1" </dev/null; }
{ echo "students=$(sq 'select count(*) from students')"
  echo "registrations=$(sq 'select count(*) from student_registrations')"
  echo "users=$(sq 'select count(*) from users')"
  echo "policies_approved=$(sq "select count(*) from verification_policies where status='APPROVED'")"
  echo "policies_public_disclosure=$(sq "select count(*) from verification_policies where definition ? 'publicDisclosure'")"
  echo "policy_fingerprint=$(sq "select coalesce(md5(string_agg(id::text||':'||status||':'||version, ',' order by id)),'none') from verification_policies")"
  echo "documents_issued=$(sq "select count(*) from certificates where status='ISSUED'")"
  echo "admission_letters_issued=$(sq "select count(*) from certificates where status='ISSUED' and document_type='ADMISSION_LETTER'")"
} | tee "$D/fingerprints.env"
echo "this release changes no policy, no certificate and no student record"
docker compose -p $P -f $U/compose.json --profile operator run --rm --no-deps storage-tools anonymous get local/docversity-university 2>&1 | tail -1

step "9. deploy precheck (read-only)"
{ cat "$D/release.env"
  echo "PREV_API=$PREV_API"
  echo "PREV_WEB=$PREV_WEB"
  echo "EXPECT_BEFORE=$EXPECT_BEFORE"
  echo "MIGRATIONS_ADDED=$MIGRATIONS_ADDED"; } > "$D/deploy.env"
set -a; . "$D/deploy.env"; set +a
bash "$D/vps-deploy-portal.sh" precheck

step "10. disk + safety"
df -h / | tail -1
[ "$BEFORE" = "$(running)" ] && echo "running containers unchanged: yes" || echo "WARNING: running container set changed"
echo "PREP COMPLETE — nothing switched, production migrations not applied"
echo "rollback assets kept: $PREV_API / $PREV_WEB images present, backup $BK, fingerprints $D/fingerprints.env"
