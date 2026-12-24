#!/system/bin/sh
# Shared library for TProxy Meta Root module (KernelSU / Magisk / APatch)
MODDIR="/data/adb/modules/tproxy_meta"
DATADIR="/data/adb/tproxy_meta"
APP_PKG="io.github.igngserver.tproxymeta"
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

BUSYBOX=$(detect_busybox)
IP="/system/bin/ip"
IPT="/system/bin/iptables"
IP6T="/system/bin/ip6tables"
SS="/system/bin/ss"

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
LAST_ERRFILE="$RUNDIR/last_error"
LOGFILE="$RUNDIR/daemon.log"
MIHOMO_LOG="$RUNDIR/mihomo.log"
LOCKFILE="$RUNDIR/op.lock"
ACTIVE_HASHFILE="$RUNDIR/rules.hash"
VPN_CACHE_FILE="$RUNDIR/vpn_uids.cache"
VPN_CACHE_MTIME="$RUNDIR/vpn_uids.mtime"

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

log_msg() {
  ts=$(date "+%m-%d %H:%M:%S")
  echo "[$ts] $1" >> "$LOGFILE"
  lines=$(wc -l < "$LOGFILE" 2>/dev/null || echo 0)
  if [ "$lines" -gt 400 ]; then
    tail -n 200 "$LOGFILE" > "${LOGFILE}.tmp" && mv "${LOGFILE}.tmp" "$LOGFILE"
  fi
}

lock_acquire() {
  exec 9>>"$LOCKFILE" || return 1
  tries=0
  until /system/bin/flock -n 0 <&9; do
    tries=$((tries+1))
    if [ "$tries" -ge 120 ]; then
      echo "Backend busy" >&2
      exec 9>&-
      return 1
    fi
    sleep 0.1
  done
}

lock_release() {
  exec 9>&-
}

daemon_running() {
  read -r dpid < "$DAEMON_PIDFILE" || return 1
  case "$dpid" in ''|*[!0-9]*) return 1;; esac
  tr '\000' '\n' < "/proc/$dpid/cmdline" | grep -Fxq "$MODDIR/service.sh"
} 2>/dev/null

valid_id() {
  case "$1" in ''|*[!a-zA-Z0-9_-]*) return 1;; esac
}

ensure_defaults() {
  if [ ! -f "$SECRET_FILE" ]; then
    if [ -r /proc/sys/kernel/random/uuid ]; then
      tr -d '-' < /proc/sys/kernel/random/uuid > "$SECRET_FILE"
    else
      date +%s$$ > "$SECRET_FILE"
    fi
    chmod 600 "$SECRET_FILE"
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

resolve_uid() {
  pkg="$1"
  awk -v p="$pkg" '$1 == p {print $2; exit}' /data/system/packages.list 2>/dev/null
}

read_pkg_uids() {
  conf="$1"
  uids=""
  [ -r "$conf" ] || { printf ''; return 0; }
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

get_vpn_uids() {
  force_scan="${1:-0}"
  cur_mtime=$(stat -c %Y /data/system/packages.list 2>/dev/null || echo "0")
  if [ "$force_scan" != "1" ] && [ -f "$VPN_CACHE_FILE" ] && [ "$(cat "$VPN_CACHE_MTIME" 2>/dev/null)" = "$cur_mtime" ]; then
    cat "$VPN_CACHE_FILE"
    return 0
  fi

  uids=""
  # Known VPN / proxy packages (our own controller app is handled separately via OWN_UID)
  known_pkgs="com.tailscale.ipn com.wireguard.android net.openvpn.openvpn de.blinkt.openvpn com.github.metacubex.clash.meta com.follow.clash io.nekohasekai.sfa com.v2ray.ang com.v2ray.v2rayng com.surfboard.android"
  detected=$(cmd package query-services --brief --components -a android.net.VpnService 2>/dev/null |
    awk -F/ 'NF==2 && $1 ~ /^[a-zA-Z0-9_.]+$/ {print $1}' | sort -u)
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
  printf '%s' "$cur_mtime" > "$VPN_CACHE_MTIME"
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
  # 3. Fallback: iw dev wlan0 link
  if [ -z "$ssid" ] || [ "$ssid" = "<unknown ssid>" ]; then
    if [ -x /system/bin/iw ]; then
      ssid=$(/system/bin/iw dev wlan0 link 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | head -n 1)
    fi
  fi
  case "$ssid" in
    ""|"<unknown ssid>"|"<none>") printf '' ;;
    *) printf '%s' "$ssid" ;;
  esac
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
  read -r mpid < "$MIHOMO_PIDFILE" || return 1
  case "$mpid" in ''|*[!0-9]*) return 1;; esac
  [ "$(readlink "/proc/$mpid/exe")" = "$BIN" ]
} 2>/dev/null

stop_mihomo() {
  if is_mihomo_running; then
    kill "$mpid" 2>/dev/null
    i=0
    while [ "$i" -lt 15 ] && is_mihomo_running; do
      sleep 0.1
      i=$((i + 1))
    done
    if is_mihomo_running; then kill -9 "$mpid" 2>/dev/null; fi
  fi
  rm -f "$MIHOMO_PIDFILE"
}

ports_ready() {
  "$SS" -H -ltnup 2>/dev/null | awk -v owner="pid=$mpid," -v t="$TPROXY_PORT" -v d="$DNS_PORT" -v a="$API_PORT" -v m="$MIXED_PORT" '
    index($0,owner) { n=split($5,p,":"); seen[$1,p[n]]=1 }
    END { exit !(seen["tcp",t] && seen["udp",t] && seen["tcp",d] && seen["udp",d] && seen["tcp",a] && seen["tcp",m]) }'
}

