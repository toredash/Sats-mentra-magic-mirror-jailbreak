#!/system/bin/sh
# Device-side (adb push to /data/local/tmp, run with sh).
# pres.sh <fps>: set presence fps, sleep the screen, wait for the camera, then 60 s: achieved fps + CPU of the involved processes
P=org.sats.mirror.presence
am broadcast -p $P -a $P.SET --es key fps --ei value $1 >/dev/null
input keyevent WAKEUP; sleep 2; logcat -c; input keyevent SLEEP; sleep 25
pids="$(pidof $P) $(pidof android.hardware.camera.provider@2.4-external-service) $(pidof cameraserver) $(pidof surfaceflinger)"
tick() { for p in $pids; do awk '{print $14+$15}' /proc/$p/stat; done | tr '\n' ' '; }
a=$(tick); s0=$(awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8}' /proc/stat); sleep 60; b=$(tick); s1=$(awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8}' /proc/stat)
echo "fps=$1: $(logcat -d -s MirrorPresence | grep -E 'fps range|stats 30s' | tail -2 | sed 's/.*MirrorPresence: //' | tr '\n' '|')"
set -- $a; i=0; for x in $b; do i=$((i+1)); eval y=\${$i}; printf "%s " $(( (x - y) )); done; echo "ticks (presence camprov camserver sf) over 60 s; 100 ticks = 1 s of one core; all-cpu ticks $((s1-s0))"
