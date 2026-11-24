#!/usr/bin/env bash
# run.sh <label> <am extras...> : one CamTest run; prints the external camera HAL's RssAnon+VmSwap (kB) before/after and
# the CPU ticks (1/100 s) of HAL + cameraserver during the run. Appends to ./results.txt. Examples:
#   run.sh "jpeg 320" --es mode stream --ei n 300                 (fmt jpeg|yuv|priv, w/h, fps, thumb0 1 = no JPEG thumbnail)
#   run.sh "open/close" --es mode openclose --ei sessions 20     (modes: stream, single [--ei interval ms], session, openclose)
# Setup: adb install out/CamTest.apk; adb shell pm grant org.sats.mirror.camtest android.permission.CAMERA;
#        adb shell cmd media.camera set-uid-state org.sats.mirror.camtest active   (undo: reset-uid-state)
S=.
HAL=$(adb shell pidof android.hardware.camera.provider@2.4-external-service)
mem() { adb shell "grep -E 'RssAnon|VmSwap' /proc/$HAL/status" | awk '{s+=$2} END{print s}'; }
cpu() { adb shell "cat /proc/$HAL/stat /proc/$(adb shell pidof cameraserver)/stat" | awk '{s+=$14+$15} END{print s}'; }
lc() { adb logcat -d -v epoch -T "$E0.000" -s CamTest; }
label=$1; shift
while adb shell dumpsys activity services org.sats.mirror.camtest | grep -q "ServiceRecord"; do sleep 2; done
E0=$(adb shell date +%s); b=$(mem); u0=$(cpu); t0=$(date +%s)
adb shell am start-foreground-service -n org.sats.mirror.camtest/.T "$@" >/dev/null
for i in $(seq 1 1500); do lc | grep -q -E "(DONE|ERR)" && break; sleep 1; done
l=$(lc | grep -E "(DONE|ERR)" | tail -1 | sed 's/.*CamTest: //')
first=$(lc | grep "first image" | tail -1 | sed 's/.*first image //')
u1=$(cpu); sleep 3; a=$(mem); t1=$(date +%s)
echo "$(date +%T) pid=$HAL $label: before=$b after=$a delta=$((a-b)) kB t=$((t1-t0))s halcpu=$((u1-u0))ticks | $l | $first" | tee -a $S/results.txt