start_mihomo() {
  pid="$ACTIVE_PROFILE"
  if [ -z "$pid" ]; then
    echo "尚未选择配置文件，请先在配置页导入并选中一份配置" > "$LAST_ERRFILE"
    log_msg "ERROR: no active profile configured"
    return 1
  fi
  pdir="$PROFILES_DIR/$pid"
  cfg="$pdir/runtime.yaml"
  wdir="$pdir/workdir"

  if [ ! -f "$cfg" ]; then
    echo "配置文件缺失: $pid" > "$LAST_ERRFILE"
    log_msg "ERROR: missing $cfg"
    return 1
  fi

  if [ ! -x "$BIN" ] || [ -z "$BUSYBOX" ] || [ ! -x "$BUSYBOX" ]; then
    echo "Mihomo 或 BusyBox 不可执行，请检查 Root 模块安装" > "$LAST_ERRFILE"
    log_msg "ERROR: executable missing (bin=$BIN, busybox=$BUSYBOX)"
    return 1
  fi
  ensure_profile_workdir "$pid"

  # Ensure secret and mode in runtime.yaml match current state
  sec=$(cat "$SECRET_FILE" 2>/dev/null)
  if [ -n "$sec" ]; then
    sed -i "s|^secret:.*|secret: '${sec}'|" "$cfg" 2>/dev/null || true
  fi
  if [ -n "$PROXY_MODE" ]; then
    sed -i "s|^mode:.*|mode: ${PROXY_MODE}|" "$cfg" 2>/dev/null || true
  fi

  # Validate config first
  if ! "$BIN" -t -d "$wdir" -f "$cfg" > "$RUNDIR/test.out" 2>&1; then
    tail -n 5 "$RUNDIR/test.out" > "$LAST_ERRFILE"
    log_msg "ERROR: mihomo config test failed for $pid: $(tail -n 2 "$RUNDIR/test.out" | tr '\n' ' ')"
    return 1
  fi

  : > "$LAST_ERRFILE"
  # Rotate mihomo log if too big
  if [ -f "$MIHOMO_LOG" ]; then
    mlines=$(wc -l < "$MIHOMO_LOG" 2>/dev/null || echo 0)
    [ "$mlines" -gt 500 ] && tail -n 200 "$MIHOMO_LOG" > "${MIHOMO_LOG}.tmp" && mv "${MIHOMO_LOG}.tmp" "$MIHOMO_LOG"
  fi

  # Launch mihomo with uid=0, gid=$MIHOMO_GID so it has CAP_NET_ADMIN for TPROXY
  # while iptables --gid-owner $MIHOMO_GID cleanly exempts 100% of mihomo sockets
  "$BUSYBOX" setuidgid 0:"$MIHOMO_GID" "$BIN" -d "$wdir" -f "$cfg" 8>&- 9>&- </dev/null >> "$MIHOMO_LOG" 2>&1 &
  mpid=$!
  echo "$mpid" > "$MIHOMO_PIDFILE"

  i=0
  while [ "$i" -lt 25 ]; do
    if ! kill -0 "$mpid" 2>/dev/null; then
      tail -n 5 "$MIHOMO_LOG" > "$LAST_ERRFILE"
      log_msg "ERROR: mihomo exited early (profile=$pid)"
      rm -f "$MIHOMO_PIDFILE"
      return 1
    fi
    if is_mihomo_running && ports_ready; then
      log_msg "mihomo started (pid=$mpid, profile=$pid, mode=$PROXY_MODE, tproxy=$TPROXY_PORT, api=$API_PORT)"
      return 0
    fi
    sleep 0.2
    i=$((i + 1))
  done
  echo "Mihomo 未能监听全部代理、DNS 和控制端口，请检查端口冲突" > "$LAST_ERRFILE"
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
  printf '%s|%s|%s|%s|%s' "$APP_MODE" "$wl" "$bl" "$vpn" "$(resolve_uid "$APP_PKG")"
}

install_rules() {
  teardown_rules
  IFS='|' read -r APP_MODE WL_UIDS BL_UIDS VPN_UIDS OWN_UID <<EOF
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
  [ -z "$OWN_UID" ] || "$IPT" -w -t mangle -A TPMETA_OUT -m owner --uid-owner "$OWN_UID" -j RETURN || return 1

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
  [ -z "$OWN_UID" ] || "$IPT" -w -t nat -A TPMETA_DNS -m owner --uid-owner "$OWN_UID" -j RETURN || return 1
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
  [ -z "$OWN_UID" ] || "$IP6T" -w -t filter -A TPMETA_OUT6 -m owner --uid-owner "$OWN_UID" -j RETURN || return 1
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
  log_msg "rules installed (app_mode=$APP_MODE, wl=[$WL_UIDS], bl=[$BL_UIDS], vpn_bypass=[$VPN_UIDS])"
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
    return 0
  fi

  if [ "$force_restart" = "1" ]; then
    teardown_rules
    stop_mihomo
  fi

  if ! is_mihomo_running; then
    if [ "$PREV_STATE" = active ]; then teardown_rules; fi
    if ! start_mihomo; then
      teardown_rules
      set_runtime error
      return 1
    fi
  fi

  CUR_HASH=$(compute_rules_hash)
  PREV_HASH=$(cat "$ACTIVE_HASHFILE" 2>/dev/null || echo "")
  if [ "$force_restart" = "1" ] || ! rules_intact || [ "$CUR_HASH" != "$PREV_HASH" ]; then
    if ! install_rules; then
      teardown_rules
      stop_mihomo
      echo "透明代理规则安装或校验失败，已撤销转发" > "$LAST_ERRFILE"
      log_msg "ERROR: rule setup failed, rolled back"
      set_runtime error
      return 1
    fi
  fi
  set_runtime active
}
