#!/usr/bin/env bash
# Isolated lifecycle/security tests for the Magisk module shell code.
# Runs on Linux with dash, gawk, flock, mkfifo and python3. It never touches a
# real Android network namespace: all system commands are shims in mockbin/.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
ROOT=$(mktemp -d /tmp/tproxy-tests.XXXXXX)
SVC_PID=""
cleanup() {
  if [ "${KEEP_TMP:-0}" = "1" ]; then echo "KEPT $ROOT (processes left for inspection)" >&2; return; fi
  if [ -n "$SVC_PID" ] && kill -0 "$SVC_PID" 2>/dev/null; then kill -KILL "$SVC_PID" 2>/dev/null || true; fi
  rm -rf "$ROOT"
}
trap cleanup EXIT

MOD="$ROOT/module"
DATA="$ROOT/data"
SETTINGS_DIR="$ROOT/settings"
LOG="$ROOT/commands.log"
mkdir -p "$MOD/bin" "$DATA/run" "$DATA/profiles/main/workdir" "$DATA/geo" "$SETTINGS_DIR" "$ROOT/mockbin"
cp "$REPO"/module/*.sh "$REPO"/module/module.prop "$REPO"/module/*.awk "$MOD/"
cp "$REPO"/module/runtime.static.yaml "$MOD/"
cp "$REPO"/module/bin/mihomo "$MOD/bin/mihomo" 2>/dev/null || true
cp "$HERE"/fake_mihomo.sh "$MOD/bin/mihomo"
cp "$HERE"/mockbin/* "$ROOT/mockbin/"
chmod 755 "$ROOT"/mockbin/* "$MOD/bin/mihomo"
chmod 755 "$MOD"/*.sh

export PATH="$ROOT/mockbin:$PATH"
export TPROXY_MODDIR="$MOD"
export TPROXY_DATADIR="$DATA"
export TPROXY_BUSYBOX="$ROOT/mockbin/busybox"
export TPROXY_IP="$ROOT/mockbin/ip"
export TPROXY_IPTABLES="$ROOT/mockbin/iptables"
export TPROXY_IP6TABLES="$ROOT/mockbin/ip6tables"
export TPROXY_SS="$ROOT/mockbin/ss"
export TPROXY_CURL="$ROOT/mockbin/curl"
export TPROXY_SETTINGS_BIN="$ROOT/mockbin/settings"
export TPROXY_FLOCK_BIN="${TPROXY_FLOCK_BIN:-/usr/bin/flock}"
export TPROXY_PACKAGES_LIST="$ROOT/packages.fallback"
export TPROXY_CMFA_DIR="$ROOT/cmfa"
export MOCK_STATE_DIR="$SETTINGS_DIR"
export MOCK_CMD_LOG="$LOG"
export MOCK_CMD_LIST="$ROOT/packages.uids"
export MOCK_VPN_COMPONENTS="$ROOT/vpn.components"
export MOCK_READLINK_AS_BIN="$MOD/bin/mihomo"
unset MOCK_CURL_FAIL MOCK_IPT_FAIL_ON MOCK_SETTINGS_FAIL_OFF MOCK_IP6T_FAIL_ON MOCK_WIFI_LINE_FILE MOCK_REDACTOR_FAIL || true

SECRET="0123456789abcdef0123456789abcdef"
printf '%s' "$SECRET" > "$DATA/secret"
chmod 600 "$DATA/secret"

cat > "$ROOT/runtime.good.yaml" <<'YAML'
# tproxy-runtime: generated-by-render-config-v1
mode: rule
tproxy-port: 7893
mixed-port: 7890
port: 0
socks-port: 0
redir-port: 0
allow-lan: false
bind-address: 127.0.0.1
ipv6: false
log-level: warning
external-controller: 127.0.0.1:19093
secret: '0123456789abcdef0123456789abcdef'
tun:
  enable: false
dns:
  enable: true
  ipv6: false
  listen: 127.0.0.1:1053
YAML
cp "$ROOT/runtime.good.yaml" "$DATA/profiles/main/runtime.yaml"

cat > "$DATA/whitelist.conf" <<'EOF'
# host test fixture
com.android.chrome
org.telegram.messenger
com.google.android.gms
EOF
cat > "$ROOT/uids.conf" <<'EOF'
com.android.chrome
com.tencent.mm
org.telegram.messenger
com.google.android.gms
EOF
: > "$DATA/blacklist.conf"
: > "$DATA/wifi_bypass.conf"

cat > "$ROOT/packages.uids" <<'EOF'
package:com.android.chrome uid:10307
package:com.tencent.mm uid:10266
package:org.telegram.messenger uid:10243
package:com.google.android.gms uid:10172,1010172
package:com.android.vending uid:10200
package:com.follow.clash uid:10205
package:dev.tproxy.controller uid:10400
package:io.github.igngserver.tproxymeta uid:10401
EOF
cat > "$ROOT/packages.fallback" <<'EOF'
com.android.chrome 10307 0 /data/user/0/com.android.chrome
com.tencent.mm 10266 0 /data/user/0/com.tencent.mm
com.google.android.gms 10172 0 /data/user/0/com.google.android.gms
EOF
printf 'com.follow.clash/.service.VpnService\n' > "$ROOT/vpn.components"

write_state() {
  cat > "$DATA/state.conf" <<EOF
ENABLED=$1
ACTIVE_PROFILE=main
PROXY_MODE=$2
APP_MODE=whitelist
WIFI_AUTO_SLEEP=0
RESTORE_ON_BOOT=1
BYPASS_VPN_APPS=1
EOF
}
set_dns_original() {
  printf 'opportunistic' > "$SETTINGS_DIR/global_private_dns_mode"
  printf 'dns.example' > "$SETTINGS_DIR/global_private_dns_specifier"
}
reset_runtime_files() {
  rm -f "$DATA/run/runtime.state" "$DATA/run/daemon.pid" "$DATA/run/mihomo.pid" "$DATA/run/mihomo.redactor.pid" "$DATA/run/mihomo.log.fifo" "$DATA/run/rules.hash" "$DATA/run/last_error"
  rm -f "$DATA/private_dns.backup" "$DATA/private_dns_mode.orig" "$DATA/private_dns_specifier.orig"
  cp "$ROOT/runtime.good.yaml" "$DATA/profiles/main/runtime.yaml"
  : > "$LOG"
}
pass() { echo "  PASS  $*"; }
fail() { echo "  FAIL  $*" >&2; exit 1; }
assert_eq() { [ "$1" = "$2" ] || fail "$3 (got '$1', expected '$2')"; }
assert_no_sensitive() {
  _label="$1"; _text="$2"
  for _needle in "$SECRET" "SUBSCRIPTION_TOKEN_ABC" "P@ssw0rd-UUID" "11111111-2222-3333-4444-555555555555"; do
    case "$_text" in *"$_needle"*) fail "$_label leaked sensitive test material";; esac
  done
}

echo "[1] semantic validation of generated runtime config"
cp "$ROOT/runtime.good.yaml" "$ROOT/good.yaml"
if ! /bin/sh -c '. "$1/lib.sh"; validate_runtime_semantics "$2"; rc=$?; [ "$rc" = 0 ] || echo "$runtime_semantic_error" >&2; exit "$rc"' sh "$MOD" "$ROOT/good.yaml"; then fail "good runtime rejected by validator"; fi
make_bad() { sed "$1" "$ROOT/good.yaml" > "$ROOT/bad.yaml"; }
expect_bad() {
  local desc="$1" expr="$2"
  make_bad "$expr"
  if /bin/sh -c '. "$1/lib.sh"; validate_runtime_semantics "$2"' sh "$MOD" "$ROOT/bad.yaml" >/dev/null 2>&1; then fail "bad runtime accepted: $desc"; fi
  pass "rejects $desc"
}
expect_bad "tun.enable=true" 's/^  enable: false$/  enable: true/'
expect_bad "wrong tproxy-port" 's/^tproxy-port: 7893$/tproxy-port: 7892/'
expect_bad "wrong dns.listen" 's/^  listen: 127.0.0.1:1053$/  listen: 127.0.0.1:1054/'
expect_bad "public external-controller" 's/^external-controller: 127.0.0.1:19093$/external-controller: 0.0.0.0:19093/'
expect_bad "wrong mixed-port" 's/^mixed-port: 7890$/mixed-port: 7891/'
expect_bad "secret mismatch" 's/^secret: .*/secret: 00000000000000000000000000000000/'
tail -n +2 "$ROOT/good.yaml" > "$ROOT/bad.yaml"
if /bin/sh -c '. "$1/lib.sh"; validate_runtime_semantics "$2"' sh "$MOD" "$ROOT/bad.yaml" >/dev/null 2>&1; then fail "runtime without renderer provenance marker accepted"; fi
pass "rejects runtime without renderer provenance marker"
sed "s/^secret: .*/secret: 'zzzz-not-hex-not-allowed-000000000'/" "$ROOT/good.yaml" > "$ROOT/bad.yaml"
if /bin/sh -c '. "$1/lib.sh"; validate_runtime_semantics "$2"' sh "$MOD" "$ROOT/bad.yaml" >/dev/null 2>&1; then fail "non-hex API secret accepted"; fi
pass "rejects non-hex API secret"

