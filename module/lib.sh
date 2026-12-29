#!/system/bin/sh
# Shared library for TProxy Meta Root module (KernelSU / Magisk / APatch)
# Root-only test harnesses may redirect these paths/commands via environment
# variables. Production installs leave them unset and use Android defaults.
MODDIR="${TPROXY_MODDIR:-/data/adb/modules/tproxy_meta}"
DATADIR="${TPROXY_DATADIR:-/data/adb/tproxy_meta}"
# Controller/upstream packages whose own network traffic must bypass TPROXY.
# Both the new native controller and the legacy upstream app are exempted.
APP_PKGS="${TPROXY_APP_PKGS:-dev.tproxy.controller io.github.igngserver.tproxymeta}"
umask 077
RUNDIR="$DATADIR/run"
WIFI_OVERRIDE="$RUNDIR/wifi.once"
BIN="$MODDIR/bin/mihomo"

detect_busybox() {
  for bb in \
    /data/adb/ksu/bin/busybox \
    /data/adb/magisk/busybox \
    /data/adb/ap/bin/busybox \
    /system/bin/busybox \
    /system/xbin/busybox; do
    if [ -x "$bb" ]; then
      printf '%s' "$bb"
      return 0
    fi
  done
  command -v busybox 2>/dev/null || true
}

BUSYBOX="${TPROXY_BUSYBOX:-$(detect_busybox)}"
IP="${TPROXY_IP:-/system/bin/ip}"
IPT="${TPROXY_IPTABLES:-/system/bin/iptables}"
IP6T="${TPROXY_IP6TABLES:-/system/bin/ip6tables}"
SS="${TPROXY_SS:-/system/bin/ss}"
CURL_BIN="${TPROXY_CURL:-/system/bin/curl}"
SETTINGS_BIN="${TPROXY_SETTINGS_BIN:-/system/bin/settings}"
FLOCK_BIN="${TPROXY_FLOCK_BIN:-/system/bin/flock}"
PACKAGES_LIST="${TPROXY_PACKAGES_LIST:-/data/system/packages.list}"

STATE_CONF="$DATADIR/state.conf"
SECRET_FILE="$DATADIR/secret"
WHITELIST_CONF="$DATADIR/whitelist.conf"
BLACKLIST_CONF="$DATADIR/blacklist.conf"
WIFI_BYPASS_CONF="$DATADIR/wifi_bypass.conf"
PROFILES_DIR="$DATADIR/profiles"
GEO_DIR="$DATADIR/geo"

DAEMON_PIDFILE="$RUNDIR/daemon.pid"
MIHOMO_PIDFILE="$RUNDIR/mihomo.pid"
RUNTIME_STATEFILE="$RUNDIR/runtime.state"
RUNTIME_MARKER="# tproxy-runtime: generated-by-render-config-v1"
LAST_ERRFILE="$RUNDIR/last_error"
LOGFILE="$RUNDIR/daemon.log"
MIHOMO_LOG="$RUNDIR/mihomo.log"
LOCKFILE="$RUNDIR/op.lock"
ACTIVE_HASHFILE="$RUNDIR/rules.hash"
VPN_CACHE_FILE="$RUNDIR/vpn_uids.cache"
VPN_CACHE_MTIME="$RUNDIR/vpn_uids.mtime"
UID_MAP_CACHE="$RUNDIR/uid_map.cache"
MIHOMO_FIFO="$RUNDIR/mihomo.log.fifo"
REDACTOR_PIDFILE="$RUNDIR/mihomo.redactor.pid"
DNS_BACKUP_MODE="$DATADIR/private_dns_mode.orig"
DNS_BACKUP_SPECIFIER="$DATADIR/private_dns_specifier.orig"
DNS_BACKUP_MARKER="$DATADIR/private_dns.backup"

# Shell state (POSIX functions share these globals; do not declare them local).
LOCK_HELD=0
CLEANUP_DONE=0
UID_MAP_READY=0
UID_MAP_BUILT_AT=0
runtime_semantic_error=""

# Unified transient-file cleanup registry. Functions register every private
# auth/API/runtime/rollback path before creating it; explicit cleanup removes
# only that operation's paths, while EXIT/HUP/INT/TERM traps remove all still
# registered paths. This also covers failed redirections, partial writes,
# chmod failures and signals arriving during an external command.
TPROXY_TEMP_PATHS=""
tproxy_temp_register() {
  for _tpr_path in "$@"; do
    [ -n "$_tpr_path" ] || continue
    case "
$TPROXY_TEMP_PATHS" in
      *"
$_tpr_path
"*) ;;
      *) TPROXY_TEMP_PATHS="${TPROXY_TEMP_PATHS}${_tpr_path}
" ;;
    esac
  done
  return 0
}

tproxy_temp_cleanup() {
  _tpc_old="$TPROXY_TEMP_PATHS"
  _tpc_new=""
  _tpc_rc=0
  while IFS= read -r _tpc_path; do
    [ -n "$_tpc_path" ] || continue
    _tpc_match=0
    if [ "$#" -eq 0 ]; then
      _tpc_match=1
    else
      for _tpc_want in "$@"; do
        [ "$_tpc_path" = "$_tpc_want" ] && _tpc_match=1
      done
    fi
    if [ "$_tpc_match" = 1 ]; then
      rm -f -- "$_tpc_path" 2>/dev/null || _tpc_rc=1
    else
      _tpc_new="${_tpc_new}${_tpc_path}
"
    fi
  done <<EOF
$_tpc_old
EOF
  TPROXY_TEMP_PATHS="$_tpc_new"
  return "$_tpc_rc"
}

tproxy_install_cleanup_traps() {
  trap 'tproxy_temp_cleanup' EXIT
  trap 'tproxy_temp_cleanup; trap - EXIT HUP INT TERM; exit 129' HUP
  trap 'tproxy_temp_cleanup; trap - EXIT HUP INT TERM; exit 130' INT
  trap 'tproxy_temp_cleanup; trap - EXIT HUP INT TERM; exit 143' TERM
}

TPROXY_PORT=7893
MIXED_PORT=7890
DNS_PORT=1053
API_PORT=19093
# Use bit 21 (0x200000) so it never collides with Android netd fwmark bits (0x0000-0xdffff)
FWMARK="0x200000"
# Run mihomo under uid=0, gid=23333 (CAP_NET_ADMIN for TPROXY + clean gid-owner loop bypass without altering fwmark)
MIHOMO_GID=23333
TABLE_ID=100
RULE_PREF=9000

mkdir -p "$RUNDIR" "$DATADIR" "$PROFILES_DIR" "$GEO_DIR"

# Streaming redaction for daemon/core logs. It removes URL query strings
# (which may contain subscription tokens), common credential parameters,
# bearer headers and the literal local API secret before text reaches disk.
redact_stream() {
  # Synchronous filter used by log_msg/sanitize_log_file. The long-lived
  # redactor for mihomo stdout is launched as an external awk process in
  # start_mihomo(), never as a background invocation of this shell function.
  if [ -n "$BUSYBOX" ] && [ -x "$BUSYBOX" ] && [ -r "$MODDIR/redact.awk" ]; then
    "$BUSYBOX" awk -v secfile="$SECRET_FILE" -f "$MODDIR/redact.awk"
    return $?
  fi
  # Fail closed: the previous sed fallback could not guarantee literal
  # redaction of a bare 32-hex Secret or every URI/vendor field. Never emit
  # potentially unredacted logs when the real awk redactor is unavailable.
  echo "log redactor unavailable (busybox/redact.awk); refusing output" >&2
  return 1
}

redact_text() {
  printf '%s\n' "$1" | redact_stream
}

set_last_error() {
  redact_text "$1" > "$LAST_ERRFILE"
  chmod 600 "$LAST_ERRFILE" 2>/dev/null || true
}

sanitize_log_file() {
  lf="$1"
  [ -s "$lf" ] || return 0
  ltmp="${lf}.redact.$$"
  if redact_stream < "$lf" > "$ltmp" 2>/dev/null; then
    chmod 600 "$ltmp" 2>/dev/null || true
    mv "$ltmp" "$lf"
  else
    rm -f "$ltmp"
  fi
}

log_msg() {
  ts=$(date "+%m-%d %H:%M:%S")
  printf '[%s] %s\n' "$ts" "$1" | redact_stream >> "$LOGFILE"
  lines=$(wc -l < "$LOGFILE" 2>/dev/null || echo 0)
  if [ "$lines" -gt 400 ]; then
    tail -n 200 "$LOGFILE" | redact_stream > "${LOGFILE}.tmp" && mv "${LOGFILE}.tmp" "$LOGFILE"
  fi
}

lock_acquire() {
  [ "$LOCK_HELD" = 1 ] && return 0
  exec 9>>"$LOCKFILE" || return 1
  tries=0
  until "$FLOCK_BIN" -n 0 <&9; do
    tries=$((tries+1))
    if [ "$tries" -ge "${LOCK_TRIES:-120}" ]; then
      echo "Backend busy" >&2
      exec 9>&- 2>/dev/null || true
      return 1
    fi
    sleep 0.1
  done
  LOCK_HELD=1
  return 0
}

