#!/usr/bin/env bash
# scroll.sh <label>: Settings scroll jank at the current wm size (coords scaled to the logical size), + SF composition mid-scroll
L=$1; S=${OUT:-.}   # SurfaceFlinger dumps go to $OUT (default: current dir)
a() { timeout ${2:-60} adb shell "$1" 2>/dev/null | tr -d '\r'; }
sz=$(a 'wm size' | awk -F': ' '/Override/{print $2} END{}'); [ -n "$sz" ] || sz=$(a 'wm size' | awk -F': ' '/Physical/{print $2}')
W=${sz%x*}; H=${sz#*x}; X=$((W/2)); Y1=$((H*1500/1920)); Y2=$((H*500/1920))
a 'input keyevent WAKEUP'; sleep 1
a 'am force-stop com.android.settings; am start -n com.android.settings/.Settings >/dev/null'; sleep 4
a 'dumpsys gfxinfo com.android.settings reset >/dev/null'
( sleep 4; a 'dumpsys SurfaceFlinger' > $S/sf-$L.txt ) &
a "for i in 1 2 3 4 5 6; do input swipe $X $Y1 $X $Y2 300; sleep 0.6; input swipe $X $Y2 $X $Y1 300; sleep 0.6; done" 90
wait
r=$(a 'dumpsys gfxinfo com.android.settings' | grep -E 'Total frames|Janky frames:|50th perc|90th perc|99th perc|Slow issue|Missed Vsync|Slow UI|Slow bitmap|deadline' | tr -s ' ' | tr '\n' ' ')
comp=$(grep -oE 'composition=(CLIENT|DEVICE)' $S/sf-$L.txt | sort | uniq -c | tr -s ' ' | tr '\n' ' ')
echo "$L size=$sz sat=$(grep -c 'colorTransformMatrix=\[\[1.000,0.000,0.000' $S/sf-$L.txt)id | $comp| $r"
