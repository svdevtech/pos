#!/usr/bin/env bash
# Point https://t-pos.tdev2022.com at either the tunnel from tee-dev or the failover stack
# running on the relay itself. Run ON the relay as root:
#   bash pos-switch.sh status    # which one is live now
#   bash pos-switch.sh relay     # serve from the relay's own containers (127.0.0.1:9112)
#   bash pos-switch.sh tee-dev   # back to the tunnel from tee-dev (127.0.0.1:9111)
# The config is validated before reload; on a bad config the previous file is restored.
set -euo pipefail
VHOST=/etc/nginx/sites-available/t-pos.tdev2022.com
[ -f "$VHOST" ] || { echo "!! $VHOST not found"; exit 1; }

case "${1:-}" in
  relay)   PORT=9112 ;;
  tee-dev) PORT=9111 ;;
  status)
    echo "live target: $(grep -oE 'proxy_pass http://127\.0\.0\.1:[0-9]+' "$VHOST" | head -1)"
    echo "9111 = tunnel from tee-dev | 9112 = failover stack on this relay"
    ss -ltn | grep -E ':(9111|9112)' || echo "neither port is listening"
    exit 0 ;;
  *) echo "usage: $0 relay|tee-dev|status"; exit 2 ;;
esac

BAK="$VHOST.bak-$(date +%Y%m%d-%H%M%S)"
cp -a "$VHOST" "$BAK"
sed -i -E "s#proxy_pass http://127\.0\.0\.1:[0-9]+;#proxy_pass http://127.0.0.1:$PORT;#" "$VHOST"

if ! nginx -t 2>&1 | tail -2; then
  echo "!! nginx config invalid — restoring $BAK"
  cp -a "$BAK" "$VHOST"
  exit 1
fi
systemctl reload nginx
echo "== t-pos.tdev2022.com now proxies to 127.0.0.1:$PORT (backup: $BAK)"
curl -fsS -o /dev/null -w "local check: HTTP %{http_code}\n" "http://127.0.0.1:$PORT/" || echo "!! nothing answering on $PORT yet"
