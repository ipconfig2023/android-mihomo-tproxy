#!/system/bin/sh
# Magisk uninstall hook: stop the verified daemon, then run the same idempotent
# cleanup used by the daemon's EXIT/TERM/INT/HUP handler. Never relies on an
# unset/global dpid: stop_daemon() reads and validates the PID itself.
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/airports.sh"

stop_daemon "${UNINSTALL_GRACE:-10}"

if lock_acquire; then
  cleanup_runtime_locked
  printf 'stopped\n' > "$RUNTIME_STATEFILE" 2>/dev/null || true
  rm -f "$DAEMON_PIDFILE"
  log_msg "uninstall cleanup completed"
  lock_release
else
  # The daemon ignored TERM and its lock could not be acquired: still remove
  # every piece of kernel/proxy state. All cleanup functions are idempotent.
  log_msg "WARN: uninstall could not acquire operation lock; forcing cleanup"
  cleanup_runtime_locked
  rm -f "$DAEMON_PIDFILE"
fi
# Airport subscription backups/registry are sensitive root-only state. They
# persist across normal updates/operations but are explicitly removed on
# module uninstall, along with any interrupted-operation temp files.
cleanup_uninstall_airport_state
exit 0
