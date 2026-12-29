#!/system/bin/sh
# Synchronous control CLI for TProxy Meta (invoked by Android App via su -c)
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/airports.sh"
CMFA_DIR="${TPROXY_CMFA_DIR:-/data/user/0/com.github.metacubex.clash.meta/files/imported}"

json_escape() {
  # Valid JSON string escaping for arbitrary status text:
  # backslash, quote, CR, LF, TAB are escaped; other C0 controls and DEL are
  # replaced by a space so a hostile SSID/error message cannot break the JSON.
  # Do not use tr character ranges here: Android toybox tr corrupts ordinary
  # punctuation such as '-' and '_' when given multi-range octal SET1.
  printf '%s' "$1" | awk '
    BEGIN { ORS = "" }
    function clean(s,   out, i, c, k, bad) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1); bad = 0
        if (c != "\t" && c != "\r") {
          for (k = 1; k < 32; k++) if (c == sprintf("%c", k)) { bad = 1; break }
        }
        if (c == sprintf("%c", 127)) bad = 1
        out = out (bad ? " " : c)
      }
      return out
    }
    {
      line = clean($0)
      gsub(/\\/, "\\\\", line)
      gsub(/"/, "\\\"", line)
      gsub(/\r/, "\\r", line)
      gsub(/\t/, "\\t", line)
      if (NR > 1) printf "\\n"
      printf "%s", line
    }'
}

cmd_status() {
  load_state
  rstate=$(cat "$RUNTIME_STATEFILE" 2>/dev/null || echo "stopped")
  mrun="false"
  mpid=""
  if is_mihomo_running; then
    mrun="true"
    mpid=$(cat "$MIHOMO_PIDFILE" 2>/dev/null)
  fi
  drun="false"
  daemon_running && drun="true"
  rintact="false"
  rules_intact && rintact="true"
  cur_ssid=$(get_current_wifi_ssid)
  onbypass="false"
  if [ -n "$cur_ssid" ] && is_ssid_in_bypass_list "$cur_ssid"; then
    onbypass="true"
  fi
  lerr=$(cat "$LAST_ERRFILE" 2>/dev/null)
  if [ "$rstate" = active ] && { [ "$mrun" != true ] || [ "$rintact" != true ]; }; then
    rstate=error
    lerr="内核或路由失效，等待守护进程恢复"
  fi
  if [ "$ENABLED" = 1 ] && [ "$drun" != true ]; then
    rstate=error
    lerr="守护进程未运行，请重载"
  fi
  vpncnt=0
  if [ "$BYPASS_VPN_APPS" = "1" ]; then
    for _ in $(get_vpn_uids); do vpncnt=$((vpncnt + 1)); done
  fi
  wlcnt=$(awk '!/^[[:space:]]*(#|$)/{c++} END{print c+0}' "$WHITELIST_CONF" 2>/dev/null || echo 0)
  blcnt=$(awk '!/^[[:space:]]*(#|$)/{c++} END{print c+0}' "$BLACKLIST_CONF" 2>/dev/null || echo 0)
  wificnt=$(awk '!/^[[:space:]]*(#|$)/{c++} END{print c+0}' "$WIFI_BYPASS_CONF" 2>/dev/null || echo 0)
  secret_configured=false
  [ -s "$SECRET_FILE" ] && secret_configured=true
  private_dns_backed_up=false
  private_dns_snapshot_valid && private_dns_backed_up=true
  active_iface=$(get_active_interface)
  ipv4_addr=$(get_interface_ipv4 "$active_iface")
  ipv6_addr=$(get_interface_ipv6 "$active_iface")
  # Never include the API secret itself in status. Controller callers use the
  # restricted `ctl.sh api <operation>` gateway; no command returns the secret.
  printf '{"enabled":%s,"runtimeState":"%s","mihomoRunning":%s,"mihomoPid":"%s","daemonRunning":%s,"rulesIntact":%s,"activeProfile":"%s","proxyMode":"%s","appMode":"%s","wifiAutoSleep":%s,"currentWifiSsid":"%s","onBypassWifi":%s,"wifiBypassCount":%d,"restoreOnBoot":%s,"bypassVpnApps":%s,"vpnBypassCount":%d,"whitelistCount":%d,"blacklistCount":%d,"apiSecretConfigured":%s,"apiPort":%d,"mixedPort":%d,"tproxyPort":%d,"dnsPort":%d,"privateDnsMode":"off-for-proxied-apps","privateDnsBackedUp":%s,"ipv6Policy":"block-external-for-proxied-apps","hotspotClients":"unsupported-output-only","activeInterface":"%s","ipv4Address":"%s","ipv6Address":"%s","lastError":"%s"}\n' \
    "$([ "$ENABLED" = "1" ] && echo true || echo false)" \
    "$(json_escape "$rstate")" \
    "$mrun" \
    "$(json_escape "$mpid")" \
    "$drun" \
    "$rintact" \
    "$(json_escape "$ACTIVE_PROFILE")" \
    "$(json_escape "$PROXY_MODE")" \
    "$(json_escape "$APP_MODE")" \
    "$([ "$WIFI_AUTO_SLEEP" = "1" ] && echo true || echo false)" \
    "$(json_escape "$cur_ssid")" \
    "$onbypass" \
    "$wificnt" \
    "$([ "$RESTORE_ON_BOOT" = "1" ] && echo true || echo false)" \
    "$([ "$BYPASS_VPN_APPS" = "1" ] && echo true || echo false)" \
    "$vpncnt" "$wlcnt" "$blcnt" \
    "$secret_configured" \
    "$API_PORT" "$MIXED_PORT" "$TPROXY_PORT" "$DNS_PORT" \
    "$private_dns_backed_up" \
    "$(json_escape "$active_iface")" \
    "$(json_escape "$ipv4_addr")" \
    "$(json_escape "$ipv6_addr")" \
    "$(json_escape "$lerr")"
}