lock_release() {
  if [ "$LOCK_HELD" = 1 ]; then
    exec 9>&- 2>/dev/null || true
    LOCK_HELD=0
  fi
}

proc_cmdline_has() {
  _pc_pid="$1"
  _pc_needle="$2"
  case "$_pc_pid" in ''|*[!0-9]*) return 1;; esac
  [ -r "/proc/$_pc_pid/stat" ] || return 1
  # Never read cmdline of a zombie: on some Android kernels that blocks.
  _pc_state=$(awk '{print $3}' "/proc/$_pc_pid/stat" 2>/dev/null)
  case "$_pc_state" in ''|Z|X|x) return 1;; esac
  [ -r "/proc/$_pc_pid/cmdline" ] || return 1
  _pc_cmd=$(tr '\000' ' ' < "/proc/$_pc_pid/cmdline" 2>/dev/null) || return 1
  case " $_pc_cmd " in
    *" $_pc_needle "*) return 0 ;;
  esac
  return 1
}

daemon_pid_valid() {
  _dpid="$1"
  case "$_dpid" in ''|*[!0-9]*) return 1;; esac
  proc_cmdline_has "$_dpid" "$MODDIR/service.sh"
}

daemon_running() {
  dpid=""
  read -r dpid < "$DAEMON_PIDFILE" 2>/dev/null || return 1
  daemon_pid_valid "$dpid"
}

# Ask the verified daemon PID to clean up through its signal trap. Wait for
# graceful exit; escalate to KILL only if the trap is wedged. The caller still
# runs the idempotent cleanup helpers afterwards, so a lost pidfile or a KILL
# cannot leave TPROXY rules or mihomo behind.
stop_daemon() {
  _grace="${1:-10}"
  dpid=""
  if daemon_running; then
    kill -TERM "$dpid" 2>/dev/null || true
    _waited=0
    _max=$((_grace * 5))
    while [ "$_waited" -lt "$_max" ]; do
      daemon_pid_valid "$dpid" || break
      sleep 0.2
      _waited=$((_waited + 1))
    done
    if daemon_pid_valid "$dpid"; then
      log_msg "WARN: daemon pid $dpid ignored TERM; sending KILL"
      kill -KILL "$dpid" 2>/dev/null || true
      sleep 0.2
    fi
  fi
  rm -f "$DAEMON_PIDFILE"
}

# --- Android Private DNS custody -------------------------------------------
# The daemon only changes private_dns_mode (to "off"). Before the first write
# it records the original mode and specifier. On proxy stop, uninstall, or a
# failed start it restores those exact values. "null" means the setting was
# unset and is restored with `settings delete`.
private_dns_snapshot_valid() {
  [ -f "$DNS_BACKUP_MARKER" ] && [ -f "$DNS_BACKUP_MODE" ] && [ -f "$DNS_BACKUP_SPECIFIER" ]
}

restore_private_dns() {
  if ! private_dns_snapshot_valid; then
    # A partial backup is never treated as proof that settings were changed.
    if [ -f "$DNS_BACKUP_MARKER" ]; then
      log_msg "WARN: incomplete Private DNS backup; leaving current settings untouched"
    fi
    return 0
  fi
  [ -x "$SETTINGS_BIN" ] || { log_msg "WARN: settings binary unavailable; Private DNS restore deferred"; return 1; }
  _mode=$(cat "$DNS_BACKUP_MODE" 2>/dev/null)
  _spec=$(cat "$DNS_BACKUP_SPECIFIER" 2>/dev/null)
  _ok=1
  if [ "$_mode" = "null" ] || [ -z "$_mode" ]; then
    "$SETTINGS_BIN" delete global private_dns_mode >/dev/null 2>&1 || _ok=0
  else
    "$SETTINGS_BIN" put global private_dns_mode "$_mode" >/dev/null 2>&1 || _ok=0
  fi
  if [ "$_spec" = "null" ] || [ -z "$_spec" ]; then
    "$SETTINGS_BIN" delete global private_dns_specifier >/dev/null 2>&1 || _ok=0
  else
    "$SETTINGS_BIN" put global private_dns_specifier "$_spec" >/dev/null 2>&1 || _ok=0
  fi
  if [ "$_ok" = 1 ]; then
    rm -f "$DNS_BACKUP_MARKER" "$DNS_BACKUP_MODE" "$DNS_BACKUP_SPECIFIER"
    log_msg "private DNS restored to original value"
    return 0
  fi
  log_msg "WARN: failed to restore Private DNS; backup retained for retry"
  return 1
}

apply_private_dns() {
  [ -x "$SETTINGS_BIN" ] || return 1
  if private_dns_snapshot_valid; then
    _cur=$("$SETTINGS_BIN" get global private_dns_mode 2>/dev/null) || return 1
    if [ "$_cur" != "off" ]; then
      "$SETTINGS_BIN" put global private_dns_mode off >/dev/null 2>&1 || return 1
    fi
    return 0
  fi
  _mode=$("$SETTINGS_BIN" get global private_dns_mode 2>/dev/null) || {
    log_msg "WARN: unable to read Private DNS mode; refusing to modify it"
    return 1
  }
  _spec=$("$SETTINGS_BIN" get global private_dns_specifier 2>/dev/null) || {
    log_msg "WARN: unable to read Private DNS specifier; refusing to modify it"
    return 1
  }
  _tmp_mode="${DNS_BACKUP_MODE}.tmp.$$"
  _tmp_spec="${DNS_BACKUP_SPECIFIER}.tmp.$$"
  printf '%s\n' "$_mode" > "$_tmp_mode" || return 1
  printf '%s\n' "$_spec" > "$_tmp_spec" || { rm -f "$_tmp_mode"; return 1; }
  chmod 600 "$_tmp_mode" "$_tmp_spec" 2>/dev/null || true
  mv "$_tmp_mode" "$DNS_BACKUP_MODE" || return 1
  mv "$_tmp_spec" "$DNS_BACKUP_SPECIFIER" || return 1
  : > "$DNS_BACKUP_MARKER"
  chmod 600 "$DNS_BACKUP_MARKER" 2>/dev/null || true
  if [ "$_mode" != "off" ]; then
    if ! "$SETTINGS_BIN" put global private_dns_mode off >/dev/null 2>&1; then
      log_msg "WARN: failed to disable Private DNS; restoring original value"
      restore_private_dns || true
      return 1
    fi
  fi
  return 0
}

api_secret_valid() {
  _secret_value="$1"
  [ "${#_secret_value}" -eq 32 ] || return 1
  case "$_secret_value" in
    *[!0-9a-fA-F]*) return 1 ;;
  esac
  return 0
}

valid_id() {
  case "$1" in ''|*[!a-zA-Z0-9_-]*) return 1;; esac
}

ensure_defaults() {
  if [ ! -s "$SECRET_FILE" ]; then
    _secret_tmp="${SECRET_FILE}.tmp.$$"
    if [ -r /proc/sys/kernel/random/uuid ]; then
      tr -d '-' < /proc/sys/kernel/random/uuid > "$_secret_tmp"
    else
      : > "$_secret_tmp"
    fi
    if ! api_secret_valid "$(cat "$_secret_tmp" 2>/dev/null)"; then
      # Fallback for environments without the kernel UUID helper: derive the
      # same fixed 32-hex format from available entropy through SHA-256.
      if [ -n "$BUSYBOX" ] && [ -x "$BUSYBOX" ]; then
        { date +%s-$$; cat /proc/sys/kernel/random/uuid /proc/loadavg 2>/dev/null || true; } | "$BUSYBOX" sha256sum | cut -c1-32 > "$_secret_tmp"
      fi
    fi
    if api_secret_valid "$(cat "$_secret_tmp" 2>/dev/null)"; then
      chmod 600 "$_secret_tmp" 2>/dev/null || true
      mv "$_secret_tmp" "$SECRET_FILE"
    else
      rm -f "$_secret_tmp"
    fi
  fi
  if [ ! -f "$STATE_CONF" ]; then
    cat > "$STATE_CONF" <<'EOF'
ENABLED=0
ACTIVE_PROFILE=
PROXY_MODE=rule
APP_MODE=all
WIFI_AUTO_SLEEP=0
RESTORE_ON_BOOT=1
BYPASS_VPN_APPS=1
EOF
    chmod 644 "$STATE_CONF"
  fi
  if [ ! -f "$WHITELIST_CONF" ]; then
    touch "$WHITELIST_CONF"
  fi
  if [ ! -f "$BLACKLIST_CONF" ]; then
    touch "$BLACKLIST_CONF"
  fi
  if [ ! -f "$WIFI_BYPASS_CONF" ]; then
    touch "$WIFI_BYPASS_CONF"
  fi
}