echo "[2] UID resolution: cmd package -U preferred, packages.list fallback"
uids=$(/bin/sh -c '. "$1/lib.sh"; read_pkg_uids "$2"' sh "$MOD" "$ROOT/uids.conf")
assert_eq "$uids" "10307 10266 10243 10172" "cmd -U UID ordering/primary UID"
gms=$(/bin/sh -c '. "$1/lib.sh"; resolve_uid com.google.android.gms' sh "$MOD")
assert_eq "$gms" "10172" "multi-user UID suffix must not leak into iptables"
app_uids=$(/bin/sh -c '. "$1/lib.sh"; resolve_app_uids' sh "$MOD")
assert_eq "$app_uids" "10400 10401" "both new and legacy controller UIDs resolved"
custom_app_uids=$(TPROXY_APP_PKGS="dev.tproxy.controller com.example.missing io.github.igngserver.tproxymeta" /bin/sh -c '. "$1/lib.sh"; resolve_app_uids' sh "$MOD")
assert_eq "$custom_app_uids" "10400 10401" "package list override skips missing packages and merges UIDs"
fb=$(PATH=/usr/bin:/bin /bin/sh -c '. "$1/lib.sh"; resolve_uid com.android.chrome' sh "$MOD")
assert_eq "$fb" "10307" "packages.list fallback"
vpn=$(/bin/sh -c '. "$1/lib.sh"; get_vpn_uids 1' sh "$MOD")
assert_eq "$vpn" "10205" "VPN UID parse"
pass "UID map and VPN detection; new+legacy controller package exemption list"

echo "[3] Private DNS custody and restoration"
set_dns_original
if ! /bin/sh -c '. "$1/lib.sh"; apply_private_dns' sh "$MOD"; then fail "apply_private_dns failed"; fi
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "off" "mode disabled while proxy active"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_specifier")" "dns.example" "specifier untouched"
assert_eq "$(cat "$DATA/private_dns_mode.orig")" "opportunistic" "original mode backed up"
[ -f "$DATA/private_dns.backup" ] || fail "backup marker missing"
if ! /bin/sh -c '. "$1/lib.sh"; restore_private_dns' sh "$MOD"; then fail "restore_private_dns failed"; fi
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "original mode restored"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_specifier")" "dns.example" "original specifier restored"
[ ! -e "$DATA/private_dns.backup" ] || fail "backup marker left after restore"
pass "backup before modify, restore on stop, idempotent custody"
rm -f "$SETTINGS_DIR"/global_private_dns_*
if ! /bin/sh -c '. "$1/lib.sh"; apply_private_dns && restore_private_dns' sh "$MOD"; then fail "null settings custody"; fi
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode" 2>/dev/null || echo null)" "null" "unset original stays unset"
pass "null/unset settings restored with delete"
set_dns_original
if MOCK_SETTINGS_FAIL_OFF=1 /bin/sh -c '. "$1/lib.sh"; apply_private_dns' sh "$MOD" 2>/dev/null; then fail "expected apply failure"; fi
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "failed apply rolled back original"
[ ! -e "$DATA/private_dns.backup" ] || fail "backup left after failed apply rollback"
pass "settings put failure rolls back original"

echo "[3b] redactor PID ownership and FIFO startup health"
# A stale/reused numeric PID in the redactor pidfile must never be signalled.
sleep 30 &
UNRELATED_PID=$!
printf '%s\n' "$UNRELATED_PID" > "$DATA/run/mihomo.redactor.pid"
/bin/sh -c '. "$1/lib.sh"; stop_mihomo' sh "$MOD"
if ! kill -0 "$UNRELATED_PID" 2>/dev/null; then fail "stop_mihomo killed an unrelated PID from a stale redactor pidfile"; fi
kill "$UNRELATED_PID" 2>/dev/null || true
wait "$UNRELATED_PID" 2>/dev/null || true
[ ! -e "$DATA/run/mihomo.redactor.pid" ] || fail "stale redactor pidfile not removed"
pass "redactor PID is validated by cmdline; unrelated PID untouched"

# A zombie redactor must be rejected from /proc/PID/stat without blocking on
# its cmdline (some Android kernels block reads of zombie cmdline).
if python3 -c 'import os; raise SystemExit(0 if hasattr(os, "fork") else 1)' 2>/dev/null; then
python3 - "$ROOT/zombie.pid" <<'PY' &
import os, sys, time
pid = os.fork()
if pid == 0:
    os._exit(0)
open(sys.argv[1], "w").write(str(pid))
time.sleep(20)
PY
ZPARENT=$!
for i in $(seq 1 50); do [ -s "$ROOT/zombie.pid" ] && break; sleep 0.1; done
ZPID=$(cat "$ROOT/zombie.pid")
printf '%s\n' "$ZPID" > "$DATA/run/mihomo.redactor.pid"
if ! timeout 5 /bin/sh -c '. "$1/lib.sh"; stop_mihomo' sh "$MOD"; then fail "stop_mihomo blocked on zombie redactor cmdline"; fi
kill "$ZPARENT" 2>/dev/null || true
wait "$ZPARENT" 2>/dev/null || true
pass "zombie redactor rejected without blocking"
else
  echo "  SKIP  zombie fork test (host Python has no os.fork)"
fi

# If the redactor cannot start, startup aborts before launching mihomo and
# before it can block opening the FIFO.
write_state 1 rule
set_dns_original
reset_runtime_files
if MOCK_REDACTOR_FAIL=1 /bin/sh -c '. "$1/lib.sh"; reconcile 1' sh "$MOD" >/dev/null 2>&1; then fail "startup succeeded with dead log redactor"; fi
assert_eq "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" "error" "redactor failure state"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "redactor failure restores DNS"
[ ! -e "$DATA/run/mihomo.pid" ] || fail "mihomo pidfile created despite dead redactor"
[ ! -e "$DATA/run/mihomo.redactor.pid" ] || fail "dead redactor pidfile not cleaned"
[ ! -e "$DATA/run/mihomo.log.fifo" ] || fail "FIFO left behind after redactor failure"
pass "dead FIFO reader aborts startup without blocking or leaking state"

echo "[3c] log redactor unavailable: fail closed, never emit raw logs"
if out=$(printf 'secret: %s\nvless://11111111-2222-3333-4444-555555555555:P@ssw0rd-UUID@example.invalid:443\n' "$SECRET" | TPROXY_BUSYBOX=/nonexistent/redactor /bin/sh -c '. "$1/lib.sh"; redact_stream' sh "$MOD" 2>"$ROOT/redactor-unavailable.err"); then
  fail "redact_stream succeeded without BusyBox"
fi
assert_eq "$out" "" "unavailable redactor must not emit stdout"
grep -Fq 'refusing output' "$ROOT/redactor-unavailable.err" || fail "missing fail-closed diagnostic"
out=$(TPROXY_BUSYBOX=/nonexistent/redactor /bin/sh "$MOD/ctl.sh" logs 2>/dev/null || true)
case "$out" in *"$SECRET"*|*'vless://'*|*'P@ssw0rd-UUID'*) fail "ctl logs emitted raw content without redactor";; esac
pass "missing BusyBox/redactor refuses output (no sed fallback, no Secret leak)"

echo "[4] daemon lifecycle, rules, status JSON, hot mode change, crash recovery"
write_state 1 rule
set_dns_original
reset_runtime_files
: > "$LOG"
/bin/sh "$MOD/service.sh" manual >"$ROOT/daemon.out" 2>&1 &
SVC_PID=$!
for i in $(seq 1 100); do
  [ -s "$DATA/run/mihomo.pid" ] && [ "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" = "active" ] && break
  sleep 0.1
