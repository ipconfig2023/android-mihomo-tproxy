#!/system/bin/sh
# Synchronous control CLI for TProxy Meta (invoked by Android App via su -c)
MODDIR=${0%/*}
. "$MODDIR/lib.sh"

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\r//g' | tr '\n' ' '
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
  sec=$(cat "$SECRET_FILE" 2>/dev/null)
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

  printf '{"enabled":%s,"runtimeState":"%s","mihomoRunning":%s,"mihomoPid":"%s","daemonRunning":%s,"rulesIntact":%s,"activeProfile":"%s","proxyMode":"%s","appMode":"%s","wifiAutoSleep":%s,"currentWifiSsid":"%s","onBypassWifi":%s,"wifiBypassCount":%d,"restoreOnBoot":%s,"bypassVpnApps":%s,"vpnBypassCount":%d,"whitelistCount":%d,"blacklistCount":%d,"secret":"%s","apiPort":%d,"mixedPort":%d,"tproxyPort":%d,"lastError":"%s"}\n' \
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
    "$(json_escape "$sec")" \
    "$API_PORT" "$MIXED_PORT" "$TPROXY_PORT" \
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
    case "$key" in
      ENABLED) ENABLED="$val" ;;
      ACTIVE_PROFILE) ACTIVE_PROFILE="$val"; need_restart=1 ;;
      PROXY_MODE) PROXY_MODE="$val" ;;
      APP_MODE) APP_MODE="$val" ;;
      WIFI_AUTO_SLEEP) WIFI_AUTO_SLEEP="$val"; rm -f "$WIFI_OVERRIDE" ;;
      RESTORE_ON_BOOT) RESTORE_ON_BOOT="$val" ;;
      BYPASS_VPN_APPS) BYPASS_VPN_APPS="$val" ;;
      *) lock_release; echo "Unknown key: $key" >&2; exit 2 ;;
    esac
    save_state || exit 1
    if [ "$key" = "PROXY_MODE" ]; then
      # Also patch runtime.yaml mode line so restarts keep it
      cfg="$PROFILES_DIR/$ACTIVE_PROFILE/runtime.yaml"
      [ -f "$cfg" ] && sed -i "s|^mode:.*|mode: ${PROXY_MODE}|" "$cfg" 2>/dev/null || true
    else
      reconcile "$need_restart"
    fi
    rc=$?
    lock_release
    ensure_daemon_alive
    cmd_status
    exit $rc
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
    if [ -f "$PROFILES_DIR/index.json" ]; then
      cat "$PROFILES_DIR/index.json"
    else
      echo "[]"
    fi
    ;;
  save-profiles)
    tmp="$PROFILES_DIR/index.json.tmp.$$"
    cat > "$tmp" || exit 1
    chmod 600 "$tmp"
    mv "$tmp" "$PROFILES_DIR/index.json" || exit 1
    echo "OK"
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
    ensure_profile_workdir "$pid"
    "$BIN" -t -d "$dest/workdir" -f "$stage/runtime.yaml" 2>&1 || exit 1
    if [ -f "$dest/raw.yaml" ]; then
      cp "$dest/raw.yaml" "$stage/previous" || exit 1
    fi
    mv "$stage/raw.yaml" "$dest/raw.yaml" || exit 1
    if ! mv "$stage/runtime.yaml" "$dest/runtime.yaml"; then
      if [ -f "$stage/previous" ]; then mv "$stage/previous" "$dest/raw.yaml"; else rm -f "$dest/raw.yaml"; fi
      exit 1
    fi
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
    mv "$tmp" "$PROFILES_DIR/$pid/${kind}.yaml" || exit 1
    echo "OK"
    ;;
  read-profile)
    pid="$1"
    valid_id "$pid" || exit 2
    kind="${2:-raw}"
    case "$kind" in raw|runtime) ;; *) exit 2;; esac
    f="$PROFILES_DIR/$pid/${kind}.yaml"
    [ -f "$f" ] && cat "$f" || exit 1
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
    ensure_profile_workdir "$pid"
    "$BIN" -t -d "$PROFILES_DIR/$pid/workdir" -f "$PROFILES_DIR/$pid/runtime.yaml" 2>&1
    exit $?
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
    tail -n 60 "$LOGFILE" 2>/dev/null || echo "(empty)"
    echo ""
    echo "=== Mihomo Core Log ==="
    tail -n 80 "$MIHOMO_LOG" 2>/dev/null || echo "(empty)"
    ;;
  list-cmfa)
    base="/data/user/0/com.github.metacubex.clash.meta/files/imported"
    if [ -d "$base" ]; then
      for d in "$base"/*; do
        [ -f "$d/config.yaml" ] && echo "$(basename "$d")"
      done
    fi
    ;;
  read-cmfa)
    uuid="$1"
    case "$uuid" in
      */*|*..*) exit 2 ;;
    esac
    f="/data/user/0/com.github.metacubex.clash.meta/files/imported/$uuid/config.yaml"
    [ -f "$f" ] && cat "$f" || exit 1
    ;;
  *)
    echo "Usage: ctl.sh {status|start|force-start|resume-wifi|stop|toggle|reload|set|get-wifi-bypass|set-wifi-bypass|list-saved-wifi|switch-profile|get-profiles|save-profiles|write-profile|read-profile|delete-profile|test-config|get-packages|set-packages|logs|list-cmfa|read-cmfa}" >&2
    exit 2
    ;;
esac