load_state() {
  ensure_defaults
  ENABLED=0
  ACTIVE_PROFILE=""
  PROXY_MODE="rule"
  APP_MODE="all"
  WIFI_AUTO_SLEEP=0
  RESTORE_ON_BOOT=1
  BYPASS_VPN_APPS=1
  while IFS='=' read -r k v; do
    case "$k" in
      ''|'#'*) continue ;;
      ENABLED) ENABLED="$v" ;;
      ACTIVE_PROFILE) ACTIVE_PROFILE="$v" ;;
      PROXY_MODE) PROXY_MODE="$v" ;;
      APP_MODE) APP_MODE="$v" ;;
      WIFI_AUTO_SLEEP) WIFI_AUTO_SLEEP="$v" ;;
      RESTORE_ON_BOOT) RESTORE_ON_BOOT="$v" ;;
      BYPASS_VPN_APPS) BYPASS_VPN_APPS="$v" ;;
    esac
  done < "$STATE_CONF"
}

save_state() {
  tmp="${STATE_CONF}.tmp.$$"
  cat > "$tmp" <<EOF
ENABLED=$ENABLED
ACTIVE_PROFILE=$ACTIVE_PROFILE
PROXY_MODE=$PROXY_MODE
APP_MODE=$APP_MODE
WIFI_AUTO_SLEEP=$WIFI_AUTO_SLEEP
RESTORE_ON_BOOT=$RESTORE_ON_BOOT
BYPASS_VPN_APPS=$BYPASS_VPN_APPS
EOF
  chmod 644 "$tmp"
  mv "$tmp" "$STATE_CONF"
}

# Package -> UID map. Android's `cmd package list packages -U` is preferred
# (it reflects the live PackageManager state); /data/system/packages.list is a
# fallback for older or stripped environments. Results are cached briefly so
# the 6-second watchdog loop does not shell out to PackageManager every tick.
build_uid_map() {
  _tmp="${UID_MAP_CACHE}.tmp.$$"
  _ok=0
  if command -v cmd >/dev/null 2>&1; then
    cmd package list packages -U 2>/dev/null | awk '
      /^package:/ {
        sub(/\r$/, "")
        pkg = $1
        sub(/^package:/, "", pkg)
        if (pkg == "") next
        for (i = 2; i <= NF; i++) {
          if ($i ~ /^uid:/) {
            u = $i
            sub(/^uid:/, "", u)
            sub(/,.*/, "", u)
            if (u ~ /^[0-9]+$/) { print pkg, u; break }
          }
        }
      }' > "$_tmp" 2>/dev/null
    [ -s "$_tmp" ] && _ok=1
  fi
  if [ "$_ok" != 1 ] && [ -r "$PACKAGES_LIST" ]; then
    awk 'NF >= 2 && $2 ~ /^[0-9]+$/ {print $1, $2}' "$PACKAGES_LIST" > "$_tmp" 2>/dev/null
    [ -s "$_tmp" ] && _ok=1
  fi
  if [ "$_ok" = 1 ]; then
    chmod 600 "$_tmp" 2>/dev/null || true
    mv "$_tmp" "$UID_MAP_CACHE" || { rm -f "$_tmp"; return 1; }
    return 0
  fi
  rm -f "$_tmp"
  return 1
}

ensure_uid_map() {
  _now=$(date +%s 2>/dev/null || echo 0)
  if [ "$UID_MAP_READY" = 1 ] && [ -s "$UID_MAP_CACHE" ]; then
    case "$UID_MAP_BUILT_AT" in ''|*[!0-9]*) UID_MAP_BUILT_AT=0;; esac
    if [ "$_now" -ge "$UID_MAP_BUILT_AT" ] && [ $((_now - UID_MAP_BUILT_AT)) -lt "${UID_CACHE_TTL:-60}" ]; then
      return 0
    fi
  fi
  build_uid_map || return 1
  UID_MAP_READY=1
  UID_MAP_BUILT_AT="$_now"
  return 0
}

resolve_uid() {
  pkg="$1"
  ensure_uid_map || return 0
  awk -v p="$pkg" '$1 == p {print $2; exit}' "$UID_MAP_CACHE" 2>/dev/null
}

read_pkg_uids() {
  conf="$1"
  uids=""
  [ -r "$conf" ] || { printf ''; return 0; }
  ensure_uid_map || true
  while IFS= read -r line; do
    pkg=$(printf '%s' "$line" | sed 's/#.*//; s/[[:space:]]//g')
    [ -n "$pkg" ] || continue
    u=$(resolve_uid "$pkg")
    if [ -n "$u" ]; then
      case " $uids " in
        *" $u "*) ;;
        *) uids="$uids $u" ;;
      esac
    fi
  done < "$conf"
  printf '%s' "${uids# }"
}

resolve_app_uids() {
  uids=""
  for pkg in $APP_PKGS; do
    u=$(resolve_uid "$pkg")
    [ -n "$u" ] || continue
    case " $uids " in
      *" $u "*) ;;
      *) uids="$uids $u" ;;
    esac
  done
  printf '%s' "${uids# }"
}

get_vpn_uids() {
  force_scan="${1:-0}"
  if [ "$force_scan" = "1" ]; then
    UID_MAP_READY=0
  fi
  ensure_uid_map || true
  if [ "$force_scan" != "1" ] && [ -f "$VPN_CACHE_FILE" ] && [ "$(cat "$VPN_CACHE_MTIME" 2>/dev/null)" = "$UID_MAP_BUILT_AT" ]; then
    cat "$VPN_CACHE_FILE"
    return 0
  fi

  uids=""
  known_pkgs="com.tailscale.ipn com.wireguard.android net.openvpn.openvpn de.blinkt.openvpn com.github.metacubex.clash.meta com.follow.clash io.nekohasekai.sfa com.v2ray.ang com.v2ray.v2rayng com.surfboard.android"
  detected=""
  if command -v cmd >/dev/null 2>&1; then
    detected=$(cmd package query-services --brief --components -a android.net.VpnService 2>/dev/null |
      awk -F/ 'NF==2 && $1 ~ /^[a-zA-Z0-9_.]+$/ {print $1}' | sort -u)
  fi
  for pkg in $known_pkgs $detected; do
    u=$(resolve_uid "$pkg")
    if [ -n "$u" ]; then
      case " $uids " in
        *" $u "*) ;;
        *) uids="$uids $u" ;;
      esac
    fi
  done
  res="${uids# }"
  printf '%s' "$res" > "$VPN_CACHE_FILE"
  printf '%s' "$UID_MAP_BUILT_AT" > "$VPN_CACHE_MTIME"
  printf '%s' "$res"
}

get_current_wifi_ssid() {
  ssid=""
  # 1. Android 11+ cmd wifi status (returns raw UTF-8 SSID without location permission)
  if command -v cmd >/dev/null 2>&1; then
    ssid=$(cmd wifi status 2>/dev/null | sed -n 's/^Wifi is connected to "\(.*\)"$/\1/p' | head -n 1)
  fi
  # 2. Fallback: dumpsys wifi
  if [ -z "$ssid" ] || [ "$ssid" = "<unknown ssid>" ]; then
    ssid=$(dumpsys wifi 2>/dev/null | sed -n 's/.*mWifiInfo SSID: "\([^"]*\)".*Supplicant state: COMPLETED.*/\1/p' | head -n 1)
  fi
  # 3. Fallback: ask iw about every wireless interface it knows, then sysfs.
  # No interface name is hardcoded: Wi-Fi may be wlan0, wlan1, wifi0, etc.
  if [ -z "$ssid" ] || [ "$ssid" = "<unknown ssid>" ]; then
    if command -v iw >/dev/null 2>&1; then
      _iw_ifaces=$(iw dev 2>/dev/null | awk '$1 == "Interface" {print $2}')
      for _iwdev in $_iw_ifaces; do
        ssid=$(iw dev "$_iwdev" link 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | head -n 1)
        [ -n "$ssid" ] && [ "$ssid" != "<unknown ssid>" ] && break
        ssid=""
      done
    fi
    if { [ -z "$ssid" ] || [ "$ssid" = "<unknown ssid>" ]; } && [ -d /sys/class/ieee80211 ]; then
      for _sysdev in /sys/class/ieee80211/phy*/device/net/*; do
        [ -d "$_sysdev" ] || continue
        _iwdev=${_sysdev##*/}
        command -v iw >/dev/null 2>&1 || break
        ssid=$(iw dev "$_iwdev" link 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | head -n 1)
        [ -n "$ssid" ] && [ "$ssid" != "<unknown ssid>" ] && break
        ssid=""
      done
    fi
  fi
  case "$ssid" in
    ""|"<unknown ssid>"|"<none>") printf '' ;;
    *) printf '%s' "$ssid" ;;
  esac
}

get_active_interface() {
  _iface=$("$IP" -4 route get 223.5.5.5 2>/dev/null | awk '{for (i=1; i<NF; i++) if ($i == "dev") {print $(i+1); exit}}')
  if [ -z "$_iface" ]; then
    _iface=$("$IP" -6 route get 2400:3200::1 2>/dev/null | awk '{for (i=1; i<NF; i++) if ($i == "dev") {print $(i+1); exit}}')
  fi
  if [ -z "$_iface" ] && [ -r /proc/net/route ]; then
    _iface=$(awk 'NR > 1 && $2 == "00000000" && $8 == "00000000" {print $1; exit}' /proc/net/route 2>/dev/null)
  fi
  printf '%s' "$_iface"
}

