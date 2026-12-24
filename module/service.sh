#!/system/bin/sh
# TProxy Meta Boot & Watchdog Daemon (runs independently of Android App)
MODDIR=${0%/*}
. "$MODDIR/lib.sh"

exec 8>>"$RUNDIR/daemon.lock" || exit 1
/system/bin/flock -n 0 <&8 || exit 0
if [ "$1" != manual ]; then
  while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 2; done
  sleep 3
  rm -f "$WIFI_OVERRIDE"
  # Enforce plain DNS so Android netd's opportunistic DoT cannot bypass the mihomo DNS hijack.
  settings put global private_dns_mode off >/dev/null 2>&1 || true
  settings put global private_dns_specifier '' >/dev/null 2>&1 || true
  # Wait until Android has installed a usable IPv4 route (Wi-Fi association can finish after boot_completed).
  net_wait=0
  while [ "$net_wait" -lt 120 ]; do
    if ip route get 223.5.5.5 2>/dev/null | grep -q ' via '; then break; fi
    sleep 1
    net_wait=$((net_wait + 1))
  done
  sleep 2
fi
echo $$ > "$DAEMON_PIDFILE"

cleanup() {
  trap - TERM INT HUP
  lock_acquire || exit 1
  teardown_rules
  stop_mihomo
  echo "stopped" > "$RUNTIME_STATEFILE"
  rm -f "$DAEMON_PIDFILE"
  log_msg "daemon stopped cleanly"
  lock_release
  exit 0
}
trap cleanup TERM INT HUP

# Boot restore check
lock_acquire || exit 1
load_state
if [ "$1" != manual ] && [ "$RESTORE_ON_BOOT" != "1" ] && [ "$ENABLED" = "1" ]; then
  ENABLED=0
  save_state
  log_msg "boot restore disabled -> forcing ENABLED=0 on boot"
else
  log_msg "daemon started (pid=$$, enabled=$ENABLED, profile=$ACTIVE_PROFILE, app_mode=$APP_MODE, wifi_auto_sleep=$WIFI_AUTO_SLEEP)"
fi
reconcile 1
lock_release

pause=6
while true; do
  sleep "$pause"
  if lock_acquire; then
    if reconcile 0; then
      pause=6
    else
      pause=$((pause * 2))
      [ "$pause" -le 60 ] || pause=60
    fi
    lock_release
  fi
done
