#!/usr/bin/env bash
# Read-only feature/health report for the SATS mirror over adb (works on stock Android 10 and on GSIs, root not needed).
# Usage: feature-check.sh [outfile]   — prints a report; nothing on the device is changed.
set -uo pipefail
OUT=${1:-/dev/stdout}
a() { timeout 30 adb shell "$@" 2>/dev/null | tr -d '\r'; }
sec() { printf '\n## %s\n' "$1"; }
{
echo "# Mirror feature check  $(date -Iseconds)"
sec "System"
a 'echo "android=$(getprop ro.build.version.release) sdk=$(getprop ro.build.version.sdk) build=$(getprop ro.build.display.id)"
   echo "lineage=$(getprop ro.lineage.version) patch=$(getprop ro.build.version.security_patch) gsi=$(getprop ro.gsid.image_running)"
   echo "kernel=$(uname -r) selinux=$(getenforce) vndk=$(getprop ro.vndk.version) uptime=$(cut -d. -f1 /proc/uptime)s boot_completed=$(getprop sys.boot_completed)"
   echo "bpf.progs_loaded=$(getprop bpf.progs_loaded)"; df -h /data | tail -1; free -m | sed -n 2p'
sec "Display / GPU"
a 'wm size; wm density; dumpsys SurfaceFlinger | grep -m1 "GLES:"; dumpsys SurfaceFlinger | grep -m1 -iE "refresh-rate|fps="; getprop debug.renderengine.backend'
sec "Declared features (pm list features)"
a 'pm list features' | sed 's/^feature://' | sort | tr '\n' ' ' | fold -w 160; echo
sec "Wi-Fi / network"
a 'dumpsys wifi | grep -m1 "Wi-Fi is"; ip -4 addr show wlan0 | grep inet; ping -c 2 -W 2 8.8.8.8 | tail -2'
sec "Bluetooth"
a 'dumpsys bluetooth_manager | grep -m3 -E "enabled:|state:|address:"'
sec "Audio"
a 'dumpsys media.audio_flinger | grep -E "^Output thread|^Input thread|Device: |Devices: " | sort -u | head -12'
sec "Camera"
a 'dumpsys media.camera | grep -E "Number of camera devices|Camera ID:|Device [0-9a-z/]+ is|Facing:|Resolution|STATUS" | head -12; ls -l /dev/video* /dev/mpp_service 2>&1 | head -8'
sec "Media codecs (video)"
a 'dumpsys media.player 2>/dev/null | grep -E "Media type .video|^    (c2|OMX)\." | head -30'
sec "Sensors"
a 'dumpsys sensorservice | grep -E "^[0-9a-fx]+\) " | cut -c1-110 | head -20; dumpsys sensorservice | grep -m1 -i "Total"'
sec "Input (touch, keys)"
a 'getevent -pl 2>/dev/null | grep -E "^add device|name:" | paste - - | sed "s/  */ /g"'
sec "USB"
a 'cat /sys/bus/usb/devices/*/product 2>/dev/null | sort | uniq -c'
sec "Storage / power"
a 'dumpsys battery | grep -E "AC powered|USB powered|present|level"; sm list-volumes all 2>/dev/null'
sec "Crashes since boot"
a 'logcat -d -b crash' | grep -E "Process: |Abort message|Caused by|^.*Exception: " | sed -E 's/^.{19}//' | sort | uniq -c | sort -rn | head -15
sec "Kernel warnings (VPU / IOMMU / GPU)"
a 'dmesg 2>/dev/null | grep -iE "rkvdec|mpp_|iommu|mali.*(error|fault)|Unable to handle" | tail -6'
} > "$OUT"
if [[ $OUT != /dev/stdout ]]; then echo "report written to $OUT"; fi