get_interface_ipv4() {
  _iface="$1"
  [ -n "$_iface" ] || { printf ''; return 0; }
  "$IP" -4 -o addr show dev "$_iface" scope global 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i == "inet") {split($(i+1), a, "/"); print a[1]; exit}}'
}

get_interface_ipv6() {
  _iface="$1"
  [ -n "$_iface" ] || { printf ''; return 0; }
  "$IP" -6 -o addr show dev "$_iface" scope global 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i == "inet6") {split($(i+1), a, "/"); print a[1]; exit}}'
}

is_ssid_in_bypass_list() {
  target="$1"
  [ -n "$target" ] || return 1
  [ -r "$WIFI_BYPASS_CONF" ] || return 1
  awk -v target="$target" '
    /^[[:space:]]*#/ { next }
    {
      sub(/\r$/, "")
      if ($0 != "" && $0 == target) { found=1; exit 0 }
    }
    END { exit !found }
  ' "$WIFI_BYPASS_CONF"
}

is_on_bypass_wifi() {
  cur_ssid=$(get_current_wifi_ssid)
  [ -n "$cur_ssid" ] && is_ssid_in_bypass_list "$cur_ssid"
}

list_saved_wifi() {
  cmd wifi list-networks 2>/dev/null | awk '
    NR == 1 { next }
    {
      sub(/\r$/, "")
      sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
      sub(/[[:space:]]+[^[:space:]]+[[:space:]]*$/, "")
      if ($0 != "" && !seen[$0]++) print $0
    }
  '
}

ensure_profile_workdir() {
  pid="$1"
  pdir="$PROFILES_DIR/$pid"
  wdir="$pdir/workdir"
  mkdir -p "$wdir"
  for gf in geoip.metadb geosite.dat ASN.mmdb Country.mmdb; do
    if [ -f "$GEO_DIR/$gf" ] && [ ! -e "$wdir/$gf" ]; then
      ln -sf "$GEO_DIR/$gf" "$wdir/$gf"
    fi
  done
}

is_mihomo_running() {
  read -r mpid < "$MIHOMO_PIDFILE" 2>/dev/null || return 1
  case "$mpid" in ''|*[!0-9]*) return 1;; esac
  [ "$(readlink "/proc/$mpid/exe" 2>/dev/null)" = "$BIN" ]
} 2>/dev/null

# The redactor PID comes from a file on disk and must never be signalled on a
# numeric match alone. Verify that the process command line contains this
# module's redact.awk path before treating it as our logger.
redactor_pid_valid() {
  _rpid_check="$1"
  case "$_rpid_check" in ''|*[!0-9]*) return 1;; esac
  proc_cmdline_has "$_rpid_check" "$MODDIR/redact.awk"
}

redactor_running() {
  _rr=""
  read -r _rr < "$REDACTOR_PIDFILE" 2>/dev/null || return 1
  redactor_pid_valid "$_rr" && kill -0 "$_rr" 2>/dev/null
}

# Wait until the freshly spawned awk/sed redactor has exec'd into the expected
# command line and survives a short settle interval. This prevents mihomo from
# blocking forever opening a FIFO whose reader failed immediately.
wait_redactor_ready() {
  _wr_pid="$1"
  _wr_tries="${2:-30}"
  _wr=0
  while [ "$_wr" -lt "$_wr_tries" ]; do
    if redactor_pid_valid "$_wr_pid" && kill -0 "$_wr_pid" 2>/dev/null; then
      sleep 0.2
      redactor_pid_valid "$_wr_pid" && kill -0 "$_wr_pid" 2>/dev/null && return 0
      return 1
    fi
    kill -0 "$_wr_pid" 2>/dev/null || return 1
    sleep 0.1
    _wr=$((_wr + 1))
  done
  return 1
}

stop_mihomo() {
  if is_mihomo_running; then
    kill "$mpid" 2>/dev/null || true
    i=0
    while [ "$i" -lt 20 ] && is_mihomo_running; do
      sleep 0.1
      i=$((i + 1))
    done
    if is_mihomo_running; then kill -KILL "$mpid" 2>/dev/null || true; fi
  fi
  # Closing the FIFO writer makes the redactor exit at EOF. Reap it explicitly
  # as well so a wedged logger cannot survive a daemon restart.
  if [ -f "$REDACTOR_PIDFILE" ]; then
    _rpid=$(cat "$REDACTOR_PIDFILE" 2>/dev/null)
    if redactor_pid_valid "$_rpid"; then
      i=0
      while [ "$i" -lt 10 ] && redactor_pid_valid "$_rpid"; do sleep 0.1; i=$((i + 1)); done
      if redactor_pid_valid "$_rpid"; then kill -TERM "$_rpid" 2>/dev/null || true; fi
      i=0
      while [ "$i" -lt 5 ] && redactor_pid_valid "$_rpid"; do sleep 0.1; i=$((i + 1)); done
      if redactor_pid_valid "$_rpid"; then kill -KILL "$_rpid" 2>/dev/null || true; fi
    fi
  fi
  rm -f "$MIHOMO_PIDFILE" "$REDACTOR_PIDFILE" "$MIHOMO_FIFO"
}

# Minimal, semantic validation for the generated runtime YAML. The runtime is
# produced by render-config.py at profile commit time and is never edited by
# sed at startup. Rejecting fixed ports/interfaces here protects the module's
# iptables assumptions and prevents a bad profile from exposing an open proxy.
yaml_top_scalar() {
  awk -v key="$2" '
    BEGIN { sq = sprintf("%c", 39) }
    index($0, key ":") == 1 {
      line = $0
      sub("^" key ":[[:space:]]*", "", line)
      sub(/[[:space:]]+$/, "", line)
      if (length(line) >= 2) {
        a = substr(line, 1, 1); b = substr(line, length(line), 1)
        if ((a == "\"" && b == "\"") || (a == sq && b == sq)) line = substr(line, 2, length(line) - 2)
      }
      print line
      exit
    }' "$1" 2>/dev/null
}

