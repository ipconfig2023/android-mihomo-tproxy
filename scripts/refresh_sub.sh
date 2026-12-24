#!/system/bin/sh
# Installed on the phone as /data/adb/tproxy_meta/refresh_sub.sh (mode 700).
# Ask the running mihomo to re-download the airport provider right now.
# Usage: sh /data/adb/tproxy_meta/refresh_sub.sh [provider-name]
PROVIDER="${1:-ovo}"
SECRET_FILE=/data/adb/tproxy_meta/secret
API=http://127.0.0.1:19093
[ -r "$SECRET_FILE" ] || { echo "missing $SECRET_FILE"; exit 1; }
SEC=$(cat "$SECRET_FILE")
CODE=$(curl -sS -m 45 -o /dev/null -w '%{http_code}' -X PUT \
  -H "Authorization: Bearer $SEC" \
  "$API/providers/proxies/$PROVIDER")
case "$CODE" in
  204|200) echo "OK: subscription refreshed (HTTP $CODE)";;
  *) echo "refresh failed (HTTP $CODE)"; exit 1;;
esac