done
assert_eq "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" "active" "daemon did not reach active"
mpid1=$(cat "$DATA/run/mihomo.pid")
kill -0 "$mpid1" 2>/dev/null || fail "fake mihomo not running"
[ "$(cat "$DATA/run/daemon.pid")" = "$SVC_PID" ] || fail "daemon pidfile mismatch"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "off" "service keeps DNS off"
[ -f "$DATA/private_dns.backup" ] || fail "service did not keep backup"
grep -Fq -- "iptables -w -t mangle -A TPMETA_OUT -p tcp -m owner --uid-owner 10307 -j MARK --set-xmark 0x200000/0x200000" "$LOG" || fail "whitelist IPv4 mark missing"
if grep -F -- "uid-owner 10266 -j MARK --set-xmark 0x200000/0x200000" "$LOG" | grep -q .; then fail "non-whitelisted domestic UID was marked"; fi
grep -Fq -- "uid-owner 10307 -j REDIRECT --to-ports 1053" "$LOG" || fail "whitelist DNS redirect missing"
if grep -F -- "uid-owner 10266 -j REDIRECT --to-ports 1053" "$LOG" | grep -q .; then fail "domestic UID DNS was redirected"; fi
grep -Fq -- "TPMETA_OUT6" "$LOG" || fail "IPv6 external block chain missing"
grep -F -- "uid-owner 10307 -j REJECT --reject-with icmp6-adm-prohibited" "$LOG" | grep -q . || fail "proxied app IPv6 block missing"
for own in 10400 10401; do
  grep -Fq -- "iptables -w -t mangle -A TPMETA_OUT -m owner --uid-owner $own -j RETURN" "$LOG" || fail "controller UID $own not exempted in IPv4 mangle"
  grep -Fq -- "iptables -w -t nat -A TPMETA_DNS -m owner --uid-owner $own -j RETURN" "$LOG" || fail "controller UID $own not exempted from DNS redirect"
  grep -Fq -- "ip6tables -w -t filter -A TPMETA_OUT6 -m owner --uid-owner $own -j RETURN" "$LOG" || fail "controller UID $own not exempted from IPv6 block"
done
pass "whitelist-only IPv4 MARK/DNS redirect + explicit IPv6 reject; new+legacy controller UID exemptions"

status=$(/bin/sh "$MOD/ctl.sh" status)
printf '%s' "$status" | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert "secret" not in d, "status leaked secret field"
assert d["apiSecretConfigured"] is True
assert d["runtimeState"]=="active" and d["rulesIntact"] is True and d["mihomoRunning"] is True and d["daemonRunning"] is True
assert d["appMode"]=="whitelist" and d["proxyMode"]=="rule"
assert d["privateDnsBackedUp"] is True and d["privateDnsMode"]=="off-for-proxied-apps"
assert d["ipv6Policy"]=="block-external-for-proxied-apps"
assert d["hotspotClients"]=="unsupported-output-only"
assert d["activeInterface"]=="testif0" and d["ipv4Address"]=="192.0.2.10" and d["ipv6Address"]==""
assert d["vpnBypassCount"]==1
' || fail "status JSON assertions"
pass "status JSON has no secret and reports policy/interface correctly"
# The secret is never returned to controller callers; ctl.sh performs only
# allowlisted API operations on their behalf.
if /bin/sh "$MOD/ctl.sh" get-api-secret >/dev/null 2>&1; then fail "removed get-api-secret command still exists"; fi
api_out=$(/bin/sh "$MOD/ctl.sh" api version)
assert_eq "$api_out" '{"version":"v1.19.36-meta-mock","meta":true}' "ctl api version strict allowlist body"
assert_no_sensitive "ctl api version" "$api_out"
grep -Fq 'AUTH_CONFIG_OK mode=600' "$LOG" || fail "API auth was not supplied by a 600 curl config file"
if grep -Fq "$SECRET" "$LOG" || grep -Fq 'Authorization: Bearer' "$LOG"; then fail "API secret appeared in curl argv/log"; fi
if ls "$DATA/run"/api-auth.*.cfg >/dev/null 2>&1; then fail "API auth config temp file was not removed"; fi
: > "$LOG"
api_out=$(/bin/sh "$MOD/ctl.sh" api refresh mj)
assert_eq "$api_out" "" "ctl api refresh must be body-less"
grep -Fq -- "-X PUT" "$LOG" || fail "ctl api refresh did not use PUT"
grep -Fq -- "/providers/proxies/mj" "$LOG" || fail "ctl api refresh path"
grep -Fq 'AUTH_CONFIG_OK mode=600' "$LOG" || fail "refresh auth config not private"
if grep -Fq "$SECRET" "$LOG" || grep -Fq 'Authorization: Bearer' "$LOG"; then fail "refresh secret appeared in curl argv/log"; fi
if ls "$DATA/run"/api-auth.*.cfg >/dev/null 2>&1; then fail "refresh auth config temp file was not removed"; fi
before=$(wc -l < "$LOG")
if /bin/sh "$MOD/ctl.sh" api refresh '../bad' >/dev/null 2>&1; then fail "ctl api refresh accepted traversal"; fi
assert_eq "$(wc -l < "$LOG")" "$before" "invalid provider must not reach curl"

# Even a compromised core returning extra credential/custom/URI fields cannot
# leak: version is re-emitted from two allowlisted fields, and control ops are
# intentionally body-less. Unknown operations are rejected before curl.
MALICIOUS_API='{"version":"v1.19.36-meta-mock","meta":true,"secret":"'"$SECRET"'","password":"P@ssw0rd-UUID","uuid":"11111111-2222-3333-4444-555555555555","token":"SUBSCRIPTION_TOKEN_ABC","client-id":"CUSTOM_CLIENT_ID_LEAK","client-secret":"CUSTOM_CLIENT_SECRET_LEAK","api-key":"CUSTOM_API_KEY_LEAK","uri":"vless://11111111-2222-3333-4444-555555555555:P@ssw0rd-UUID@example.invalid:443?token=SUBSCRIPTION_TOKEN_ABC","url":"https://airport.invalid/sub?token=SUBSCRIPTION_TOKEN_ABC","nested":{"password":"nested-secret","rules":[]}}'
: > "$LOG"
api_out=$(MOCK_API_BODY="$MALICIOUS_API" /bin/sh "$MOD/ctl.sh" api version) || fail "strict API version failed"
assert_eq "$api_out" '{"version":"v1.19.36-meta-mock","meta":true}' "version response must contain only projected fields"
for needle in "$SECRET" 'CUSTOM_CLIENT_ID_LEAK' 'CUSTOM_CLIENT_SECRET_LEAK' 'CUSTOM_API_KEY_LEAK' 'vless://' 'password' 'uuid' 'token' 'url'; do
  case "$api_out" in *"$needle"*) fail "strict version response leaked forbidden material";; esac
done
api_out=$(MOCK_API_BODY="$MALICIOUS_API" /bin/sh "$MOD/ctl.sh" api refresh mj) || fail "body-less refresh failed"
assert_eq "$api_out" "" "malicious refresh response must be discarded"
api_out=$(MOCK_API_BODY="$MALICIOUS_API" /bin/sh "$MOD/ctl.sh" api close-connections) || fail "body-less close-connections failed"
assert_eq "$api_out" "" "malicious close-connections response must be discarded"
BAD_VERSION='{"version":"vless://11111111-2222-3333-4444-555555555555@example.invalid","meta":true,"client-secret":"CUSTOM_CLIENT_SECRET_LEAK"}'
if bad_out=$(MOCK_API_BODY="$BAD_VERSION" /bin/sh "$MOD/ctl.sh" api version 2>/dev/null); then fail "non-semver version value accepted"; fi
assert_eq "$bad_out" "" "rejected version must emit nothing"

# Raw/credential-bearing endpoints and free-form dumps are not exposed at all.
for op in configs proxies providers rules connections get-api-secret; do
  before=$(wc -l < "$LOG")
  if /bin/sh "$MOD/ctl.sh" api "$op" >/dev/null 2>&1; then fail "unsafe ctl api operation still accepted: $op"; fi
  assert_eq "$(wc -l < "$LOG")" "$before" "rejected API op must not reach curl: $op"
done
pass "strict API projection: version-only fields, body-less controls, header config hidden from argv"