yaml_nested_scalar() {
  awk -v parent="$1" -v child="$2" -v file="$3" '
    BEGIN { sq = sprintf("%c", 39); inside = 0 }
    $0 ~ "^" parent ":[[:space:]]*$" { inside = 1; next }
    inside && /^[^[:space:]#]/ { exit }
    inside && $0 ~ "^[[:space:]]+" child ":[[:space:]]*" {
      line = $0
      sub("^[[:space:]]+" child ":[[:space:]]*", "", line)
      sub(/[[:space:]]+$/, "", line)
      if (length(line) >= 2) {
        a = substr(line, 1, 1); b = substr(line, length(line), 1)
        if ((a == "\"" && b == "\"") || (a == sq && b == sq)) line = substr(line, 2, length(line) - 2)
      }
      print line
      exit
    }' "$3" 2>/dev/null
}

validate_runtime_semantics() {
  _cfg="$1"
  runtime_semantic_error=""
  [ -r "$_cfg" ] || { runtime_semantic_error="runtime config is missing"; return 1; }
  [ "$(head -n 1 "$_cfg" 2>/dev/null)" = "$RUNTIME_MARKER" ] || {
    runtime_semantic_error="runtime config was not generated by render-config.py (missing provenance marker)"
    return 1
  }
  _check_top() {
    _actual=$(yaml_top_scalar "$_cfg" "$1")
    [ "$_actual" = "$2" ] || { runtime_semantic_error="runtime config: $1 must be $2 (got '$_actual')"; return 1; }
  }
  _check_nested() {
    _actual=$(yaml_nested_scalar "$1" "$2" "$_cfg")
    [ "$_actual" = "$3" ] || { runtime_semantic_error="runtime config: $1.$2 must be $3 (got '$_actual')"; return 1; }
  }
  _check_top mode rule || return 1
  _check_top tproxy-port "$TPROXY_PORT" || return 1
  _check_top mixed-port "$MIXED_PORT" || return 1
  _check_top port 0 || return 1
  _check_top socks-port 0 || return 1
  _check_top redir-port 0 || return 1
  _check_top allow-lan false || return 1
  _check_top bind-address 127.0.0.1 || return 1
  _check_top ipv6 false || return 1
  _check_top external-controller "127.0.0.1:${API_PORT}" || return 1
  _check_nested tun enable false || return 1
  _check_nested dns enable true || return 1
  _check_nested dns ipv6 false || return 1
  _check_nested dns listen "127.0.0.1:${DNS_PORT}" || return 1
  _sec_actual=$(yaml_top_scalar "$_cfg" secret)
  [ -n "$_sec_actual" ] || { runtime_semantic_error="runtime config: API secret is empty"; return 1; }
  api_secret_valid "$_sec_actual" || { runtime_semantic_error="runtime config: API secret must be exactly 32 hexadecimal characters"; return 1; }
  [ -s "$SECRET_FILE" ] || { runtime_semantic_error="device API secret file is missing"; return 1; }
  _sec_device=$(cat "$SECRET_FILE" 2>/dev/null)
  api_secret_valid "$_sec_device" || { runtime_semantic_error="device API secret file is not 32 hexadecimal characters"; return 1; }
  [ "$_sec_actual" = "$_sec_device" ] || { runtime_semantic_error="runtime config: API secret does not match device secret"; return 1; }
  return 0
}

# Write curl --config to a private file so the API secret never appears in
# curl argv (/proc/PID/cmdline) and is not visible via process listings.
mihomo_curl_auth_config() {
  _auth_path="$1"
  tproxy_temp_register "$_auth_path"
  [ -s "$SECRET_FILE" ] || { tproxy_temp_cleanup "$_auth_path" || true; return 1; }
  _sec=$(cat "$SECRET_FILE" 2>/dev/null)
  api_secret_valid "$_sec" || { _sec=""; tproxy_temp_cleanup "$_auth_path" || true; return 1; }
  if ! (umask 077; printf 'header = "Authorization: Bearer %s"\n' "$_sec" > "$_auth_path"); then
    _sec=""
    tproxy_temp_cleanup "$_auth_path" || true
    return 1
  fi
  _sec=""
  if ! chmod 600 "$_auth_path" 2>/dev/null; then
    tproxy_temp_cleanup "$_auth_path" || true
    return 1
  fi
  return 0
}

# Read-only node snapshot for the controller UI. The raw /proxies response is
# written to a private temporary file and consumed by nodes.awk, which emits a
# fresh allowlisted JSON object (names/routes/type/region/delay/alive only).
# No raw API bytes ever reach stdout.
mihomo_nodes_snapshot() {
  [ -s "$SECRET_FILE" ] && [ -x "$CURL_BIN" ] || return 1
  [ -n "$BUSYBOX" ] && [ -x "$BUSYBOX" ] && [ -r "$MODDIR/nodes.awk" ] || return 1
  _nodes_groups="$RUNDIR/nodes-groups.$$.json"
  _nodes_providers="$RUNDIR/nodes-providers.$$.json"
  _auth_cfg="$RUNDIR/nodes-auth.$$.cfg"
  tproxy_temp_register "$_auth_cfg" "$_nodes_groups" "$_nodes_providers"
  if ! mihomo_curl_auth_config "$_auth_cfg"; then
    tproxy_temp_cleanup "$_auth_cfg" "$_nodes_groups" "$_nodes_providers" || true
    return 1
  fi
  _code_groups=$("$CURL_BIN" -sS --connect-timeout 2 --max-time "${API_TIMEOUT:-10}" \
    --config "$_auth_cfg" -o "$_nodes_groups" -w '%{http_code}' \
    "http://127.0.0.1:${API_PORT}/proxies" 2>/dev/null)
  _rc_groups=$?
  _code_providers=$("$CURL_BIN" -sS --connect-timeout 2 --max-time "${API_TIMEOUT:-10}" \
    --config "$_auth_cfg" -o "$_nodes_providers" -w '%{http_code}' \
    "http://127.0.0.1:${API_PORT}/providers/proxies" 2>/dev/null)
  _rc_providers=$?
  rc=1
  if [ "$_rc_groups" = 0 ] && [ "$_code_groups" = "200" ] && [ -s "$_nodes_groups" ] \
     && [ "$_rc_providers" = 0 ] && [ "$_code_providers" = "200" ] && [ -s "$_nodes_providers" ]; then
    if "$BUSYBOX" awk -f "$MODDIR/nodes.awk" "$_nodes_groups" "$_nodes_providers"; then rc=0; fi
  fi
  tproxy_temp_cleanup "$_auth_cfg" "$_nodes_groups" "$_nodes_providers" || true
  return "$rc"
}

mihomo_api_request() {
  _method="$1"
  _path="$2"
  _body="${3:-}"
  [ -s "$SECRET_FILE" ] || return 1
  [ -x "$CURL_BIN" ] || return 1
  _out="$RUNDIR/api.out"
  _auth_cfg="$RUNDIR/api-auth.$$.cfg"
  tproxy_temp_register "$_auth_cfg" "$_out"
  if ! mihomo_curl_auth_config "$_auth_cfg"; then
    tproxy_temp_cleanup "$_auth_cfg" "$_out" || true
    return 1
  fi
  if [ -n "$_body" ]; then
    _code=$("$CURL_BIN" -sS --connect-timeout 2 --max-time "${API_TIMEOUT:-5}" --config "$_auth_cfg" -o "$_out" -w '%{http_code}' \
      -X "$_method" -H 'Content-Type: application/json' \
      --data "$_body" "http://127.0.0.1:${API_PORT}${_path}" 2>/dev/null)
    _rc=$?
  else
    _code=$("$CURL_BIN" -sS --connect-timeout 2 --max-time "${API_TIMEOUT:-5}" --config "$_auth_cfg" -o "$_out" -w '%{http_code}' \
      -X "$_method" \
      "http://127.0.0.1:${API_PORT}${_path}" 2>/dev/null)
    _rc=$?
  fi
  tproxy_temp_cleanup "$_auth_cfg" "$_out" || true
  [ "$_rc" = 0 ] || return 1
  case "$_code" in 200|204) return 0;; *) return 1;; esac
}

mihomo_set_mode() {
  case "$1" in rule|global|direct) ;; *) return 1;; esac
  if [ "$1" = "global" ]; then
    # mihomo global mode routes through its built-in GLOBAL selector. Point
    # that selector at our stable auto group so "全局代理" still uses the
    # dual-provider URLTest/failover choice instead of an arbitrary first node.
    mihomo_api_request PUT /proxies/GLOBAL "{\"name\":\"🔰 节点选择\"}" || return 1
  fi
  mihomo_api_request PATCH /configs "{\"mode\":\"$1\"}"
}

# Convert mihomo /version JSON into a new two-field object. No raw response
# bytes are returned: only a character-validated version string and a boolean.
emit_version_allowlist() {
  _parsed=$(awk '
    {
      if (match($0, /"version"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
        t = substr($0, RSTART, RLENGTH)
        sub(/^"version"[[:space:]]*:[[:space:]]*"/, "", t)
        sub(/"$/, "", t)
        ver = t
      }
      if (match($0, /"meta"[[:space:]]*:[[:space:]]*true/)) meta = "true"
      else if (match($0, /"meta"[[:space:]]*:[[:space:]]*false/)) meta = "false"
    }
    END {
      if (ver == "") exit 1
      if (meta == "") meta = "false"
      print ver ":" meta
    }
  ' 2>/dev/null) || return 1
  # Use ':' (not '|') as separator: Android mksh treats unescaped | in a
  # parameter-expansion pattern specially.
  _ver=${_parsed%%:*}
  _meta=${_parsed#*:}
  [ -n "$_ver" ] || return 1
  [ "${#_ver}" -le 64 ] || return 1
  case "$_ver" in *[!A-Za-z0-9._+-]*) return 1 ;; esac
  case "$_meta" in true|false) ;; *) return 1 ;; esac
  printf '{"version":"%s","meta":%s}\n' "$_ver" "$_meta"
}

# Restricted API gateway. Only version (strict projected fields) plus two
# body-less control operations are exposed. Rules/connections/configs/proxies/
# providers raw JSON is never returned; arbitrary custom auth fields therefore
# cannot leak through an API allowlist bypass.
mihomo_api_proxy() {
  _op="${1:-}"
  shift 2>/dev/null || true
  _method=GET
  case "$_op" in
    version) _path=/version ;;
    close-connections) _method=DELETE; _path=/connections ;;
    refresh)
      _provider="${1:-}"
      valid_id "$_provider" || return 2
      [ "${#_provider}" -le 32 ] || return 2
      _method=PUT
      _path="/providers/proxies/$_provider"
      ;;
    *) return 2 ;;
  esac
  [ -s "$SECRET_FILE" ] && [ -x "$CURL_BIN" ] || return 1
  _resp="$RUNDIR/api-response.$$.out"
  _auth_cfg="$RUNDIR/api-auth.$$.cfg"
  tproxy_temp_register "$_auth_cfg" "$_resp"
  if ! mihomo_curl_auth_config "$_auth_cfg"; then
    tproxy_temp_cleanup "$_auth_cfg" "$_resp" || true
    return 1
  fi
  _code=$("$CURL_BIN" -sS --connect-timeout 2 --max-time "${API_TIMEOUT:-15}" \
    --config "$_auth_cfg" -o "$_resp" -w '%{http_code}' \
    -X "$_method" \
    "http://127.0.0.1:${API_PORT}${_path}" 2>/dev/null)
  _rc=$?
  rc=1
  if [ "$_rc" = 0 ]; then
    case "$_code" in
      200|204)
        if [ "$_op" = "version" ]; then
          if emit_version_allowlist < "$_resp"; then rc=0; fi
        else
          # DELETE/PUT refresh responses are intentionally body-less.
          rc=0
        fi
        ;;
      *) rc=1 ;;
    esac
  fi
  tproxy_temp_cleanup "$_auth_cfg" "$_resp" || true
  return "$rc"
}

