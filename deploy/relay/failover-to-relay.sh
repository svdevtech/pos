#!/usr/bin/env bash
# Move the live POS from tee-dev to the relay VPS (planned outage, hardware work).
# Run ON tee-dev while it is still up and the shops are closed:
#   bash /data/pos/src/deploy/relay/failover-to-relay.sh
#
# Order matters: the till is stopped FIRST, so no sale can land on tee-dev after the dump
# is taken. There is only ever one database open for business.
set -euo pipefail
BASE=/data/pos
REL="ssh -o ConnectTimeout=8 root@123.253.61.101"
RCOMPOSE="docker compose -f /data/pos/src/deploy/relay/docker-compose.relay.yml --env-file /data/pos/.env"
LCOMPOSE="docker compose -f $BASE/src/deploy/docker-compose.yml --env-file $BASE/.env"
STAMP=$(date +%Y%m%d-%H%M%S)

# If any step fails the shops must not be left without a till: put tee-dev back in service
# and leave the public name where it was. Nothing has been written on the relay at that point.
ROLLED=0
rollback() {
  [ "$ROLLED" = 1 ] && return 0
  ROLLED=1
  echo "!! a step failed — rolling back so tee-dev serves again"
  $LCOMPOSE up -d >/dev/null 2>&1 || true
  $REL "bash /data/pos/src/deploy/relay/pos-switch.sh tee-dev" >/dev/null 2>&1 || true
  $REL "$RCOMPOSE stop web api" >/dev/null 2>&1 || true
  sleep 5
  curl -fsS -o /dev/null -w "tee-dev is serving again: HTTP %{http_code}\n" https://t-pos.tdev2022.com/login || \
    echo "!! tee-dev is NOT answering — start it by hand: $LCOMPOSE up -d"
}
trap rollback ERR

echo "== 0. checks"
$REL "test -f /data/pos/.env && test -f /data/pos/src/deploy/relay/docker-compose.relay.yml" \
  || { echo "!! relay not prepared — see docs/FAILOVER_RELAY.md"; exit 1; }
$REL "docker image inspect pos-api:latest pos-web:latest >/dev/null" \
  || { echo "!! relay is missing the pos images — ship them first"; exit 1; }

echo "== 1. close the till on tee-dev (web + api stop, database stays up for the dump)"
$LCOMPOSE stop web api

echo "== 2. dump the live database ($STAMP)"
$LCOMPOSE exec -T postgres pg_dump -U pos -d pos --format=custom > "$BASE/backups/failover-$STAMP.dump"
ls -lh "$BASE/backups/failover-$STAMP.dump"

echo "== 3. empty database on the relay"
$REL "$RCOMPOSE up -d postgres && sleep 8 && $RCOMPOSE stop api web 2>/dev/null; docker exec -i pos-postgres-1 psql -U pos -d postgres -c 'DROP DATABASE IF EXISTS pos' -c 'CREATE DATABASE pos OWNER pos'"

echo "== 4. restore onto the relay"
time cat "$BASE/backups/failover-$STAMP.dump" | $REL "docker exec -i pos-postgres-1 pg_restore -U pos -d pos --no-owner"

echo "== 5. start the stack on the relay"
$REL "$RCOMPOSE up -d && sleep 15 && $RCOMPOSE ps --format '{{.Service}} {{.Status}}'"
$REL "curl -fsS http://127.0.0.1:8090/health; echo"

echo "== 6. hourly-ish backups while the relay serves (tee-dev's nightly cron is off)"
$REL "cat > /etc/cron.d/pos-relay-backup <<'CRON'
0 */2 * * * root docker exec pos-postgres-1 pg_dump -U pos -d pos --format=custom | gzip > /data/pos/backups/relay-\$(date +\\%Y\\%m\\%d-\\%H\\%M).dump.gz && find /data/pos/backups -name 'relay-*.dump.gz' -mtime +2 -delete
CRON
chmod 644 /etc/cron.d/pos-relay-backup"

echo "== 7. point the public site at the relay"
$REL "bash /data/pos/src/deploy/relay/pos-switch.sh relay"

echo "== 8. verify the real address"
sleep 3
curl -fsS -o /dev/null -w "https://t-pos.tdev2022.com → HTTP %{http_code}\n" https://t-pos.tdev2022.com/login || echo "!! public check failed"
echo
trap - ERR
echo "== done. The relay is now the live system."
echo "   tee-dev's POS containers are stopped and MUST stay stopped until failback."
echo "   Shops: no change, same address. Failback: deploy/relay/failback-to-tee-dev.sh"
