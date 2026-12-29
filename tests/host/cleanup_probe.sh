#!/bin/sh
# Host-only probe for unified transient cleanup. Runs in its own shell process
# so EXIT/HUP/INT/TERM traps can be verified from the parent.
# Usage: cleanup_probe.sh MODE WORKDIR
MODE="$1"
WORK="$2"
MODDIR="${TPROXY_MODDIR:?missing TPROXY_MODDIR}"
. "$MODDIR/lib.sh"
. "$MODDIR/airports.sh"

case "$MODE" in
  auth_ok)
    mihomo_curl_auth_config "$WORK/auth-ok.cfg"
    rc=$?
    echo "RC=$rc"
    exit "$rc"
    ;;
  auth_diskfail)
    mihomo_curl_auth_config "$WORK/no-such-dir/auth.cfg"
    rc=$?
    echo "RC=$rc"
    exit "$rc"
    ;;
  auth_signal)
    mihomo_curl_auth_config "$WORK/auth-hold.cfg" || exit 1
    : > "$MOCK_READY_FILE"
    sleep 3
    echo "RC=0"
    exit 0
    ;;
  api_ok|api_fail)
    if [ "$MODE" = api_fail ]; then MOCK_CURL_FAIL=1; export MOCK_CURL_FAIL; fi
    API_TIMEOUT=1 mihomo_api_request GET /version
    rc=$?
    after=0
    for f in "$RUNDIR"/api-auth.*.cfg "$RUNDIR"/api.out; do [ -e "$f" ] && after=$((after + 1)); done
    echo "RC=$rc AFTER=$after REG_STRLEN=${#TPROXY_TEMP_PATHS}"
    [ "$rc" = 0 ] || [ "$MODE" = api_fail ] || exit 1
    exit 0
    ;;
  nodes_ok|nodes_fail)
    if [ "$MODE" = nodes_fail ]; then MOCK_CURL_FAIL=1; export MOCK_CURL_FAIL; fi
    mihomo_nodes_snapshot > "$WORK/nodes.out"
    rc=$?
    after=0
    for f in "$RUNDIR"/nodes-auth.*.cfg "$RUNDIR"/nodes-groups.*.json "$RUNDIR"/nodes-providers.*.json; do [ -e "$f" ] && after=$((after + 1)); done
    echo "RC=$rc AFTER=$after REG_STRLEN=${#TPROXY_TEMP_PATHS}"
    [ "$rc" = 0 ] || [ "$MODE" = nodes_fail ] || exit 1
    exit 0
    ;;
  api_signal|nodes_signal)
    if [ "$MODE" = api_signal ]; then
      API_TIMEOUT=30 mihomo_api_request GET /version
    else
      API_TIMEOUT=30 mihomo_nodes_snapshot > "$WORK/nodes-signal.out"
    fi
    echo "RC=$?"
    exit 0
    ;;
  commit_ok|commit_fail|commit_signal|commit_diskfail)
    # Isolate runtime commit from the fake daemon. Rendering still uses the
    # real runtime.awk, real 600 secret file, real registry and real static layout.
    ensure_profile_workdir() { return 0; }
    validate_runtime_semantics() { return 0; }
    BIN=/bin/true
    case "$MODE" in
      commit_ok) reconcile() { return 0; } ;;
      commit_fail) reconcile() { return 1; } ;;
      commit_signal)
        reconcile() { : > "$MOCK_READY_FILE"; sleep 3; return 0; }
        ;;
      commit_diskfail) reconcile() { return 0; } ;;
    esac
    _probe_new="$AIRPORTS_FILE.tmp.$$"
    cp "$AIRPORTS_FILE" "$_probe_new" || exit 1
    printf 'air1\tProbe\thttps://c.example/sub?token=DUMMY_C\n' >> "$_probe_new"
    chmod 600 "$_probe_new"
    airports_commit_registry "$_probe_new"
    rc=$?
    echo "RC=$rc REG_STRLEN=${#TPROXY_TEMP_PATHS}"
    exit "$rc"
    ;;
  *)
    echo "unknown probe mode" >&2
    exit 2
    ;;
esac
