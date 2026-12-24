#!/system/bin/sh
ui_print "- Installing TProxy Meta Root Module..."
set_perm_recursive "$MODPATH" 0 0 0755 0644
for f in service.sh ctl.sh lib.sh action.sh uninstall.sh; do
  [ -f "$MODPATH/$f" ] && set_perm "$MODPATH/$f" 0 0 0755
done
if [ -f "$MODPATH/bin/mihomo" ]; then
  set_perm "$MODPATH/bin/mihomo" 0 0 0755
else
  ui_print "! Warning: bin/mihomo not bundled. Place arm64 mihomo binary at /data/adb/modules/tproxy_meta/bin/mihomo"
fi
mkdir -p /data/adb/tproxy_meta/profiles /data/adb/tproxy_meta/geo /data/adb/tproxy_meta/run
ui_print "- Done! Install the TProxy Meta controller app and grant Root."