preflight_runtime() {
  pid="$ACTIVE_PROFILE"
  valid_id "$pid" || { set_last_error "启动前检查失败：未选择有效配置文件"; return 1; }
  cfg="$PROFILES_DIR/$pid/runtime.yaml"
  [ -r "$cfg" ] || { set_last_error "启动前检查失败：缺少运行配置 $pid"; return 1; }
  for _exe in "$BIN" "$BUSYBOX" "$IPT" "$IP6T" "$IP" "$SS" "$CURL_BIN" "$SETTINGS_BIN" "$FLOCK_BIN"; do
    [ -n "$_exe" ] && [ -x "$_exe" ] || { set_last_error "启动前检查失败：缺少可执行文件 ${_exe:-busybox}"; return 1; }
  done
  [ -r "$MODDIR/redact.awk" ] || { set_last_error "启动前检查失败：缺少日志脱敏程序 redact.awk"; return 1; }
  case "$PROXY_MODE" in rule|global|direct) ;; *) set_last_error "启动前检查失败：非法代理模式"; return 1;; esac
  case "$APP_MODE" in all|whitelist|blacklist) ;; *) set_last_error "启动前检查失败：非法应用模式"; return 1;; esac
  validate_runtime_semantics "$cfg" || { set_last_error "启动前检查失败：$runtime_semantic_error"; return 1; }
  if [ -r /proc/net/ip_tables_targets ] && ! grep -qw TPROXY /proc/net/ip_tables_targets; then
    set_last_error "启动前检查失败：内核 iptables 缺少 TPROXY target"
    return 1
  fi
  if ! "$IPT" -w -t mangle -L >/dev/null 2>&1; then
    set_last_error "启动前检查失败：iptables mangle 表不可用"
    return 1
  fi
  return 0
}

ports_ready() {
  "$SS" -H -ltnup 2>/dev/null | awk -v owner="pid=$mpid," -v t="$TPROXY_PORT" -v d="$DNS_PORT" -v a="$API_PORT" -v m="$MIXED_PORT" '
    index($0,owner) { n=split($5,p,":"); seen[$1,p[n]]=1 }
    END { exit !(seen["tcp",t] && seen["udp",t] && seen["tcp",d] && seen["udp",d] && seen["tcp",a] && seen["tcp",m]) }'
}

start_mihomo() {
  pid="$ACTIVE_PROFILE"
  if [ -z "$pid" ]; then
    set_last_error "尚未选择配置文件，请先导入并选中一份配置"
    log_msg "ERROR: no active profile configured"
    return 1
  fi
  pdir="$PROFILES_DIR/$pid"
  cfg="$pdir/runtime.yaml"
  wdir="$pdir/workdir"
  [ -r "$cfg" ] || { set_last_error "配置文件缺失: $pid"; log_msg "ERROR: missing runtime config"; return 1; }
  [ -x "$BIN" ] && [ -n "$BUSYBOX" ] && [ -x "$BUSYBOX" ] || { set_last_error "mihomo 或 BusyBox 不可执行，请检查模块安装"; log_msg "ERROR: executable missing"; return 1; }
  ensure_profile_workdir "$pid"

  # Runtime config is generated/validated at commit time. Never sed it here.
  validate_runtime_semantics "$cfg" || { set_last_error "$runtime_semantic_error"; log_msg "ERROR: runtime semantic validation failed"; return 1; }

  if ! "$BIN" -t -d "$wdir" -f "$cfg" > "$RUNDIR/test.out" 2>&1; then
    _err=$(tail -n 5 "$RUNDIR/test.out" | tr '\n' ' ')
    set_last_error "$_err"
    log_msg "ERROR: mihomo config test failed for $pid: $(tail -n 2 "$RUNDIR/test.out" | tr '\n' ' ')"
    rm -f "$RUNDIR/test.out"
    return 1
  fi
  rm -f "$RUNDIR/test.out"
  : > "$LAST_ERRFILE"

  # Legacy logs may predate redaction; clean and rotate before launching.
  sanitize_log_file "$MIHOMO_LOG"
  sanitize_log_file "$LOGFILE"
  if [ -f "$MIHOMO_LOG" ]; then
    mlines=$(wc -l < "$MIHOMO_LOG" 2>/dev/null || echo 0)
    [ "$mlines" -gt 500 ] && tail -n 200 "$MIHOMO_LOG" > "${MIHOMO_LOG}.tmp" && mv "${MIHOMO_LOG}.tmp" "$MIHOMO_LOG"
  fi

  # Route mihomo stdout/stderr through a redacting FIFO. The PID captured by
  # $! is still mihomo itself because its stdout is a FIFO, not a pipeline.
  rm -f "$MIHOMO_FIFO" "$REDACTOR_PIDFILE"
  "$BUSYBOX" mkfifo -m 600 "$MIHOMO_FIFO" || { set_last_error "无法创建日志 FIFO"; return 1; }
  # Launch an external process rather than a background shell function.
  # Some POSIX shells keep extra descriptors in a background function until it
  # exits; a dedicated awk process closes them on exec and cannot keep a
  # command-substitution pipe or operation lock alive after ctl.sh returns.
  # Pass the FIFO as awk's input file instead of using `< fifo` in the shell:
  # a read-only shell redirection blocks in open() before exec, which would
  # hide the expected awk cmdline from the PID ownership/health check. awk
  # execs first (cmdline visible), then blocks opening the FIFO until mihomo
  # connects as writer.
  "$BUSYBOX" awk -v secfile="$SECRET_FILE" -f "$MODDIR/redact.awk" "$MIHOMO_FIFO" >> "$MIHOMO_LOG" 2>/dev/null 8>&- 9>&- &
  _rpid=$!
  printf '%s\n' "$_rpid" > "$REDACTOR_PIDFILE"
  chmod 600 "$REDACTOR_PIDFILE" 2>/dev/null || true
  if ! wait_redactor_ready "$_rpid" "${REDACTOR_START_TRIES:-30}"; then
    set_last_error "日志脱敏进程启动失败；已取消启动 mihomo，避免阻塞在 FIFO"
    log_msg "ERROR: log redactor failed health check; aborting before mihomo launch"
    kill -TERM "$_rpid" 2>/dev/null || true
    stop_mihomo
    return 1
  fi

  # uid=0 + gid=$MIHOMO_GID keeps CAP_NET_ADMIN for TPROXY while iptables
  # --gid-owner exempts every mihomo socket from the proxy path.
  "$BUSYBOX" setuidgid 0:"$MIHOMO_GID" "$BIN" -d "$wdir" -f "$cfg" 8>&- 9>&- </dev/null > "$MIHOMO_FIFO" 2>&1 &
  mpid=$!
  echo "$mpid" > "$MIHOMO_PIDFILE"
  chmod 600 "$MIHOMO_PIDFILE" 2>/dev/null || true

  i=0
  while [ "$i" -lt 25 ]; do
    if ! kill -0 "$mpid" 2>/dev/null; then
      _err=$(tail -n 5 "$MIHOMO_LOG" 2>/dev/null | tr '\n' ' ')
      set_last_error "$_err"
      log_msg "ERROR: mihomo exited early (profile=$pid)"
      stop_mihomo
      return 1
    fi
    if is_mihomo_running && ports_ready; then
      if ! redactor_running; then
        set_last_error "日志脱敏进程在 mihomo 启动期间退出，已回滚"
        log_msg "ERROR: log redactor died during startup"
        stop_mihomo
        return 1
      fi
      if [ "$PROXY_MODE" != "rule" ]; then
        if ! mihomo_set_mode "$PROXY_MODE"; then
          set_last_error "mihomo 已启动但应用代理模式 $PROXY_MODE 失败"
          log_msg "ERROR: failed to apply proxy mode $PROXY_MODE"
          stop_mihomo
          return 1
        fi
      fi
      log_msg "mihomo started (pid=$mpid, profile=$pid, mode=$PROXY_MODE, tproxy=$TPROXY_PORT, api=$API_PORT)"
      return 0
    fi
    sleep 0.2
    i=$((i + 1))
  done
  set_last_error "mihomo 未能监听全部代理、DNS 和控制端口，请检查端口冲突"
  log_msg "ERROR: required listeners missing for pid=$mpid"
  stop_mihomo
  return 1
}

