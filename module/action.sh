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
_iface=$(get_active_interface)
echo "Active Interface: ${_iface:-unknown} (IPv4 $(get_interface_ipv4 "$_iface"))"
echo "IPv6 Policy: BLOCK external IPv6 for proxied apps (IPv4 fallback; not proxied)"
echo "Hotspot Clients: unsupported (rules cover local OUTPUT only, not forwarded traffic)"
_pdns=$(cat "$DNS_BACKUP_MODE" 2>/dev/null || echo "not backed up")
echo "Private DNS: mode=off while active; original mode=${_pdns}"
echo "--- Recent Logs ---"
tail -n 12 "$LOGFILE" 2>/dev/null | redact_stream || true
