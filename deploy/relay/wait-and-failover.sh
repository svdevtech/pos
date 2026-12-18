#!/usr/bin/env bash
# Wait for a quiet moment in the small hours, then move the live POS to the relay.
# Runs ON tee-dev so it does not depend on anyone's laptop staying awake:
#   nohup setsid bash /data/pos/src/deploy/relay/wait-and-failover.sh >/dev/null 2>&1 &
# Conditions: Bangkok clock inside START-END and no sale anywhere for QUIET seconds.
# Cancel it with: pkill -f wait-and-failover.sh
BASE=/data/pos
LOG="$BASE/backups/failover-watch.log"
START=${START:-15}      # 00:15 Bangkok
END=${END:-430}         # 04:30 Bangkok — the shops start selling at 05:34
QUIET=${QUIET:-1200}    # 20 minutes without a bill
Q="select coalesce(extract(epoch from now()-max(created_at))::int, 999999) || '|' || to_char(now() at time zone 'Asia/Bangkok','HH24MI') from sales"

echo "== watching from $(TZ=Asia/Bangkok date '+%F %H:%M:%S') (window $START-$END, quiet ${QUIET}s)" >> "$LOG"
for _ in $(seq 1 480); do
  out=$(docker exec -i pos-postgres-1 psql -U pos -d pos -tAc "$Q" 2>/dev/null | tr -d '[:space:]')
  secs=${out%%|*}; hhmm=${out##*|}
  if [ -n "$secs" ] && [ -n "$hhmm" ]; then
    mins=$((10#$hhmm))
    echo "$(TZ=Asia/Bangkok date '+%H:%M:%S') quiet=${secs}s clock=${hhmm}" >> "$LOG"
    if [ "$secs" -ge "$QUIET" ] 2>/dev/null && [ "$mins" -ge "$START" ] && [ "$mins" -le "$END" ]; then
      echo "== quiet for ${secs}s at ${hhmm} — moving the live system to the relay" >> "$LOG"
      bash "$BASE/src/deploy/relay/failover-to-relay.sh" >> "$LOG" 2>&1
      echo "== failover script exit=$?" >> "$LOG"
      exit 0
    fi
  else
    echo "$(TZ=Asia/Bangkok date '+%H:%M:%S') could not read the database (will retry)" >> "$LOG"
  fi
  sleep 120
done
echo "== window passed without a quiet moment — nothing was changed" >> "$LOG"
exit 1