teardown_rules() {
  while "$IPT" -w -t mangle -D OUTPUT -j TPMETA_OUT 2>/dev/null; do :; done
  while "$IPT" -w -t mangle -D PREROUTING -j TPMETA_PRE 2>/dev/null; do :; done
  while "$IPT" -w -t nat -D OUTPUT -j TPMETA_DNS 2>/dev/null; do :; done
  while "$IP6T" -w -t filter -D OUTPUT -j TPMETA_OUT6 2>/dev/null; do :; done

  "$IPT" -w -t mangle -F TPMETA_OUT 2>/dev/null; "$IPT" -w -t mangle -X TPMETA_OUT 2>/dev/null
  "$IPT" -w -t mangle -F TPMETA_PRE 2>/dev/null; "$IPT" -w -t mangle -X TPMETA_PRE 2>/dev/null
  "$IPT" -w -t nat -F TPMETA_DNS 2>/dev/null; "$IPT" -w -t nat -X TPMETA_DNS 2>/dev/null
  "$IP6T" -w -t filter -F TPMETA_OUT6 2>/dev/null; "$IP6T" -w -t filter -X TPMETA_OUT6 2>/dev/null

  while "$IP" rule del pref "$RULE_PREF" fwmark "$FWMARK"/"$FWMARK" lookup "$TABLE_ID" 2>/dev/null; do :; done
  "$IP" route del local 0.0.0.0/0 dev lo table "$TABLE_ID" 2>/dev/null || true
  rm -f "$ACTIVE_HASHFILE"
}

compute_rules_hash() {
  wl="" bl="" vpn=""
  case "$APP_MODE" in
    whitelist) wl=$(read_pkg_uids "$WHITELIST_CONF");;
    blacklist) bl=$(read_pkg_uids "$BLACKLIST_CONF");;
  esac
  [ "$BYPASS_VPN_APPS" = "1" ] && vpn=$(get_vpn_uids)
  printf '%s|%s|%s|%s|%s' "$APP_MODE" "$wl" "$bl" "$vpn" "$(resolve_app_uids)"
}

_install_rules_body() {
  teardown_rules
  IFS='|' read -r APP_MODE WL_UIDS BL_UIDS VPN_UIDS OWN_UIDS <<EOF
$CUR_HASH
EOF
  # Policy routing: pref 9000 runs before Android netd (10000+) and VPN rules
  "$IP" route replace local 0.0.0.0/0 dev lo table "$TABLE_ID" || return 1
  "$IP" rule add pref "$RULE_PREF" fwmark "$FWMARK"/"$FWMARK" lookup "$TABLE_ID" || return 1

  # 1. mangle OUTPUT: mark target IPv4 traffic
  "$IPT" -w -t mangle -N TPMETA_OUT || return 1
  # CRITICAL on Android (net.ipv4.tcp_fwmark_accept=1):
  # Kernel copies incoming SYN fwmark onto SYN-ACKs from mihomo TPROXY sockets.
  # Strip FWMARK on mihomo GID & root/system so SYN-ACKs NEVER loop back into TPROXY!
  "$IPT" -w -t mangle -A TPMETA_OUT -m owner --gid-owner "$MIHOMO_GID" -j MARK --set-xmark 0x0/"$FWMARK" || return 1
  "$IPT" -w -t mangle -A TPMETA_OUT -m owner --gid-owner "$MIHOMO_GID" -j RETURN || return 1
  # Protect core Android daemons (root/netd=0, system=1000, radio/VoLTE=1001, wifi=1010, network_stack=1073)
  "$IPT" -w -t mangle -A TPMETA_OUT -m owner --uid-owner 0-1999 -j MARK --set-xmark 0x0/"$FWMARK" || return 1
  "$IPT" -w -t mangle -A TPMETA_OUT -m owner --uid-owner 0-1999 -j RETURN || return 1
  for u in $OWN_UIDS; do
    "$IPT" -w -t mangle -A TPMETA_OUT -m owner --uid-owner "$u" -j RETURN || return 1
  done

  # Bypass VPN apps themselves so Tailscale / WireGuard / other VPN tunnels coexist seamlessly
  for u in $VPN_UIDS; do
    "$IPT" -w -t mangle -A TPMETA_OUT -m owner --uid-owner "$u" -j RETURN || return 1
  done

  # Bypass local, LAN, CGNAT/Tailnet (100.64.0.0/10), link-local, multicast
  for cidr in \
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 \
    169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 \
    224.0.0.0/4 240.0.0.0/4 255.255.255.255/32; do
    "$IPT" -w -t mangle -A TPMETA_OUT -d "$cidr" -j RETURN || return 1
  done

  # Skip DNS port 53 (handled by nat REDIRECT -> mihomo DNS)
  "$IPT" -w -t mangle -A TPMETA_OUT -p udp --dport 53 -j RETURN || return 1
  "$IPT" -w -t mangle -A TPMETA_OUT -p tcp --dport 53 -j RETURN || return 1

  case "$APP_MODE" in
    whitelist)
      for u in $WL_UIDS; do
        "$IPT" -w -t mangle -A TPMETA_OUT -p tcp -m owner --uid-owner "$u" -j MARK --set-xmark "$FWMARK"/"$FWMARK" || return 1
        "$IPT" -w -t mangle -A TPMETA_OUT -p udp -m owner --uid-owner "$u" -j MARK --set-xmark "$FWMARK"/"$FWMARK" || return 1
      done
      ;;
    blacklist)
      for u in $BL_UIDS; do
        "$IPT" -w -t mangle -A TPMETA_OUT -m owner --uid-owner "$u" -j RETURN || return 1
      done
      "$IPT" -w -t mangle -A TPMETA_OUT -p tcp -j MARK --set-xmark "$FWMARK"/"$FWMARK" || return 1
      "$IPT" -w -t mangle -A TPMETA_OUT -p udp -j MARK --set-xmark "$FWMARK"/"$FWMARK" || return 1
      ;;
    *)
      # all
      "$IPT" -w -t mangle -A TPMETA_OUT -p tcp -j MARK --set-xmark "$FWMARK"/"$FWMARK" || return 1
      "$IPT" -w -t mangle -A TPMETA_OUT -p udp -j MARK --set-xmark "$FWMARK"/"$FWMARK" || return 1
      ;;
  esac

  # 2. mangle PREROUTING: deliver marked loopback packets into mihomo TPROXY
  "$IPT" -w -t mangle -N TPMETA_PRE || return 1
  "$IPT" -w -t mangle -A TPMETA_PRE -p tcp -m mark --mark "$FWMARK"/"$FWMARK" -j TPROXY --on-port "$TPROXY_PORT" --on-ip 127.0.0.1 --tproxy-mark "$FWMARK"/"$FWMARK" || return 1
  "$IPT" -w -t mangle -A TPMETA_PRE -p udp -m mark --mark "$FWMARK"/"$FWMARK" -j TPROXY --on-port "$TPROXY_PORT" --on-ip 127.0.0.1 --tproxy-mark "$FWMARK"/"$FWMARK" || return 1
  "$IPT" -w -t mangle -I PREROUTING 1 -j TPMETA_PRE || return 1

  # 3. nat OUTPUT: DNS interception (never touches mihomo GID, localhost, or CGNAT/Tailscale 100.64.0.0/10)
  "$IPT" -w -t nat -N TPMETA_DNS || return 1
  "$IPT" -w -t nat -A TPMETA_DNS -m owner --gid-owner "$MIHOMO_GID" -j RETURN || return 1
  "$IPT" -w -t nat -A TPMETA_DNS -d 127.0.0.0/8 -j RETURN || return 1
  "$IPT" -w -t nat -A TPMETA_DNS -d 100.64.0.0/10 -j RETURN || return 1
  for u in $OWN_UIDS; do
    "$IPT" -w -t nat -A TPMETA_DNS -m owner --uid-owner "$u" -j RETURN || return 1
  done
  for u in $VPN_UIDS; do
    "$IPT" -w -t nat -A TPMETA_DNS -m owner --uid-owner "$u" -j RETURN || return 1
  done

  case "$APP_MODE" in
    whitelist)
      # In whitelist mode, leave system netd (uid 0) untouched; only redirect whitelisted app direct DNS
      "$IPT" -w -t nat -A TPMETA_DNS -m owner --uid-owner 0 -j RETURN || return 1
      for u in $WL_UIDS; do
        "$IPT" -w -t nat -A TPMETA_DNS -p udp --dport 53 -m owner --uid-owner "$u" -j REDIRECT --to-ports "$DNS_PORT" || return 1
        "$IPT" -w -t nat -A TPMETA_DNS -p tcp --dport 53 -m owner --uid-owner "$u" -j REDIRECT --to-ports "$DNS_PORT" || return 1
      done
      ;;
    blacklist)
      # Redirect netd (uid 0, gid 0) + non-blacklisted apps to mihomo redir-host DNS
      # (redir-host returns real CN/global IPs, never fake-ip, so blacklisted apps & VPNs stay healthy)
      for u in $BL_UIDS; do
        "$IPT" -w -t nat -A TPMETA_DNS -m owner --uid-owner "$u" -j RETURN || return 1
      done
      "$IPT" -w -t nat -A TPMETA_DNS -p udp --dport 53 -j REDIRECT --to-ports "$DNS_PORT" || return 1
      "$IPT" -w -t nat -A TPMETA_DNS -p tcp --dport 53 -j REDIRECT --to-ports "$DNS_PORT" || return 1
      ;;
    *)
      "$IPT" -w -t nat -A TPMETA_DNS -p udp --dport 53 -j REDIRECT --to-ports "$DNS_PORT" || return 1
      "$IPT" -w -t nat -A TPMETA_DNS -p tcp --dport 53 -j REDIRECT --to-ports "$DNS_PORT" || return 1
      ;;
  esac
  "$IPT" -w -t nat -I OUTPUT 1 -j TPMETA_DNS || return 1

  # 4. ip6tables filter OUTPUT: fast-reject external IPv6 for proxied traffic so Happy Eyeballs
  #    instantly uses IPv4 TPROXY (preserves ::1, link-local, fc00::/7 including Tailscale fd7a::/48)
  "$IP6T" -w -t filter -N TPMETA_OUT6 || return 1
  "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --gid-owner "$MIHOMO_GID" -j RETURN || return 1
  "$IP6T" -w -t filter -A TPMETA_OUT6 -d ::1/128 -j RETURN || return 1
  "$IP6T" -w -t filter -A TPMETA_OUT6 -d fe80::/10 -j RETURN || return 1
  "$IP6T" -w -t filter -A TPMETA_OUT6 -d fc00::/7 -j RETURN || return 1
  "$IP6T" -w -t filter -A TPMETA_OUT6 -d ff00::/8 -j RETURN || return 1
  for u in $OWN_UIDS; do
    "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner "$u" -j RETURN || return 1
  done
  for u in $VPN_UIDS; do
    "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner "$u" -j RETURN || return 1
  done

  case "$APP_MODE" in
    whitelist)
      "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner 0-1999 -j RETURN || return 1
      for u in $WL_UIDS; do
        "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner "$u" -j REJECT --reject-with icmp6-adm-prohibited || return 1
      done
      ;;
    blacklist)
      # Reject external IPv6 DNS from netd so DNS cleanly falls back to IPv4 -> mihomo DNS 1053
      "$IP6T" -w -t filter -A TPMETA_OUT6 -p udp --dport 53 -m owner --uid-owner 0 -j REJECT --reject-with icmp6-adm-prohibited || return 1
      "$IP6T" -w -t filter -A TPMETA_OUT6 -p tcp --dport 53 -m owner --uid-owner 0 -j REJECT --reject-with icmp6-adm-prohibited || return 1
      "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner 0-1999 -j RETURN || return 1
      for u in $BL_UIDS; do
        "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner "$u" -j RETURN || return 1
      done
      "$IP6T" -w -t filter -A TPMETA_OUT6 -j REJECT --reject-with icmp6-adm-prohibited || return 1
      ;;
    *)
      "$IP6T" -w -t filter -A TPMETA_OUT6 -p udp --dport 53 -m owner --uid-owner 0 -j REJECT --reject-with icmp6-adm-prohibited || return 1
      "$IP6T" -w -t filter -A TPMETA_OUT6 -p tcp --dport 53 -m owner --uid-owner 0 -j REJECT --reject-with icmp6-adm-prohibited || return 1
      "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner 0-1999 -j RETURN || return 1
      "$IP6T" -w -t filter -A TPMETA_OUT6 -j REJECT --reject-with icmp6-adm-prohibited || return 1
      ;;
  esac
  "$IP6T" -w -t filter -I OUTPUT 1 -j TPMETA_OUT6 || return 1

  # Start marking traffic only after every target is in place.
  "$IPT" -w -t mangle -I OUTPUT 1 -j TPMETA_OUT || return 1
  rules_intact || return 1
  printf '%s' "$CUR_HASH" > "$ACTIVE_HASHFILE" || return 1
  log_msg "rules installed (app_mode=$APP_MODE, whitelist_uids=$(printf '%s' "$WL_UIDS" | wc -w | tr -d ' '), blacklist_uids=$(printf '%s' "$BL_UIDS" | wc -w | tr -d ' '), vpn_bypass_uids=$(printf '%s' "$VPN_UIDS" | wc -w | tr -d ' '))"
}