# Config-reading commands return metadata only; raw YAML/JSON text never leaves
# the module, including malformed/leaky mihomo test output.
mkdir -p "$ROOT/cmfa/11111111-2222-3333-4444-555555555555"
cat > "$DATA/profiles/main/raw.yaml" <<EOF
mixed-port: 7890
secret: '$SECRET'
proxies:
  - {name: demo, type: vless, server: example.invalid, uuid: 11111111-2222-3333-4444-555555555555, password: P@ssw0rd-UUID, client-id: CUSTOM_CLIENT_ID_LEAK, client-secret: CUSTOM_CLIENT_SECRET_LEAK}
uri: vless://11111111-2222-3333-4444-555555555555:P@ssw0rd-UUID@example.invalid:443?security=reality
proxy-providers:
  ovo:
    url: https://airport.invalid/sub?token=SUBSCRIPTION_TOKEN_ABC
EOF
cat > "$ROOT/cmfa/11111111-2222-3333-4444-555555555555/config.yaml" <<EOF
proxies:
  - {name: foreign, type: vmess, server: example.invalid, uuid: 11111111-2222-3333-4444-555555555555, password: P@ssw0rd-UUID, api-key: CUSTOM_API_KEY_LEAK}
uri: ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ@example.invalid:8388
EOF
cat > "$DATA/profiles/index.json" <<EOF
[{"id":"main","url":"https://airport.invalid/sub?token=SUBSCRIPTION_TOKEN_ABC","secret":"$SECRET"}]
EOF
index_before=$(sha256sum "$DATA/profiles/index.json" | awk '{print $1}')
if printf '%s\n' '[{"id":"evil","url":"https://airport.invalid/sub?token=SUBSCRIPTION_TOKEN_ABC","password":"P@ssw0rd-UUID"}]' | /bin/sh "$MOD/ctl.sh" save-profiles >/dev/null 2>&1; then
  fail "removed save-profiles still accepted arbitrary index.json"
fi
assert_eq "$(sha256sum "$DATA/profiles/index.json" | awk '{print $1}')" "$index_before" "rejected save-profiles must not modify index.json"
profile_out=$(/bin/sh "$MOD/ctl.sh" read-profile main raw)
printf '%s' "$profile_out" | python3 -c 'import json,sys,re; d=json.load(sys.stdin); assert set(d)=={"profile","kind","bytes","sha256"}; assert d["profile"]=="main" and d["kind"]=="raw" and isinstance(d["bytes"],int) and re.fullmatch(r"[0-9a-f]{64}",d["sha256"])' || fail "read-profile raw is not metadata-only"
assert_no_sensitive "read-profile raw metadata" "$profile_out"
runtime_out=$(/bin/sh "$MOD/ctl.sh" read-profile main runtime)
printf '%s' "$runtime_out" | python3 -c 'import json,sys,re; d=json.load(sys.stdin); assert set(d)=={"profile","kind","bytes","sha256"}; assert d["kind"]=="runtime" and re.fullmatch(r"[0-9a-f]{64}",d["sha256"])' || fail "read-profile runtime is not metadata-only"
assert_no_sensitive "read-profile runtime metadata" "$runtime_out"
cmfa_out=$(/bin/sh "$MOD/ctl.sh" read-cmfa 11111111-2222-3333-4444-555555555555)
printf '%s' "$cmfa_out" | python3 -c 'import json,sys,re; d=json.load(sys.stdin); assert set(d)=={"uuid","bytes","sha256"}; assert re.fullmatch(r"[0-9a-f]{64}",d["sha256"])' || fail "read-cmfa is not metadata-only"
profiles_out=$(/bin/sh "$MOD/ctl.sh" get-profiles)
printf '%s' "$profiles_out" | python3 -c 'import json,sys; assert json.load(sys.stdin)==["main"]' || fail "get-profiles must enumerate validated IDs only"
assert_no_sensitive "get-profiles IDs" "$profiles_out"
test_out=$(MOCK_TEST_OUTPUT_LEAK=1 /bin/sh "$MOD/ctl.sh" test-config main)
assert_eq "$test_out" '{"ok":true,"exitCode":0}' "successful test-config must return status only"
if fail_out=$(MOCK_TEST_FAIL=1 /bin/sh "$MOD/ctl.sh" test-config main); then fail "failed mihomo -t reported success"; fi
assert_eq "$fail_out" '{"ok":false,"exitCode":1}' "failed test-config must return status only"
for out in "$profile_out" "$runtime_out" "$cmfa_out" "$profiles_out" "$test_out" "$fail_out"; do
  for needle in 'CUSTOM_CLIENT_ID_LEAK' 'CUSTOM_CLIENT_SECRET_LEAK' 'CUSTOM_API_KEY_LEAK' 'vless://' 'ss://' 'SUBSCRIPTION_TOKEN_ABC' 'P@ssw0rd-UUID'; do
    case "$out" in *"$needle"*) fail "metadata/status output leaked forbidden material";; esac
  done
done
pass "read-profile/read-cmfa/get-profiles/test-config return structured metadata/status only"

# Hostile SSID must still yield parseable JSON and preserve characters.
python3 - "$ROOT/ssid.txt" <<'PY'
import sys
open(sys.argv[1], "w", encoding="utf-8").write('Wifi is connected to "' + 'Evil"Name\\Tab\t-JP_HY2.End' + '"\n')
PY
status2=$(MOCK_WIFI_LINE_FILE="$ROOT/ssid.txt" /bin/sh "$MOD/ctl.sh" status)
printf '%s' "$status2" | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["currentWifiSsid"] == "Evil\"Name\\Tab\t-JP_HY2.End", repr(d["currentWifiSsid"])
' || fail "json_escape did not preserve/escape hostile SSID"
pass "JSON escaping handles quote, backslash, TAB and preserves '-'/'_' punctuation"

# Redacted streaming logs (fake mihomo emitted token/bearer/secret at startup).
for i in $(seq 1 30); do grep -Fq "REDACTED_URL" "$DATA/run/mihomo.log" 2>/dev/null && break; sleep 0.1; done
grep -Fq "https://[REDACTED_URL]" "$DATA/run/mihomo.log" || fail "mihomo URL token not redacted"
grep -Fq "[REDACTED_URI]" "$DATA/run/mihomo.log" || fail "proxy URI was not replaced whole"
grep -Fq "[REDACTED_FIELD]" "$DATA/run/mihomo.log" || fail "vendor-specific auth field not redacted"
for leak in VERY_SENSITIVE_QUERY_TOKEN VERY_SENSITIVE_BEARER_123456 "$SECRET" 11111111-2222-3333-4444-555555555555 'P@ssw0rd-UUID' 'vless://' 'vmess://' 'ss://' 'trojan://' 'socks5://' 'eyJ2IjoiMiIsInBz' 'YWVzLTI1Ni1nY206cGFzc3dvcmQ' 'trojan-password' 'socks-pass' CUSTOM_CLIENT_ID_LEAK CUSTOM_CLIENT_SECRET_LEAK CUSTOM_API_KEY_LEAK; do
  if grep -Fq "$leak" "$DATA/run/mihomo.log"; then fail "core log leaked sensitive value"; fi
done
pass "mihomo stdout/stderr redacts URL query/Bearer/secret + vless/vmess/ss/trojan/socks URIs + vendor auth fields"

hash_before=$(sha256sum "$DATA/profiles/main/runtime.yaml" | awk '{print $1}')
if [ "${DEBUG_LOCKS:-0}" = "1" ]; then
  echo "--- lock debug ---" >&2
  ps -ef | grep -E "service.sh|redact|mihomo|awk|sleep" | grep -v grep >&2 || true
  for d in /proc/[0-9]*; do
    for f in "$d"/fd/*; do
      t=$(readlink "$f" 2>/dev/null || true)
      case "$t" in *"$ROOT"*) echo "holder pid=${d##*/} fd=$f -> $t cmd=$(tr '\000' ' ' < "$d/cmdline" 2>/dev/null || true)" >&2;; esac
    done
  done
