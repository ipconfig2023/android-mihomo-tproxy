#!/system/bin/sh
# TProxy Meta boot & watchdog daemon. Runs independently of any Android app.
MODDIR=${0%/*}
. "$MODDIR/lib.sh"

# One daemon per boot. fd 8 is intentionally NOT the operation lock (fd 9).
exec 8>>"$RUNDIR/daemon.lock" || exit 1
"$FLOCK_BIN" -n 0 <&8 || exit 0
printf '%s\n' "$$" > "$DAEMON_PIDFILE"
chmod 600 "$DAEMON_PIDFILE" 2>/dev/null || true

cleanup() {
  reason="${1:-EXIT}"
  # Disable all traps first so `exit` from cleanup cannot recurse.
  trap - EXIT TERM INT HUP
  # Remove any operation-owned auth/API/runtime/rollback temp files still
  # registered when the daemon is interrupted.
  tproxy_temp_cleanup || true
  [ "$CLEANUP_DONE" = 1 ] && return 0
  CLEANUP_DONE=1
  log_msg "daemon cleanup triggered ($reason)"
  if [ "$LOCK_HELD" != 1 ]; then
    if ! lock_acquire; then
      # Never leave the device with half-managed networking just because the
      # cooperative lock was unavailable while exiting.
      cleanup_runtime_locked
      printf 'stopped\n' > "$RUNTIME_STATEFILE" 2>/dev/null || true
      rm -f "$DAEMON_PIDFILE"
      log_msg "WARN: cleanup completed without operation lock"
      exit 0
    fi
  fi
  cleanup_runtime_locked
  printf 'stopped\n' > "${RUNTIME_STATEFILE}.tmp.$$" && mv "${RUNTIME_STATEFILE}.tmp.$$" "$RUNTIME_STATEFILE" || printf 'stopped\n' > "$RUNTIME_STATEFILE"
  rm -f "$DAEMON_PIDFILE"
  log_msg "daemon stopped cleanly"
  lock_release
  exit 0
}

# Cover normal exit as well as every catchable termination/hangup signal.
trap 'cleanup EXIT' EXIT
trap 'cleanup TERM' TERM
trap 'cleanup INT' INT
trap 'cleanup HUP' HUP

if [ "$1" != "manual" ]; then
  while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 2; done
  sleep 3
  rm -f "$WIFI_OVERRIDE"
  # Wait until Android has installed a usable IPv4 route (Wi-Fi association
  # can finish after boot_completed). Network names are never hardcoded.
  net_wait=0
  while [ "$net_wait" -lt 120 ]; do
    if "$IP" -4 route get 223.5.5.5 2>/dev/null | grep -q ' via '; then break; fi
    sleep 1
    net_wait=$((net_wait + 1))
  done
  sleep 2
fi

# Boot restore policy.
if lock_acquire; then
  load_state
  if [ "$1" != "manual" ] && [ "$RESTORE_ON_BOOT" != "1" ] && [ "$ENABLED" = "1" ]; then
    ENABLED=0
    save_state
    log_msg "boot restore disabled -> forcing ENABLED=0 on boot"
  else
    log_msg "daemon started (pid=$$, enabled=$ENABLED, profile=$ACTIVE_PROFILE, app_mode=$APP_MODE, wifi_auto_sleep=$WIFI_AUTO_SLEEP)"
  fi
  reconcile 1
  lock_release
else
  log_msg "ERROR: daemon could not acquire operation lock during startup"
fi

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