# Fail closed: any partial iptables/ip-rule installation is torn down before
# returning. reconcile() then stops mihomo and restores Private DNS.
install_rules() {
  if _install_rules_body; then
    return 0
  fi
  teardown_rules
  return 1
}

rules_intact() {
  "$IPT" -w -t mangle -C OUTPUT -j TPMETA_OUT 2>/dev/null || return 1
  "$IPT" -w -t mangle -C PREROUTING -j TPMETA_PRE 2>/dev/null || return 1
  "$IPT" -w -t nat -C OUTPUT -j TPMETA_DNS 2>/dev/null || return 1
  "$IP6T" -w -t filter -C OUTPUT -j TPMETA_OUT6 2>/dev/null || return 1
  "$IP" -4 rule show | awk -v pref="$RULE_PREF:" -v mark="$FWMARK/$FWMARK" -v tab="$TABLE_ID" '
    $1==pref && $4=="fwmark" && $5==mark && $6=="lookup" && $7==tab {ok=1} END{exit !ok}' || return 1
  "$IP" -4 route show table "$TABLE_ID" 2>/dev/null | grep -Fq 'local default dev lo '
}

set_runtime() {
  if [ "$PREV_STATE" != "$1" ]; then
    echo "$1" > "$RUNTIME_STATEFILE.tmp" && mv "$RUNTIME_STATEFILE.tmp" "$RUNTIME_STATEFILE"
  fi
}

cleanup_runtime_locked() {
  teardown_rules
  stop_mihomo
  restore_private_dns || true
}

rollback_runtime() {
  cleanup_runtime_locked
  set_runtime error
}

reconcile() {
  force_restart="${1:-0}"
  load_state
  PREV_STATE=$(cat "$RUNTIME_STATEFILE" 2>/dev/null)
  cur_ssid=$(get_current_wifi_ssid)
  on_bypass=0
  if [ -n "$cur_ssid" ] && is_ssid_in_bypass_list "$cur_ssid"; then
    on_bypass=1
  fi

  target=active
  if [ "$ENABLED" != 1 ] || [ -f "$MODDIR/disable" ]; then
    target=stopped
    [ ! -f "$WIFI_OVERRIDE" ] || rm -f "$WIFI_OVERRIDE"
  elif [ "$WIFI_AUTO_SLEEP" = 1 ] && [ "$on_bypass" = 1 ]; then
    override_ssid=$(cat "$WIFI_OVERRIDE" 2>/dev/null || true)
    if [ "$override_ssid" = "$cur_ssid" ]; then
      target=active
    else
      [ ! -f "$WIFI_OVERRIDE" ] || rm -f "$WIFI_OVERRIDE"
      target=sleep_wifi
    fi
  elif [ -f "$WIFI_OVERRIDE" ]; then
    rm -f "$WIFI_OVERRIDE"
  fi

  if [ "$target" != active ]; then
    if [ "$PREV_STATE" != "$target" ] || [ -f "$MIHOMO_PIDFILE" ] || [ -f "$ACTIVE_HASHFILE" ] || [ "$force_restart" = 1 ]; then
      teardown_rules
      stop_mihomo
      set_runtime "$target"
      log_msg "state=$target (wifi_auto_sleep=$WIFI_AUTO_SLEEP, ssid=$cur_ssid)"
    fi
    # Stop/uninstall/sleep all hand the original Private DNS setting back.
    # restore_private_dns is idempotent and retries a previously failed restore.
    restore_private_dns || true
    return 0
  fi

  if [ "$force_restart" = "1" ]; then
    teardown_rules
    stop_mihomo
  fi

  if ! is_mihomo_running; then
    if [ "$PREV_STATE" = active ]; then teardown_rules; fi
    if ! preflight_runtime; then
      log_msg "ERROR: preflight failed: $(cat "$LAST_ERRFILE" 2>/dev/null)"
      rollback_runtime
      return 1
    fi
    if ! apply_private_dns; then
      set_last_error "无法备份或关闭 Android 私人 DNS，已放弃启动"
      log_msg "ERROR: private DNS backup/apply failed; startup aborted"
      rollback_runtime
      return 1
    fi
    if ! start_mihomo; then
      log_msg "ERROR: mihomo start failed; rolled back"
      rollback_runtime
      return 1
    fi
  else
    # Keep the setting under custody if a previous restore was incomplete.
    if ! apply_private_dns; then
      set_last_error "无法确认 Android 私人 DNS 状态，已回滚"
      log_msg "ERROR: private DNS custody failed while running; rolled back"
      rollback_runtime
      return 1
    fi
  fi

  CUR_HASH=$(compute_rules_hash)
  PREV_HASH=$(cat "$ACTIVE_HASHFILE" 2>/dev/null || echo "")
  if [ "$force_restart" = "1" ] || ! rules_intact || [ "$CUR_HASH" != "$PREV_HASH" ]; then
    if ! install_rules; then
      set_last_error "透明代理规则安装或校验失败，已撤销转发"
      log_msg "ERROR: rule setup failed, rolled back"
      rollback_runtime
      return 1
    fi
  fi
  set_runtime active
}

# Scripts that source lib.sh get unified cleanup traps. service.sh installs
# its own daemon lifecycle traps afterwards and calls tproxy_temp_cleanup from
# its cleanup handler, so it is covered as well.
tproxy_install_cleanup_traps
