#!/system/bin/sh
# Device-side (adb push to /data/local/tmp, run with sh). /dev/input/event6 = the eGalax touchscreen on this mirror (check /proc/bus/input/devices).
# wake.sh N: N x (sleep screen, inject a tap on the eGalax node, time touch -> wake request -> backlight on). Times = uptime s.
D=/dev/input/event6; BL=/sys/class/backlight/backlight/brightness; N=${1:-5}
up() { cut -d' ' -f1 /proc/uptime; }
tap() { sendevent $D 3 47 0; sendevent $D 3 57 100; sendevent $D 3 53 8000; sendevent $D 3 54 8000; sendevent $D 1 330 1; sendevent $D 3 0 8000; sendevent $D 3 1 8000; sendevent $D 0 0 0
        sendevent $D 3 57 -1; sendevent $D 1 330 0; sendevent $D 0 0 0; }
i=0; while [ $i -lt $N ]; do i=$((i+1))
  input keyevent SLEEP; sleep 8
  [ "$(cat $BL)" = 0 ] || { echo "run $i: backlight not off"; continue; }
  logcat -c; t0=$(up); tap
  while [ "$(cat $BL)" = 0 ]; do :; done; t2=$(up)
  sleep 1
  w=$(logcat -v monotonic -d | grep -m1 -E "PowerManagerService: Waking up" | awk '{print $1}')
  s=$(logcat -d | grep -m1 -oE "Screen on took [0-9]+ ms")
  echo "run $i: touch=$t0 wakereq=$w backlight=$t2 | touch->wake $(echo "$w $t0" | awk '{printf "%d", ($1-$2)*1000}') ms, touch->light $(echo "$t2 $t0" | awk '{printf "%d", ($1-$2)*1000}') ms ($s)"
done