# Fast JSON status for the controller UI. It deliberately avoids PackageManager
# scans (cmd package list/query-services) so opening the UI does not take 10s
# and does not trigger extra binder work. Secrets are never included.
cmd_ui_status() {
  load_state
  rstate=$(cat "$RUNTIME_STATEFILE" 2>/dev/null || echo "stopped")
  mrun=false
  is_mihomo_running && mrun=true
  drun=false
  daemon_running && drun=true
  rintact=false
  rules_intact && rintact=true
  wlcnt=$(awk '!/^[[:space:]]*(#|$)/{c++} END{print c+0}' "$WHITELIST_CONF" 2>/dev/null || echo 0)
  mode=off
  if [ "$ENABLED" = "1" ]; then
    if [ "$APP_MODE" = "whitelist" ] && [ "$PROXY_MODE" = "rule" ]; then
      mode=whitelist
    elif [ "$APP_MODE" = "all" ] && [ "$PROXY_MODE" = "global" ]; then
      mode=global
    else
      mode=custom
    fi
  fi
  pdns=false
  private_dns_snapshot_valid && pdns=true
  lerr=$(cat "$LAST_ERRFILE" 2>/dev/null)
  printf '{"runtimeState":"%s","enabled":%s,"mode":"%s","proxyMode":"%s","appMode":"%s","mihomoRunning":%s,"daemonRunning":%s,"rulesIntact":%s,"whitelistCount":%d,"privateDnsBackedUp":%s,"lastError":"%s"}\n' \
    "$(json_escape "$rstate")" \
    "$([ "$ENABLED" = "1" ] && echo true || echo false)" \
    "$(json_escape "$mode")" \
    "$(json_escape "$PROXY_MODE")" \
    "$(json_escape "$APP_MODE")" \
    "$mrun" "$drun" "$rintact" "$wlcnt" "$pdns" \
    "$(json_escape "$lerr")"
}

ensure_daemon_alive() {
  daemon_running && return 0
  nohup /system/bin/sh "$MODDIR/service.sh" manual </dev/null >/dev/null 2>&1 &
  for tick in 1 2 3 4 5; do
    sleep 0.1
    daemon_running && break
  done
}

cmd="$1"
shift || true

