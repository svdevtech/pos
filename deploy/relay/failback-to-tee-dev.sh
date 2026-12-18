#!/usr/bin/env bash
# Bring the live POS back from the relay VPS to tee-dev once power/hardware is good again.
# Run ON tee-dev when the shops are closed:
#   bash /data/pos/src/deploy/relay/failback-to-tee-dev.sh
#
# The relay's database is the real one at this point — tee-dev's copy is stale and gets
# replaced. A safety dump of the stale copy is taken first anyway.
set -euo pipefail
BASE=/data/pos
REL="ssh -o ConnectTimeout=8 root@123.253.61.101"
RCOMPOSE="docker compose -f /data/pos/src/deploy/relay/docker-compose.relay.yml --env-file /data/pos/.env"
LCOMPOSE="docker compose -f $BASE/src/deploy/docker-compose.yml --env-file $BASE/.env"
STAMP=$(date +%Y%m%d-%H%M%S)

echo "== 0. the relay must be the one serving right now"
$REL "bash /data/pos/src/deploy/relay/pos-switch.sh status"
read -r -p "   continue and move the day's data back to tee-dev? [yes/NO] " ok
[ "$ok" = "yes" ] || { echo "aborted"; exit 1; }

echo "== 1. close the till on the relay (database stays up for the dump)"
$REL "$RCOMPOSE stop web api"

echo "== 2. dump the day's database from the relay"
$REL "docker exec -i pos-postgres-1 pg_dump -U pos -d pos --format=custom" > "$BASE/backups/failback-$STAMP.dump"
ls -lh "$BASE/backups/failback-$STAMP.dump"
[ -s "$BASE/backups/failback-$STAMP.dump" ] || { echo "!! empty dump — aborting, the relay keeps serving"; exit 1; }

echo "== 3. safety dump of the stale copy on tee-dev, then replace it"
$LCOMPOSE up -d postgres && sleep 8
$LCOMPOSE exec -T postgres pg_dump -U pos -d pos --format=custom | gzip > "$BASE/backups/stale-before-failback-$STAMP.dump.gz"
$LCOMPOSE exec -T postgres psql -U pos -d postgres -c 'DROP DATABASE IF EXISTS pos' -c 'CREATE DATABASE pos OWNER pos'

echo "== 4. restore the day's data onto tee-dev"
time $LCOMPOSE exec -T postgres pg_restore -U pos -d pos --no-owner < "$BASE/backups/failback-$STAMP.dump"

echo "== 5. start the stack on tee-dev"
$LCOMPOSE up -d && sleep 15 && $LCOMPOSE ps --format '{{.Service}} {{.Status}}'
curl -fsS "http://localhost:$(grep -E '^API_PORT' $BASE/.env | cut -d= -f2)/health"; echo

echo "== 6. the public tunnel must be back up before switching"
systemctl is-active pos-tunnel || sudo systemctl start pos-tunnel
$REL "ss -ltn | grep -q ':9111' " || { echo "!! the tunnel from tee-dev is not holding 9111 on the relay — fix it before switching"; exit 1; }

echo "== 7. point the public site back at tee-dev"
$REL "bash /data/pos/src/deploy/relay/pos-switch.sh tee-dev"
sleep 3
curl -fsS -o /dev/null -w "https://t-pos.tdev2022.com → HTTP %{http_code}\n" https://t-pos.tdev2022.com/login || echo "!! public check failed"

echo "== 8. shut the relay stack down and stop its backup cron"
$REL "$RCOMPOSE down; rm -f /etc/cron.d/pos-relay-backup"
echo
echo "== done. tee-dev is live again."
echo "   The relay still holds its copy at /data/pos/pgdata — delete it only after a day of"
echo "   normal trading confirms nothing is missing:  rm -rf /data/pos/pgdata/*"