fi
out=$(/bin/sh "$MOD/ctl.sh" set PROXY_MODE global)
printf '%s' "$out" | python3 -c 'import json,sys; assert json.load(sys.stdin)["proxyMode"]=="global"'
grep -Fq "PROXY_MODE=global" "$DATA/state.conf" || fail "state not saved"
grep -Fq -- "-X PATCH" "$LOG" || fail "mode change did not call API PATCH"
grep -Fq '{"mode":"global"}' "$LOG" || fail "mode change body"
assert_eq "$(sha256sum "$DATA/profiles/main/runtime.yaml" | awk '{print $1}')" "$hash_before" "runtime.yaml must not be edited by mode change"
if out=$(MOCK_CURL_FAIL=1 /bin/sh "$MOD/ctl.sh" set PROXY_MODE direct 2>/dev/null); then fail "expected API failure to fail ctl"; fi
grep -Fq "PROXY_MODE=global" "$DATA/state.conf" || fail "failed API mode change was not rolled back in state"
/bin/sh "$MOD/ctl.sh" set PROXY_MODE rule >/dev/null
assert_eq "$(sha256sum "$DATA/profiles/main/runtime.yaml" | awk '{print $1}')" "$hash_before" "runtime.yaml unchanged after hot switches"
pass "PROXY_MODE hot reload via API, failure rollback, runtime.yaml untouched"

old_mpid=$(cat "$DATA/run/mihomo.pid")
out=$(/bin/sh "$MOD/ctl.sh" reload)
printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["runtimeState"]=="active" and d["rulesIntact"] is True'
new_mpid=$(cat "$DATA/run/mihomo.pid")
[ "$new_mpid" != "$old_mpid" ] || fail "reload did not restart mihomo"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "off" "reload keeps DNS disabled"
assert_eq "$(cat "$DATA/private_dns_mode.orig")" "opportunistic" "reload preserves original backup"
pass "ctl reload restarts kernel and keeps DNS custody"

if [ "${DEBUG_LOCKS:-0}" = "1" ]; then
  echo "--- lock debug after reload ---" >&2
  ps -ef | grep -E "service.sh|mihomo|gawk" | grep -v grep >&2 || true
  for d in /proc/[0-9]*; do
    for f in "$d"/fd/*; do
      t=$(readlink "$f" 2>/dev/null || true)
      case "$t" in *"$ROOT"*op.lock*) echo "oplock holder pid=${d##*/} fd=$f cmd=$(tr '\000' ' ' < "$d/cmdline" 2>/dev/null || true)" >&2;; esac
    done
  done
fi
kill -KILL "$new_mpid"
for i in $(seq 1 120); do
  p=$(cat "$DATA/run/mihomo.pid" 2>/dev/null || true)
  if [ -n "$p" ] && [ "$p" != "$new_mpid" ] && kill -0 "$p" 2>/dev/null && [ "$(cat "$DATA/run/runtime.state")" = "active" ]; then break; fi
  sleep 0.1
done
p=$(cat "$DATA/run/mihomo.pid" 2>/dev/null || true)
[ -n "$p" ] && [ "$p" != "$new_mpid" ] && kill -0 "$p" 2>/dev/null || fail "watchdog did not restart crashed mihomo"
assert_eq "$(cat "$DATA/run/runtime.state")" "active" "state after crash recovery"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "off" "DNS stays off after recovery"
assert_eq "$(cat "$DATA/private_dns_mode.orig")" "opportunistic" "original backup intact after recovery"
pass "mihomo SIGKILL recovered by watchdog"

out=$(/bin/sh "$MOD/ctl.sh" stop)
printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["runtimeState"]=="stopped" and d["mihomoRunning"] is False'
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "stop restores Private DNS mode"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_specifier")" "dns.example" "stop restores specifier"
[ ! -e "$DATA/private_dns.backup" ] || fail "backup remains after stop"
[ ! -e "$DATA/run/mihomo.pid" ] || fail "mihomo pidfile remains after stop"
pass "ctl stop tears down proxy and restores Private DNS"

/bin/sh "$MOD/ctl.sh" start >/dev/null
assert_eq "$(cat "$DATA/run/runtime.state")" "active" "restart after stop"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "off" "second start reapplies DNS off"
kill -TERM "$(cat "$DATA/run/daemon.pid")"
wait "$SVC_PID" || true
SVC_PID=""
assert_eq "$(cat "$DATA/run/runtime.state")" "stopped" "TERM trap state"
[ ! -e "$DATA/run/daemon.pid" ] || fail "daemon pidfile remains after TERM"
[ ! -e "$DATA/run/mihomo.pid" ] || fail "mihomo pidfile remains after TERM trap"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "TERM trap restores Private DNS"
pass "TERM trap cleans daemon/mihomo/rules/DNS"

echo "[5] uninstall hook stops daemon and restores everything"
write_state 1 rule
set_dns_original
reset_runtime_files
/bin/sh "$MOD/service.sh" manual >"$ROOT/daemon2.out" 2>&1 &
SVC_PID=$!
for i in $(seq 1 100); do [ "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" = "active" ] && break; sleep 0.1; done
assert_eq "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" "active" "second daemon active"
/bin/sh "$MOD/uninstall.sh"
wait "$SVC_PID" || true
SVC_PID=""
assert_eq "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" "stopped" "uninstall state"
[ ! -e "$DATA/run/daemon.pid" ] || fail "uninstall left daemon pidfile"
[ ! -e "$DATA/run/mihomo.pid" ] || fail "uninstall left mihomo pidfile"
if /bin/sh -c '. "$1/lib.sh"; is_mihomo_running' sh "$MOD"; then fail "mihomo still running after uninstall"; fi
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "uninstall restores Private DNS"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_specifier")" "dns.example" "uninstall restores specifier"
[ ! -e "$DATA/private_dns.backup" ] || fail "uninstall left DNS backup marker"
pass "uninstall.sh cleanup is complete and idempotent"

echo "[6] startup/config/rule failures restore DNS and stop processes"
startup_fail() {
  local desc="$1"
  write_state 1 "$2"
  set_dns_original
  reset_runtime_files
  if env "$3" /bin/sh -c '. "$1/lib.sh"; reconcile 1' sh "$MOD" >/dev/null 2>&1; then fail "$desc unexpectedly succeeded"; fi
  assert_eq "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" "error" "$desc runtime state"
  assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "$desc restored DNS mode"
  assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_specifier")" "dns.example" "$desc preserved specifier"
  [ ! -e "$DATA/private_dns.backup" ] || fail "$desc left DNS backup"
  [ ! -e "$DATA/run/mihomo.pid" ] || fail "$desc left mihomo pidfile"
  pass "$desc rolled back safely"
}
startup_fail "mode API failure after start" global "MOCK_CURL_FAIL=1"
startup_fail "iptables rule install failure" rule "MOCK_IPT_FAIL_ON=TPMETA_DNS"
write_state 1 rule
set_dns_original
reset_runtime_files
sed 's/^tproxy-port: 7893$/tproxy-port: 7892/' "$ROOT/runtime.good.yaml" > "$DATA/profiles/main/runtime.yaml"
if /bin/sh -c '. "$1/lib.sh"; reconcile 1' sh "$MOD" >/dev/null 2>&1; then fail "invalid runtime started"; fi
assert_eq "$(cat "$DATA/run/runtime.state")" "error" "config error state"
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "config error did not touch DNS"
[ ! -e "$DATA/private_dns.backup" ] || fail "config error created DNS backup"
pass "invalid runtime rejected by preflight"

echo "[7] refresh helper validation/timeouts/retry"
set_dns_original
: > "$LOG"
out=$(TPROXY_CURL="$ROOT/mockbin/curl" /bin/sh "$REPO/scripts/refresh_sub.sh" ovo mj)
printf '%s\n' "$out" | grep -Fq "OK: ovo refreshed" || fail "refresh ovo output"
printf '%s\n' "$out" | grep -Fq "OK: mj refreshed" || fail "refresh mj output"
grep -Fq -- "--connect-timeout 5 --max-time 40 --retry 2 --retry-delay 2 --retry-connrefused" "$LOG" || fail "curl timeout/retry flags missing"
grep -Fq -- "/providers/proxies/ovo" "$LOG" || fail "provider path missing"
assert_eq "$(grep -Fc 'AUTH_CONFIG_OK mode=600' "$LOG")" "2" "refresh must use private curl config for each provider"
if grep -Fq "$SECRET" "$LOG" || grep -Fq 'Authorization: Bearer' "$LOG"; then fail "refresh helper exposed secret in curl argv/log"; fi
if ls "$DATA/run"/refresh-auth.*.cfg >/dev/null 2>&1; then fail "refresh auth config temp file was not removed"; fi
calls=$(wc -l < "$LOG")
if out=$(TPROXY_CURL="$ROOT/mockbin/curl" /bin/sh "$REPO/scripts/refresh_sub.sh" '../ovo' 2>&1); then fail "invalid provider accepted"; fi
printf '%s' "$out" | grep -Fq "INVALID provider name" || fail "invalid provider diagnostic"
assert_eq "$(wc -l < "$LOG")" "$calls" "invalid provider must not invoke curl"
if out=$(MOCK_CURL_CODE=503 TPROXY_CURL="$ROOT/mockbin/curl" /bin/sh "$REPO/scripts/refresh_sub.sh" mj 2>&1); then fail "503 reported success"; fi
printf '%s' "$out" | grep -Fq "FAILED: mj (HTTP 503)" || fail "503 diagnostic"
pass "provider validation, timeouts/retries, private auth config, cleanup and failure reporting"

