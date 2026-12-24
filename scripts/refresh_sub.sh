#!/system/bin/sh
# Installed on the phone as /data/adb/tproxy_meta/refresh_sub.sh (mode 700).
# With no argument refresh all configured providers; or pass a provider name.
SECRET_FILE=/data/adb/tproxy_meta/secret
API=http://127.0.0.1:19093
PROVIDERS="${*:-ovo mj}"
[ -r "$SECRET_FILE" ] || { echo "missing $SECRET_FILE"; exit 1; }
SEC=$(cat "$SECRET_FILE")
RC=0
for PROVIDER in $PROVIDERS; do
  CODE=$(curl -sS -m 45 -o /dev/null -w '%{http_code}' -X PUT \
    -H "Authorization: Bearer $SEC" \
    "$API/providers/proxies/$PROVIDER")
  case "$CODE" in
    204|200) echo "OK: $PROVIDER refreshed (HTTP $CODE)";;
    *) echo "FAILED: $PROVIDER (HTTP $CODE)"; RC=1;;
  esac
done
exit $RC
