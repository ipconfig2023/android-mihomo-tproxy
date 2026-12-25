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
# Auth header lives only in a 600 config file; curl argv contains the config
# path, never the bearer token. Remove it on every exit path.
umask 077
AUTH_CFG="${SECRET_FILE%/*}/run/refresh-auth.$$.cfg"
mkdir -p "${AUTH_CFG%/*}"
printf 'header = "Authorization: Bearer %s"\n' "$SEC" > "$AUTH_CFG" || { echo "cannot write auth config"; exit 1; }
chmod 600 "$AUTH_CFG"
trap 'rm -f "$AUTH_CFG"' 0 1 2 15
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
  # PUT is idempotent, so curl may safely retry timeouts/429/5xx. Authentication
  # is read from the private curl config file; the secret is never in argv.
  CODE=$("$CURL_BIN" -sS -o /dev/null -w '%{http_code}' \
    --connect-timeout 5 --max-time 40 \
    --retry 2 --retry-delay 2 --retry-connrefused \
    --config "$AUTH_CFG" -X PUT \
    "$API/providers/proxies/$PROVIDER" 2>/dev/null)
  case "$CODE" in
    204|200) echo "OK: $PROVIDER refreshed (HTTP $CODE)";;
    *) echo "FAILED: $PROVIDER (HTTP ${CODE:-000})"; RC=1;;
  esac
done
exit $RC