echo "[7b] unified strict subscription URL validation (Python + on-device AWK)"
url_ok() {
  /bin/sh -c '. "$1/lib.sh"; . "$1/airports.sh"; valid_airport_url "$2"' sh "$MOD" "$1"
}
for good_url in \
  'https://sub.example.com:8443/path?token=DUMMY%20OK' \
  'https://127.0.0.1:65535/path?token=DUMMY' \
  'https://[2001:db8::1]:443/path?token=DUMMY' \
  'https://xn--r8jz45g.xn--zckzah/path?token=DUMMY'
do
  url_ok "$good_url" || fail "valid URL rejected by device validator"
done
BAD_URLS="$ROOT/bad-urls.txt"
cat > "$BAD_URLS" <<'EOF'
https:///sub?token=SECRET1
https://:443/sub?token=SECRET1
https://user@example.com/sub?token=SECRET1
https://:pass@example.com/sub?token=SECRET1
https://256.0.0.1/sub?token=SECRET1
https://01.2.3.4/sub?token=SECRET1
https://bad..example.com/sub?token=SECRET1
https://[2001:db8:::1]/sub?token=SECRET1
https://example.com:abc/sub?token=SECRET1
https://example.com:0/sub?token=SECRET1
https://example.com:65536/sub?token=SECRET1
https://example.com:/sub?token=SECRET1
 https://example.com/sub?token=SECRET1
https://example.com/sub?token=SECRET1 
https://example.com/sub?token=SECRET1	
https://example.com\@evil.example/sub?token=SECRET1
https://example.com/a|b?token=SECRET1
https://example.com/{token}?token=SECRET1
https://example.com/path?token=%ZZ
https://example.com/path?token=%2
https://example.com/CHANGE_ME?token=SECRET1
https://example.com/sub?token=YOUR_TOKEN_HERE
EOF
while IFS= read -r bad_url; do
  [ -n "$bad_url" ] || continue
  if out=$(url_ok "$bad_url" 2>&1); then fail "device validator accepted malformed URL"; fi
  [ -z "$out" ] || fail "device URL validator produced output/leaked input"
done < "$BAD_URLS"
# CR is rejected by the shell byte gate (Windows gawk text-mode may discard a
# trailing lone CR before AWK); LF and real UTF-8 format characters are also
# exercised directly against the stdin-fed AWK validator.
CR_URL=$'https://example.com/sub?token=SECRET1\r'
if out=$(url_ok "$CR_URL" 2>&1); then fail "device validator accepted trailing CR"; fi
[ -z "$out" ] || fail "CR rejection emitted input"
for escaped_bad in $'https://example.com/sub?token=SECRET1\n' $'https://example.com/\u200bpath?token=SECRET1' $'https://example.com/\u202epath?token=SECRET1' $'https://example.com/\ufeffpath?token=SECRET1'; do
  if printf '%s' "$escaped_bad" | "$TPROXY_BUSYBOX" awk -f "$MOD/urlvalidate.awk" >/dev/null 2>&1; then fail "validator accepted control/format character URL"; fi
done
pass "malformed hosts/IPs/ports/userinfo/control/format/whitespace/backslash/placeholders rejected without echo"

echo "[7c] runtime.awk reads 600 secret file; /proc/PID/cmdline never carries Secret"
if [ -r /proc/self/cmdline ]; then
  SECRET_REG="$ROOT/cmdline.tsv"
  SECRET_OUT="$ROOT/cmdline-runtime.yaml"
  SECRET_FIFO="$ROOT/cmdline-layout.fifo"
  printf 'ovo\tOVO\thttps://a.example/sub?token=DUMMY_A\n' > "$SECRET_REG"
  mkfifo "$SECRET_FIFO"
  "$TPROXY_BUSYBOX" awk -v secret_file="$DATA/secret" -f "$MOD/runtime.awk" "$SECRET_REG" "$SECRET_FIFO" > "$SECRET_OUT" &
  AWK_PID=$!
  exec 7>"$SECRET_FIFO"
  kill -0 "$AWK_PID" || fail "runtime.awk exited before cmdline inspection"
  tr '\0' '\n' < "/proc/$AWK_PID/cmdline" > "$ROOT/cmdline.actual"
  if grep -Fq "$SECRET" "$ROOT/cmdline.actual" || grep -Fq 'Authorization: Bearer' "$ROOT/cmdline.actual"; then fail "API Secret found in /proc/PID/cmdline"; fi
  grep -Fq "secret_file=$DATA/secret" "$ROOT/cmdline.actual" || fail "runtime.awk did not receive secret file path"
  cat "$MOD/runtime.static.yaml" >&7
  exec 7>&-
  wait "$AWK_PID" || fail "runtime.awk failed reading secret file"
  python3 - "$DATA/secret" "$SECRET_OUT" <<'PY'
import sys
secret = open(sys.argv[1], encoding="utf-8").read().strip()
out = open(sys.argv[2], encoding="utf-8").read()
assert len(secret) == 32 and 'secret: "' + secret + '"' in out
assert "__TPROXY_PROVIDERS__" not in out and "__TPROXY_GROUPS__" not in out
PY
  pass "/proc PID cmdline excluded Secret while runtime.awk rendered from file"
else
  echo "  SKIP  /proc cmdline inspection unavailable on this host"
fi

echo "[7d] unified EXIT/signal/error cleanup for auth, API, nodes and runtime transaction temps"
PROBE="$HERE/cleanup_probe.sh"
TRAPS_ROOT="$ROOT/traps"
mkdir -p "$TRAPS_ROOT"
cat > "$ROOT/trap-groups.json" <<'JSON'
{"proxies":{"🔰 节点选择":{"type":"Selector","now":"n1"},"♻️ 稳定回退":{"type":"Fallback","now":"n1"},"🤖 人工智能":{"type":"Fallback","now":"n1"}}}
JSON
cat > "$ROOT/trap-providers.json" <<'JSON'
{"providers":{"ovo":{"vehicleType":"HTTP","proxies":[{"name":"n1","type":"Vless","alive":true,"history":[{"delay":12}]}]}}}
JSON
prepare_probe_data() {
  pd="$1"
  mkdir -p "$pd/run" "$pd/profiles/main/workdir"
  printf '%s' "$SECRET" > "$pd/secret"
  chmod 600 "$pd/secret"
}
run_probe() {
  pmode="$1"; pdata="$2"; shift 2
  env TPROXY_DATADIR="$pdata" "$@" /bin/sh "$PROBE" "$pmode" "$pdata"
}

PD="$TRAPS_ROOT/auth-ok"; prepare_probe_data "$PD"
run_probe auth_ok "$PD" >/dev/null || fail "auth helper failed on writable path"
[ ! -e "$PD/auth-ok.cfg" ] || fail "auth config survived normal script EXIT"

PD="$TRAPS_ROOT/auth-diskfail"; prepare_probe_data "$PD"
if run_probe auth_diskfail "$PD" >/dev/null 2>&1; then fail "auth write to missing directory unexpectedly succeeded"; fi
[ ! -e "$PD/no-such-dir/auth.cfg" ] || fail "partial auth file survived disk write failure"

PD="$TRAPS_ROOT/api-ok"; prepare_probe_data "$PD"
probe_out=$(run_probe api_ok "$PD") || fail "API success probe failed"
assert_eq "$probe_out" "RC=0 AFTER=0 REG_STRLEN=0" "API success cleanup"
PD="$TRAPS_ROOT/api-fail"; prepare_probe_data "$PD"
probe_out=$(run_probe api_fail "$PD") || fail "API failure probe failed"
assert_eq "$probe_out" "RC=1 AFTER=0 REG_STRLEN=0" "API HTTP/curl failure cleanup"

