#!/system/bin/sh
# Installed on the phone as /data/adb/tproxy_meta/refresh_sub.sh (mode 700).
# With no argument refresh all configured providers; or pass a provider name.
SECRET_FILE="${TPROXY_DATADIR:-/data/adb/tproxy_meta}/secret"
API="${TPROXY_API:-http://127.0.0.1:19093}"
CURL_BIN="${TPROXY_CURL:-/system/bin/curl}"
PROVIDERS="${*:-ovo mj}"
[ -r "$SECRET_FILE" ] || { echo "missing $SECRET_FILE"; exit 1; }
[ -x "$CURL_BIN" ] || { echo "curl unavailable"; exit 1; }
SEC=$(cat "$SECRET_FILE")
RC=0
for PROVIDER in $PROVIDERS; do
  # Provider names become a URL path component: allow only a conservative
  # identifier set and reject traversal, slashes, spaces, flags and globs.
  case "$PROVIDER" in
    ''|-*|*[!A-Za-z0-9_-]*)
      echo "INVALID provider name: $PROVIDER" >&2
      RC=1
      continue
      ;;
  esac
  if [ "${#PROVIDER}" -gt 32 ]; then
    echo "INVALID provider name (too long): $PROVIDER" >&2
    RC=1
    continue
  fi
  # PUT is idempotent, so curl may safely retry timeouts/429/5xx. The API
  # secret is passed via argv only to the local loopback curl process; it is
  # never echoed or written to logs.
  CODE=$("$CURL_BIN" -sS -o /dev/null -w '%{http_code}' \
    --connect-timeout 5 --max-time 40 \
    --retry 2 --retry-delay 2 --retry-connrefused \
    -X PUT -H "Authorization: Bearer $SEC" \
    "$API/providers/proxies/$PROVIDER" 2>/dev/null)
  case "$CODE" in
    204|200) echo "OK: $PROVIDER refreshed (HTTP $CODE)";;
    *) echo "FAILED: $PROVIDER (HTTP ${CODE:-000})"; RC=1;;
  esac
done
exit $RC
