#!/system/bin/sh
# Root Manager Action button: displays quick status
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
load_state
echo "=== TProxy Meta Status ==="
echo "Enabled: $ENABLED"
echo "Runtime State: $(cat "$RUNTIME_STATEFILE" 2>/dev/null || echo unknown)"
echo "Active Profile: $ACTIVE_PROFILE ($PROXY_MODE)"
echo "App Mode: $APP_MODE"
echo "Wi-Fi Auto-Sleep: $WIFI_AUTO_SLEEP (ssid=$(get_current_wifi_ssid))"
echo "Restore on Boot: $RESTORE_ON_BOOT"
echo "Mihomo PID: $(cat "$MIHOMO_PIDFILE" 2>/dev/null || echo none)"
echo "--- Recent Logs ---"
tail -n 12 "$LOGFILE" 2>/dev/null || true
