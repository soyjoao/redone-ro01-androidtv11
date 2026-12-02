#!/system/bin/sh
# Toybox-safe boot hook for user customization
if [ -f /data/local/perf_mode.sh ]; then
    /system/bin/sh /data/local/perf_mode.sh
fi
exit 0
