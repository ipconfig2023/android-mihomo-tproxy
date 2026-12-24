#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
if daemon_running; then kill "$dpid" 2>/dev/null; fi
lock_acquire || exit 1
teardown_rules
stop_mihomo
lock_release
