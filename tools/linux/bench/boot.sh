#!/usr/bin/env bash
# boot.sh <label>: adb reboot; host-side times to adb up / boot_completed / bootanim done; device uptime at those points; logs.
L=$1; R=${OUT:-.}; O=$R/boot-$L; mkdir -p $O
t0=$(date +%s.%N); adb reboot; sleep 3; adb wait-for-device; ta=$(date +%s.%N)
adb logcat -b all -v monotonic > $O/logcat.txt 2>/dev/null & LP=$!
until [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 0.5; done; tb=$(date +%s.%N)
ub=$(adb shell cut -d' ' -f1 /proc/uptime | tr -d '\r')
sleep 40; kill $LP; adb shell dmesg > $O/dmesg.txt; adb shell getprop > $O/props.txt
bf=$(grep -m1 -oE "Boot is finished \([0-9]+ ms\)" $O/logcat.txt)
an=$(grep -m1 "sf_stop_bootanim" $O/logcat.txt | awk '{print $1}')
printf "%s: reboot->adb %.1fs, reboot->boot_completed %.1fs | uptime at boot_completed %ss, bootanim stop at uptime %s | %s\n" "$L" "$(echo "$ta - $t0" | bc)" "$(echo "$tb - $t0" | bc)" "$ub" "$an" "$bf"