PD="$TRAPS_ROOT/nodes-ok"; prepare_probe_data "$PD"
probe_out=$(run_probe nodes_ok "$PD" MOCK_CURL_CODE=200 MOCK_GROUPS_FILE="$ROOT/trap-groups.json" MOCK_PROVIDERS_FILE="$ROOT/trap-providers.json") || fail "nodes success probe failed"
assert_eq "$probe_out" "RC=0 AFTER=0 REG_STRLEN=0" "nodes snapshot success cleanup"
PD="$TRAPS_ROOT/nodes-fail"; prepare_probe_data "$PD"
probe_out=$(run_probe nodes_fail "$PD") || fail "nodes failure probe failed"
assert_eq "$probe_out" "RC=1 AFTER=0 REG_STRLEN=0" "nodes snapshot failure cleanup"

signal_probe() {
  sp_mode="$1"; sp_data="$2"; sp_ready="$3"
  rm -f "$sp_ready"
  env TPROXY_DATADIR="$sp_data" TPROXY_CURL="$ROOT/mockbin/hangcurl" MOCK_READY_FILE="$sp_ready" /bin/sh "$PROBE" "$sp_mode" "$sp_data" > "$sp_data/probe.out" 2>&1 &
  sp_pid=$!
  sp_i=0
  while [ ! -e "$sp_ready" ] && [ "$sp_i" -lt 100 ]; do sleep 0.05; sp_i=$((sp_i + 1)); done
  [ -e "$sp_ready" ] || { kill -KILL "$sp_pid" 2>/dev/null || true; fail "signal probe did not reach blocking point"; }
  kill -TERM "$sp_pid"
  sp_rc=0
  wait "$sp_pid" || sp_rc=$?
  [ "$sp_rc" != 0 ] || fail "signal probe returned success despite TERM"
}
PD="$TRAPS_ROOT/auth-signal"; prepare_probe_data "$PD"
signal_probe auth_signal "$PD" "$ROOT/ready-auth"
[ ! -e "$PD/auth-hold.cfg" ] || fail "auth config survived TERM signal"
PD="$TRAPS_ROOT/api-signal"; prepare_probe_data "$PD"
signal_probe api_signal "$PD" "$ROOT/ready-api"
if ls "$PD/run"/api-auth.*.cfg "$PD/run"/api.out >/dev/null 2>&1; then fail "API auth/response temp survived TERM signal"; fi
PD="$TRAPS_ROOT/nodes-signal"; prepare_probe_data "$PD"
signal_probe nodes_signal "$PD" "$ROOT/ready-nodes"
if ls "$PD/run"/nodes-auth.*.cfg "$PD/run"/nodes-groups.*.json "$PD/run"/nodes-providers.*.json >/dev/null 2>&1; then fail "nodes auth/response temp survived TERM signal"; fi

prepare_commit_data() {
  cd_dir="$1"
  prepare_probe_data "$cd_dir"
  printf '# old runtime\nmode: rule\n' > "$cd_dir/profiles/main/runtime.yaml"
  chmod 600 "$cd_dir/profiles/main/runtime.yaml"
  printf 'ovo\tOVO\thttps://a.example/sub?token=DUMMY_A\nmj\tMJ\thttps://b.example/sub?token=DUMMY_B\n' > "$cd_dir/airports.tsv"
  chmod 600 "$cd_dir/airports.tsv"
}
check_no_commit_temps() {
  nt_dir="$1"
  for nt_f in "$nt_dir"/airports.tsv.tmp.* "$nt_dir"/airports.rollback.* "$nt_dir"/runtime.rollback.* "$nt_dir"/profiles/main/runtime.airports.tmp.*; do
    [ ! -e "$nt_f" ] || fail "runtime transaction temp/rollback survived: $nt_f"
  done
}

PD="$TRAPS_ROOT/commit-ok"; prepare_commit_data "$PD"
probe_out=$(run_probe commit_ok "$PD") || fail "runtime commit success probe failed"
assert_eq "$probe_out" "RC=0 REG_STRLEN=0" "runtime commit success cleanup"
grep -Fq $'air1\tProbe\thttps://c.example/sub?token=DUMMY_C' "$PD/airports.tsv" || fail "successful commit did not install new registry"
grep -Fq '  air1:' "$PD/profiles/main/runtime.yaml" || fail "successful commit did not install generated runtime"
[ -s "$PD/runtime.pre-airports.bak" ] || fail "persistent pre-airports backup missing after success"
if [ "$(uname -s)" = "Linux" ]; then
  [ "$(stat -c %a "$PD/runtime.pre-airports.bak")" = "600" ] || fail "persistent backup mode is not 600"
fi
check_no_commit_temps "$PD"

PD="$TRAPS_ROOT/commit-fail"; prepare_commit_data "$PD"
old_reg_hash=$(sha256sum "$PD/airports.tsv" | awk '{print $1}')
old_run_hash=$(sha256sum "$PD/profiles/main/runtime.yaml" | awk '{print $1}')
probe_rc=0
probe_out=$(run_probe commit_fail "$PD") || probe_rc=$?
assert_eq "$probe_rc" "1" "runtime commit failure probe exit status"
assert_eq "$probe_out" "RC=1 REG_STRLEN=0" "runtime commit rollback cleanup"
assert_eq "$(sha256sum "$PD/airports.tsv" | awk '{print $1}')" "$old_reg_hash" "failed reconcile must restore registry"
assert_eq "$(sha256sum "$PD/profiles/main/runtime.yaml" | awk '{print $1}')" "$old_run_hash" "failed reconcile must restore runtime"
[ -s "$PD/runtime.pre-airports.bak" ] || fail "persistent pre-airports backup missing after rollback"
check_no_commit_temps "$PD"

PD="$TRAPS_ROOT/commit-signal"; prepare_commit_data "$PD"
signal_probe commit_signal "$PD" "$ROOT/ready-commit"
[ -s "$PD/runtime.pre-airports.bak" ] || fail "persistent backup was removed by signal cleanup"
check_no_commit_temps "$PD"

PD="$TRAPS_ROOT/commit-diskfail"; prepare_probe_data "$PD"
rm -rf "$PD/profiles"
mkdir -p "$PD/profiles"
: > "$PD/profiles/main"
printf 'ovo\tOVO\thttps://a.example/sub?token=DUMMY_A\n' > "$PD/airports.tsv"
chmod 600 "$PD/airports.tsv"
probe_rc=0
probe_out=$(run_probe commit_diskfail "$PD") || probe_rc=$?
assert_eq "$probe_rc" "1" "runtime disk failure probe exit status"
assert_eq "$probe_out" "RC=1 REG_STRLEN=0" "runtime write failure cleanup"
[ ! -e "$PD/runtime.pre-airports.bak" ] || fail "disk failure unexpectedly created persistent backup"
for nt_f in "$PD"/airports.tsv.tmp.* "$PD"/airports.rollback.* "$PD"/runtime.rollback.*; do [ ! -e "$nt_f" ] || fail "disk failure left transaction temp"; done
pass "auth/API/nodes/runtime temp and rollback files cleaned on success, failure, TERM and disk write failure"

echo "[8] controller UI backend: fast status, mode switch, whitelist save"
write_state 1 rule
set_dns_original
reset_runtime_files
: > "$LOG"
/bin/sh "$MOD/service.sh" manual >"$ROOT/daemon-ui.out" 2>&1 &
SVC_PID=$!
for i in $(seq 1 120); do [ "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" = "active" ] && break; sleep 0.1; done
assert_eq "$(cat "$DATA/run/runtime.state" 2>/dev/null || true)" "active" "UI daemon active"
ui=$(/bin/sh "$MOD/ctl.sh" ui-status)
assert_no_sensitive "ctl ui-status" "$ui"
printf '%s' "$ui" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["mode"]=="whitelist" and d["enabled"] is True and d["runtimeState"]=="active" and d["mihomoRunning"] is True and d["rulesIntact"] is True and d["whitelistCount"]==3; assert "secret" not in d'

