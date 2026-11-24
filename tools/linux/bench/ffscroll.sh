#!/usr/bin/env bash
# ffscroll.sh <label>: Fennec on bt.no, 8 fling swipes down+up, frame pacing of Gecko's SurfaceView from SF --latency.
L=$1; a(){ timeout ${2:-60} adb shell "$1" 2>/dev/null | tr -d '\r'; }
a 'input keyevent WAKEUP; svc power stayon true'; sleep 1
a 'am start -W -a android.intent.action.VIEW -d https://www.bt.no/ -p org.mozilla.fennec_fdroid >/dev/null'; sleep 18
LAYER=$(a 'dumpsys SurfaceFlinger --list' | grep -m1 -oE '[0-9a-f]+ SurfaceView\[org.mozilla.fennec_fdroid[^]]*\]\(BLAST\)#[0-9]+')
[ -n "$LAYER" ] || { echo "$L: no fennec layer"; exit 1; }
a "dumpsys SurfaceFlinger --latency-clear" >/dev/null
TMP=$(mktemp)
a "for i in 1 2 3 4; do input swipe 540 1500 540 400 150; sleep 0.8; input swipe 540 1500 540 400 150; sleep 0.8; input swipe 540 400 540 1500 150; sleep 0.8; input swipe 540 400 540 1500 150; sleep 0.8; done" 90 &
SW=$!; while kill -0 $SW 2>/dev/null; do a "dumpsys SurfaceFlinger --latency '$LAYER'" | tail -n +2 >> $TMP; sleep 1; done
a "dumpsys SurfaceFlinger --latency '$LAYER'" | tail -n +2 >> $TMP
sort -u -k2,2n $TMP | awk -v L="$L" '$2>0 && $2<9e18 {t[n++]=$2} END{ if(n<3){print L": too few frames ("n")"; exit}
  for(i=1;i<n;i++){d=(t[i]-t[i-1])/1e6; if(d<200){s+=d;c++; if(d>34)slow++; if(d>50)vslow++; dd[c]=d}}
  asort(dd); printf "%s: frames=%d mean=%.1fms (%.0f fps) >34ms=%.1f%% >50ms=%.1f%% p90=%.0fms p99=%.0fms\n", L, c, s/c, 1000/(s/c), 100*slow/c, 100*vslow/c, dd[int(c*0.9)], dd[int(c*0.99)] }'
rm -f $TMP