case "$cmd" in
  status)
    cmd_status
    ;;
  ui-status)
    cmd_ui_status
    ;;
  ui-nodes)
    # Read-only allowlisted node snapshot: current effective main/AI exit,
    # region, protocol, last latency, alive flag and all real proxy nodes.
    # Raw /proxies JSON and credentials never leave the parser.
    mihomo_nodes_snapshot
    ;;
  ui-select-node)
    # Manually select the main node. The target name arrives on stdin so
    # spaces/quotes/Unicode never become shell or curl command arguments.
    # Only the built-in main selector may be changed; raw API objects and
    # credentials are never returned.
    IFS= read -r _ui_node || _ui_node=""
    case "$_ui_node" in
      ''|*'
'*|*'
'*) printf '{"ok":false,"error":"节点名称无效"}\n'; exit 1 ;;
    esac
    [ "${#_ui_node}" -le 256 ] || { printf '{"ok":false,"error":"节点名称过长"}\n'; exit 1; }
    lock_acquire || { printf '{"ok":false,"error":"操作锁获取失败"}\n'; exit 1; }
    load_state
    if ! is_mihomo_running; then
      lock_release
      printf '{"ok":false,"error":"代理内核未运行"}\n'
      exit 1
    fi
    _ui_node_json=$(json_escape "$_ui_node")
    if API_TIMEOUT=10 mihomo_api_request PUT "/proxies/%F0%9F%94%B0%20%E8%8A%82%E7%82%B9%E9%80%89%E6%8B%A9" "{\"name\":\"$_ui_node_json\"}"; then
      # Existing sockets stay pinned to the previous outbound until closed.
      API_TIMEOUT=8 mihomo_api_request DELETE /connections >/dev/null 2>&1 || true
      lock_release
      printf '{"ok":true,"selected":"%s"}\n' "$_ui_node_json"
      exit 0
    fi
    lock_release
    printf '{"ok":false,"error":"节点已失效或不在主选择列表中"}\n'
    exit 1
    ;;
  airports-list)
    load_state
    airports_list_json
    ;;
  airport-add)
    lock_acquire || exit 1
    load_state
    rc=0
    airport_add_from_stdin || rc=$?
    lock_release
    ensure_daemon_alive
    exit "$rc"
    ;;
  airport-delete)
    lock_acquire || exit 1
    load_state
    rc=0
    airport_delete "$1" || rc=$?
    lock_release
    ensure_daemon_alive
    exit "$rc"
    ;;
  airport-refresh)
    lock_acquire || exit 1
    load_state
    rc=0
    airport_refresh "$1" || rc=$?
    lock_release
    exit "$rc"
    ;;
  mode)
    target_mode="$1"
    case "$target_mode" in off|whitelist|global) ;; *) echo "Usage: ctl.sh mode off|whitelist|global" >&2; exit 2;; esac
    lock_acquire || exit 1
    load_state
    case "$target_mode" in
      off)
        ENABLED=0
        ;;
      whitelist)
        ENABLED=1
        APP_MODE=whitelist
        PROXY_MODE=rule
        ;;
      global)
        ENABLED=1
        APP_MODE=all
        PROXY_MODE=global
        ;;
    esac
    save_state || { lock_release; exit 1; }
    reconcile 1
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_ui_status
    exit "$rc"
    ;;
  ui-set-whitelist)
    lock_acquire || exit 1
    tmp="${WHITELIST_CONF}.ui.tmp.$$"
    cat > "$tmp" || { lock_release; exit 1; }
    chmod 600 "$tmp"
    mv "$tmp" "$WHITELIST_CONF" || { rm -f "$tmp"; lock_release; exit 1; }
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_ui_status
    exit "$rc"
    ;;
  start)
    lock_acquire || exit 1
    load_state
    ENABLED=1
    save_state || exit 1
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  force-start)
    # Temporarily override auto-sleep for the currently connected bypass Wi-Fi.
    lock_acquire || exit 1
    load_state
    ENABLED=1
    cur_ssid=$(get_current_wifi_ssid)
    if [ -n "$cur_ssid" ] && is_ssid_in_bypass_list "$cur_ssid"; then
      printf '%s' "$cur_ssid" > "$WIFI_OVERRIDE"
    fi
    save_state || exit 1
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  stop)
    lock_acquire || exit 1
    load_state
    ENABLED=0
    save_state || exit 1
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  toggle)
    lock_acquire || exit 1
    load_state
    if [ "$ENABLED" = "1" ]; then
      ENABLED=0
    else
      ENABLED=1
    fi
    save_state || exit 1
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  resume-wifi)
    lock_acquire || exit 1
    rm -f "$WIFI_OVERRIDE"
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  reload)
    lock_acquire || exit 1
    reconcile 1
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  set)
    key="$1"
    val="$2"
    case "$key" in
      ACTIVE_PROFILE) valid_id "$val" && [ -f "$PROFILES_DIR/$val/runtime.yaml" ] || exit 2;;
      PROXY_MODE) case "$val" in rule|global|direct) ;; *) exit 2;; esac;;
      APP_MODE) case "$val" in all|whitelist|blacklist) ;; *) exit 2;; esac;;
      *) case "$val" in 0|1) ;; *) exit 2;; esac;;
    esac
    lock_acquire || exit 1
    load_state
    need_restart=0
    previous_value=""
    case "$key" in
      ENABLED) previous_value="$ENABLED"; ENABLED="$val" ;;
      ACTIVE_PROFILE) previous_value="$ACTIVE_PROFILE"; ACTIVE_PROFILE="$val"; need_restart=1 ;;
      PROXY_MODE) previous_value="$PROXY_MODE"; PROXY_MODE="$val" ;;
      APP_MODE) previous_value="$APP_MODE"; APP_MODE="$val" ;;
      WIFI_AUTO_SLEEP) previous_value="$WIFI_AUTO_SLEEP"; WIFI_AUTO_SLEEP="$val"; rm -f "$WIFI_OVERRIDE" ;;
      RESTORE_ON_BOOT) previous_value="$RESTORE_ON_BOOT"; RESTORE_ON_BOOT="$val" ;;
      BYPASS_VPN_APPS) previous_value="$BYPASS_VPN_APPS"; BYPASS_VPN_APPS="$val" ;;
      *) lock_release; echo "Unknown key: $key" >&2; exit 2 ;;
    esac
    save_state || exit 1
    if [ "$key" = "PROXY_MODE" ]; then
      # Never edit runtime.yaml. If the kernel is live, change its mode in
      # memory through the authenticated API; otherwise the saved state is
      # applied by start_mihomo() on the next start.
      if is_mihomo_running; then
        if mihomo_set_mode "$PROXY_MODE"; then
          log_msg "proxy mode changed at runtime to $PROXY_MODE"
          rc=0
        else
          PROXY_MODE="$previous_value"
          save_state || true
          echo "Failed to apply proxy mode; previous mode restored" >&2
          rc=1
        fi
      else
        rc=0
      fi
    else
      reconcile "$need_restart"
      rc=$?
    fi
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  api)
    # Controller-safe gateway: ctl.sh authenticates to mihomo internally and
    # returns only the allowlisted API response. The secret never crosses
    # stdout to the calling app. Supported:
    #   api version|rules|connections
    #   api close-connections
    #   api refresh <provider>
    # Raw configs/proxies/providers dumps are intentionally not exposed.
    mihomo_api_proxy "$@"
    rc=$?
    [ "$rc" = 2 ] && echo "Unsupported or invalid API operation" >&2
    exit "$rc"
    ;;
  get-wifi-bypass)
    cat "$WIFI_BYPASS_CONF" 2>/dev/null || true
    ;;
  set-wifi-bypass)
    lock_acquire || exit 1
    tmp="${WIFI_BYPASS_CONF}.tmp.$$"
    cat > "$tmp" || exit 1
    chmod 600 "$tmp"
    mv "$tmp" "$WIFI_BYPASS_CONF" || exit 1
    rm -f "$WIFI_OVERRIDE"
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  list-saved-wifi)
    list_saved_wifi
    ;;
  switch-profile)
    pid="$1"
    valid_id "$pid" || exit 2
    [ -n "$pid" ] || exit 2
    [ -f "$PROFILES_DIR/$pid/runtime.yaml" ] || { echo "Profile not found: $pid" >&2; exit 1; }
    lock_acquire || exit 1
    load_state
    previous="$ACTIVE_PROFILE"
    ACTIVE_PROFILE="$pid"
    save_state || exit 1
    reconcile 1
    rc=$?
    if [ "$rc" != 0 ] && [ "$previous" != "$ACTIVE_PROFILE" ]; then
      ACTIVE_PROFILE="$previous"
      save_state || exit 1
      reconcile 1
      echo "切换失败，已恢复原配置" >&2
    fi
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  get-profiles)
    # Do not return index.json: older/newer indexes may contain provider URLs,
    # tokens or arbitrary custom fields. Enumerating validated directory IDs
    # gives callers only the allowlisted profile identifiers.
    printf '['
    _first=1
    for _d in "$PROFILES_DIR"/*; do
      [ -d "$_d" ] || continue
      _pid=${_d##*/}
      valid_id "$_pid" || continue
      if [ "$_first" = 1 ]; then _first=0; else printf ','; fi
      printf '"%s"' "$_pid"
    done
    printf ']\n'
    ;;
  commit-profile)
    pid="$1"
    token="$2"
    valid_id "$pid" && valid_id "$token" && [ "$pid" != "$token" ] || exit 2
    case "$token" in stage_*) ;; *) exit 2;; esac
    lock_acquire || exit 1
    stage="$PROFILES_DIR/$token"
    dest="$PROFILES_DIR/$pid"
    [ -s "$stage/raw.yaml" ] && [ -s "$stage/runtime.yaml" ] || exit 1
    # raw.yaml is the untouched source; runtime.yaml is the independently
    # generated candidate. Validate its security-critical semantics before it
    # can ever become the active runtime.
    if ! validate_runtime_semantics "$stage/runtime.yaml"; then
      echo "Rejected generated runtime: $runtime_semantic_error" >&2
      lock_release
      exit 1
    fi
    ensure_profile_workdir "$pid"
    if ! "$BIN" -t -d "$dest/workdir" -f "$stage/runtime.yaml" > "$RUNDIR/test.out" 2>&1; then
      echo "mihomo rejected the staged runtime config" >&2
      rm -f "$RUNDIR/test.out"
      lock_release
      exit 1
    fi
    if [ -f "$dest/raw.yaml" ]; then
      cp "$dest/raw.yaml" "$stage/previous" || exit 1
    fi
    mv "$stage/raw.yaml" "$dest/raw.yaml" || exit 1
    if ! mv "$stage/runtime.yaml" "$dest/runtime.yaml"; then
      if [ -f "$stage/previous" ]; then mv "$stage/previous" "$dest/raw.yaml"; else rm -f "$dest/raw.yaml"; fi
      exit 1
    fi
    chmod 600 "$dest/runtime.yaml" "$dest/raw.yaml" 2>/dev/null || true
    rm -rf "$stage"
    lock_release
    echo OK
    ;;
  write-profile)
    pid="$1"
    valid_id "$pid" || exit 2
    kind="$2"
    [ -n "$pid" ] && [ -n "$kind" ] || exit 2
    case "$kind" in
      raw|runtime) ;;
      *) exit 2 ;;
    esac
    mkdir -p "$PROFILES_DIR/$pid"
    ensure_profile_workdir "$pid"
    tmp="$PROFILES_DIR/$pid/${kind}.yaml.tmp.$$"
    cat > "$tmp" || exit 1
    chmod 600 "$tmp"
    if [ "$kind" = "runtime" ]; then
      if ! validate_runtime_semantics "$tmp"; then
        echo "Rejected runtime config: $runtime_semantic_error" >&2
        rm -f "$tmp"
        exit 1
      fi
    fi
    mv "$tmp" "$PROFILES_DIR/$pid/${kind}.yaml" || exit 1
    echo "OK"
    ;;
  read-profile)
    pid="$1"
    valid_id "$pid" || exit 2
    kind="${2:-raw}"
    case "$kind" in raw|runtime) ;; *) exit 2;; esac
    f="$PROFILES_DIR/$pid/${kind}.yaml"
    [ -f "$f" ] || exit 1
    bytes=$(wc -c < "$f" | tr -d ' ')
    digest=$(sha256sum "$f" 2>/dev/null | awk '{print $1}')
    case "$digest" in *[!0-9a-f]*|'') digest="" ;; esac
    printf '{"profile":"%s","kind":"%s","bytes":%d,"sha256":"%s"}\n' "$pid" "$kind" "$bytes" "$digest"
    ;;
  delete-profile)
    pid="$1"
    valid_id "$pid" || exit 2
    [ -n "$pid" ] || exit 2
    case "$pid" in
      */*|*..*) exit 2 ;;
    esac
    lock_acquire || exit 1
    load_state
    [ "$pid" != "$ACTIVE_PROFILE" ] || { echo "不可删除使用中的配置" >&2; exit 1; }
    rm -rf "$PROFILES_DIR/$pid" || exit 1
    lock_release
    echo "OK"
    ;;
  test-config)
    pid="$1"
    valid_id "$pid" || exit 2
    [ -n "$pid" ] || exit 2
    validate_runtime_semantics "$PROFILES_DIR/$pid/runtime.yaml" || {
      echo "Invalid runtime config: $runtime_semantic_error" >&2
      exit 1
    }
    ensure_profile_workdir "$pid"
    "$BIN" -t -d "$PROFILES_DIR/$pid/workdir" -f "$PROFILES_DIR/$pid/runtime.yaml" > "$RUNDIR/test.out" 2>&1
    rc=$?
    rm -f "$RUNDIR/test.out"
    if [ "$rc" = 0 ]; then
      printf '{"ok":true,"exitCode":0}\n'
    else
      printf '{"ok":false,"exitCode":%d}\n' "$rc"
    fi
    exit "$rc"
    ;;
  get-packages)
    kind="$1"
    case "$kind" in
      whitelist) cat "$WHITELIST_CONF" 2>/dev/null || true ;;
      blacklist) cat "$BLACKLIST_CONF" 2>/dev/null || true ;;
      *) exit 2 ;;
    esac
    ;;
  set-packages)
    kind="$1"
    case "$kind" in
      whitelist) target="$WHITELIST_CONF" ;;
      blacklist) target="$BLACKLIST_CONF" ;;
      *) exit 2 ;;
    esac
    lock_acquire || exit 1
    tmp="${target}.tmp.$$"
    cat > "$tmp" || exit 1
    chmod 600 "$tmp"
    mv "$tmp" "$target" || exit 1
    reconcile 0
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
    ;;
  logs)
    echo "=== Daemon Log ==="
    tail -n 60 "$LOGFILE" 2>/dev/null | redact_stream || echo "(empty)"
    echo ""
    echo "=== Mihomo Core Log ==="
    tail -n 80 "$MIHOMO_LOG" 2>/dev/null | redact_stream || echo "(empty)"
    ;;
  list-cmfa)
    if [ -d "$CMFA_DIR" ]; then
      for d in "$CMFA_DIR"/*; do
        [ -f "$d/config.yaml" ] && echo "$(basename "$d")"
      done
    fi | redact_stream
    ;;
  read-cmfa)
    uuid="$1"
    valid_id "$uuid" || exit 2
    f="$CMFA_DIR/$uuid/config.yaml"
    [ -f "$f" ] || exit 1
    bytes=$(wc -c < "$f" | tr -d ' ')
    digest=$(sha256sum "$f" 2>/dev/null | awk '{print $1}')
    case "$digest" in *[!0-9a-f]*|'') digest="" ;; esac
    printf '{"uuid":"%s","bytes":%d,"sha256":"%s"}\n' "$uuid" "$bytes" "$digest"
    ;;
  *)
    echo "Usage: ctl.sh {status|ui-status|ui-nodes|ui-select-node|airports-list|airport-add|airport-delete|airport-refresh|mode|api|start|force-start|resume-wifi|stop|toggle|reload|set|get-wifi-bypass|set-wifi-bypass|list-saved-wifi|switch-profile|get-profiles|write-profile|read-profile|delete-profile|test-config|get-packages|ui-set-whitelist|set-packages|logs|list-cmfa|read-cmfa}" >&2
    exit 2
    ;;
esac
