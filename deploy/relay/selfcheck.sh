#!/usr/bin/env bash
# Runs on the relay every 15 minutes. Does nothing while tee-dev is the live system; once the
# public name points at the relay's own stack it checks the real address and, if the site is not
# answering, brings the stack back up and records what happened. Insurance for a day when the
# office is dark and nobody can log in to tee-dev.
LOG=/data/pos/backups/selfcheck.log
VHOST=/etc/nginx/sites-available/t-pos.tdev2022.com
C="docker compose -f /data/pos/src/deploy/relay/docker-compose.relay.yml --env-file /data/pos/.env"

grep -q 'proxy_pass http://127.0.0.1:9112;' "$VHOST" 2>/dev/null || exit 0   # tee-dev's day, stay out of it

code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 https://t-pos.tdev2022.com/login || echo 000)
state=$($C ps --format '{{.Service}}:{{.State}}' 2>/dev/null | tr '\n' ' ')
echo "$(date '+%F %H:%M:%S') public=$code  $state" >> "$LOG"

if [ "$code" != "200" ]; then
  echo "  !! the shops cannot reach the till — starting the stack again" >> "$LOG"
  $C up -d >> "$LOG" 2>&1
  sleep 25
  after=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 https://t-pos.tdev2022.com/login || echo 000)
  echo "  -> after the repair: public=$after" >> "$LOG"
fi
