#!/usr/bin/env bash
# Same benchmark on any Android version of the mirror (over adb). Usage: bench.sh <label>
# Needs: the host http server on 127.0.0.1:8765 serving www/ with request logging to www.log, FOSS Browser APK.
set -uo pipefail
L=${1:?label}; S=$(dirname "$0"); OUT=$S/bench-$L.txt
APK=${BROWSER_APK:?path to de.baumann.browser APK}
a() { timeout ${2:-60} adb shell "$1" 2>/dev/null | tr -d '\r'; }
adb reverse tcp:8765 tcp:8765 >/dev/null
{
echo "== $L  $(date '+%F %T')"
echo "android=$(a 'getprop ro.build.version.release') sdk=$(a 'getprop ro.build.version.sdk') build=$(a 'getprop ro.build.display.id')"
echo "webview=$(a 'dumpsys webviewupdate' | grep -m1 -oE 'Current WebView package \(name, version\): \([^)]*\)')"
echo "uptime_s=$(a 'cut -d" " -f1 /proc/uptime')"
a 'grep -E "MemTotal|MemAvailable" /proc/meminfo' | tr -s ' ' | tr '\n' ' '; echo
echo "procs=$(a 'ps -A | wc -l') load=$(a 'cat /proc/loadavg')"
a 'wm size reset; wm density reset; settings put system screen_off_timeout 600000; input keyevent WAKEUP; wm dismiss-keyguard'
sleep 2
echo "-- settings scroll (12 swipes, dumpsys gfxinfo)"
a 'am force-stop com.android.settings; am start -n com.android.settings/.Settings >/dev/null'; sleep 4
a 'dumpsys gfxinfo com.android.settings reset >/dev/null'
a 'for i in 1 2 3 4 5 6; do input swipe 540 1500 540 500 300; sleep 0.6; input swipe 540 500 540 1500 300; sleep 0.6; done' 90
a 'dumpsys gfxinfo com.android.settings' | grep -E 'Total frames|Janky frames:|50th perc|90th perc|99th perc' | tr -s ' ' | tr '\n' ' '; echo
echo "-- dashboard page in FOSS Browser (system WebView)"
a 'pm list packages de.baumann.browser' | grep -q browser || timeout 120 adb install -r "$APK" >/dev/null
a 'am force-stop de.baumann.browser'
a "am start -a android.intent.action.VIEW -d 'http://127.0.0.1:8765/dash.html?l=$L' de.baumann.browser" >/dev/null
sleep 3; a 'input tap 238 1553'   # FOSS Browser: "unsecured connection" dialog -> http://
for i in $(seq 1 30); do sleep 2; grep -q "l=$L&" "$S/www.log" && break; done
grep -o "GET /r?l=$L&[^ ]*" "$S/www.log" | tail -1 | sed 's/%20/ /g; s/%2F/\//g; s/%3B/;/g; s/%28/(/g; s/%29/)/g'
timeout 10 adb exec-out screencap -p > "$S/bench-$L.png"
echo "-- top during idle"
a 'am force-stop de.baumann.browser; input keyevent HOME'; sleep 5
a 'top -b -n1 -m 6' | sed -n '4,12p'
echo "-- crashes since boot: $(a 'logcat -d -b crash' | grep -c 'Process:')"
} | tee "$OUT"