GROUPS_FIXTURE='{"proxies":{"DIRECT":{"alive":true,"history":[],"type":"Direct"},"🔰 节点选择":{"all":["♻️ 稳定回退"],"now":"♻️ 稳定回退","type":"Selector"},"♻️ 稳定回退":{"all":["[ovo|OVO 机场] 日本JP-HY2","[ovo|OVO 机场] US洛杉矶2X-Reality电信用"],"now":"[ovo|OVO 机场] 日本JP-HY2","type":"Fallback"},"🤖 人工智能":{"now":"[ovo|OVO 机场] US洛杉矶2X-Reality电信用","type":"Fallback"}}}'
PROVIDERS_FIXTURE='{"providers":{"default":{"vehicleType":"Compatible","proxies":[{"name":"SHOULD_NOT_OUTPUT","type":"Vless","alive":true}]},"ovo":{"name":"ovo","vehicleType":"HTTP","proxies":[{"alive":true,"history":[{"delay":100,"time":"x"},{"delay":73,"time":"x"}],"name":"[ovo|OVO 机场] 日本JP-HY2","type":"Hysteria2","password":"LEAK_PASSWORD","url":"vless://LEAK_URI"},{"alive":false,"history":[{"delay":0,"time":"x"}],"name":"[ovo|OVO 机场] US洛杉矶2X-Reality电信用","type":"Vless","uuid":"LEAK_UUID","secret":"LEAK_SECRET"},{"alive":true,"history":[{"delay":180,"time":"x"}],"name":"[ovo|OVO 机场] 香港-优化","type":"Vmess","token":"LEAK_TOKEN"},{"alive":true,"history":[],"name":"[ovo|OVO 机场] 新加坡-优化-GPT","type":"Vmess"},{"alive":false,"history":[],"name":"[ovo|OVO 机场] UnknownRegion","type":"Trojan"}]},"air2":{"name":"air2","vehicleType":"HTTP","proxies":[{"alive":true,"history":[{"delay":999,"time":"x"}],"name":"[air2|同名机场] 日本JP-HY2","type":"Hysteria2","uuid":"LEAK_DUP"}]}}}'
printf '%s' "$GROUPS_FIXTURE" > "$ROOT/groups.json"
printf '%s' "$PROVIDERS_FIXTURE" > "$ROOT/providers.json"
: > "$LOG"
nodes=$(MOCK_CURL_CODE=200 MOCK_GROUPS_FILE="$ROOT/groups.json" MOCK_PROVIDERS_FILE="$ROOT/providers.json" /bin/sh "$MOD/ctl.sh" ui-nodes) || fail "ctl ui-nodes failed"
printf '%s' "$nodes" > "$ROOT/ui-nodes.json"
printf '%s' "$nodes" | python3 -c 'import json,sys; d=json.load(sys.stdin); p="[ovo|OVO 机场] "; assert d["main"]["exit"]==p+"日本JP-HY2" and d["main"]["exitId"]=="ovo:"+p+"日本JP-HY2" and d["main"]["region"]=="日本" and d["main"]["delay"]==73 and d["main"]["alive"] is True; assert d["auto"]["exit"]==p+"日本JP-HY2" and d["auto"]["exitId"]=="ovo:"+p+"日本JP-HY2"; assert d["ai"]["exit"]==p+"US洛杉矶2X-Reality电信用" and d["ai"]["region"]=="美国" and d["ai"]["delay"]==0 and d["ai"]["alive"] is False; rows={n["name"]:(n["region"],n["delay"],n["alive"],n["type"]) for n in d["nodes"]}; assert len(rows)==6 and rows[p+"日本JP-HY2"][1]==73 and rows["[air2|同名机场] 日本JP-HY2"][1]==999 and rows[p+"香港-优化"][0]=="香港" and rows[p+"新加坡-优化-GPT"][0]=="新加坡" and rows[p+"UnknownRegion"][0]=="其他"; assert "SHOULD_NOT_OUTPUT" not in rows' || fail "ui-nodes allowlisted projection assertions"
for leak in LEAK_PASSWORD LEAK_URI LEAK_UUID LEAK_SECRET LEAK_TOKEN LEAK_DUP SHOULD_NOT_OUTPUT password uuid secret token vless://; do
  case "$nodes" in *"$leak"*) fail "ui-nodes leaked forbidden raw field";; esac
done
grep -Fq 'AUTH_CONFIG_OK mode=600' "$LOG" || fail "ui-nodes auth was not a private curl config"
if ls "$DATA/run"/nodes-groups.*.json "$DATA/run"/nodes-providers.*.json "$DATA/run"/nodes-auth.*.cfg >/dev/null 2>&1; then fail "ui-nodes private temporary files were not removed"; fi
assert_no_sensitive "ctl ui-nodes" "$nodes"
pass "ui-nodes structured allowlist: route regions, latency, alive, all proxies; raw fields discarded"

: > "$LOG"
selected=$(printf '[ovo|OVO 机场] 日本JP-HY2\n' | MOCK_CURL_CODE=204 /bin/sh "$MOD/ctl.sh" ui-select-node)
printf '%s' "$selected" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["ok"] is True and d["selected"]=="[ovo|OVO 机场] 日本JP-HY2"'
grep -Fq -- "-X PUT" "$LOG" || fail "manual node selection did not PUT selector"
grep -Fq "/proxies/%F0%9F%94%B0%20%E8%8A%82%E7%82%B9%E9%80%89%E6%8B%A9" "$LOG" || fail "manual node selection used wrong selector path"
grep -Fq '{"name":"[ovo|OVO 机场] 日本JP-HY2"}' "$LOG" || fail "manual node selection body missing target"
grep -Fq -- "-X DELETE" "$LOG" || fail "manual node selection did not close old connections"
: > "$LOG"
if printf '\n' | /bin/sh "$MOD/ctl.sh" ui-select-node >/dev/null 2>&1; then fail "empty node name accepted"; fi
[ ! -s "$LOG" ] || fail "invalid node name invoked curl"
pass "manual node selection sends target via stdin, changes only main selector and clears old connections"

NEWLIST='com.android.chrome
org.telegram.messenger
com.openai.chatgpt
'
ui=$(printf '%s' "$NEWLIST" | /bin/sh "$MOD/ctl.sh" ui-set-whitelist)
printf '%s' "$ui" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["mode"]=="whitelist" and d["runtimeState"]=="active" and d["whitelistCount"]==3 and d["rulesIntact"] is True'
grep -Fxq 'com.openai.chatgpt' "$DATA/whitelist.conf" || fail "UI whitelist save did not add ChatGPT"
if grep -Fxq 'com.google.android.gms' "$DATA/whitelist.conf"; then fail "UI whitelist save did not remove unchecked GMS"; fi
pass "ui-status fast JSON and ui-set-whitelist stdin save"

ui=$(/bin/sh "$MOD/ctl.sh" mode global)
printf '%s' "$ui" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["mode"]=="global" and d["enabled"] is True and d["proxyMode"]=="global" and d["appMode"]=="all" and d["runtimeState"]=="active" and d["rulesIntact"] is True'
grep -Fq -- "-X PUT" "$LOG" || fail "global mode did not select GLOBAL group via PUT"
grep -Fq "/proxies/GLOBAL" "$LOG" || fail "global mode missing GLOBAL path"
grep -Fq '{"name":"🔰 节点选择"}' "$LOG" || fail "global mode did not bind GLOBAL to the stable auto selector"
pass "mode global uses GLOBAL→节点选择→自动选择 and reports active"

ui=$(/bin/sh "$MOD/ctl.sh" mode off)
printf '%s' "$ui" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["mode"]=="off" and d["enabled"] is False and d["runtimeState"]=="stopped" and d["mihomoRunning"] is False'
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "mode off restores Private DNS"
[ ! -e "$DATA/private_dns.backup" ] || fail "mode off left DNS backup"
pass "mode off disables proxy and restores DNS"

ui=$(/bin/sh "$MOD/ctl.sh" mode whitelist)
printf '%s' "$ui" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["mode"]=="whitelist" and d["enabled"] is True and d["runtimeState"]=="active" and d["rulesIntact"] is True and d["whitelistCount"]==3'
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "off" "mode whitelist reapplies DNS off"
[ -f "$DATA/private_dns.backup" ] || fail "mode whitelist missing DNS backup"
kill -TERM "$(cat "$DATA/run/daemon.pid")"
wait "$SVC_PID" || true
SVC_PID=""
assert_eq "$(cat "$SETTINGS_DIR/global_private_dns_mode")" "opportunistic" "UI test daemon cleanup restored DNS"
pass "mode whitelist restores active per-app proxy; daemon cleanup"

echo "ALL HOST TESTS PASSED"
