#!/system/bin/sh
# Device-side (adb push to /data/local/tmp, run with sh).
# soaklog.sh <secs> <file>: every 10 s: uptime, soc/gpu temp, cpu0/cpu4/gpu/dmc cur freq, cpu4/gpu max freq (throttle), cooling states, load
END=$(( $(cut -d. -f1 /proc/uptime) + $1 )); F=$2
echo "t,soc_mC,gpu_mC,cpu0,cpu4,cpu4max,gpu,gpumax,dmc,cool,load1,bl" > $F
while [ $(cut -d. -f1 /proc/uptime) -lt $END ]; do
  c=""; for d in /sys/class/thermal/cooling_device*; do c="$c$(cat $d/cur_state)/"; done
  echo "$(cut -d' ' -f1 /proc/uptime),$(cat /sys/class/thermal/thermal_zone0/temp),$(cat /sys/class/thermal/thermal_zone1/temp),$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq),$(cat /sys/devices/system/cpu/cpu4/cpufreq/scaling_cur_freq),$(cat /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq),$(cat /sys/class/devfreq/ff9a0000.gpu/cur_freq),$(cat /sys/class/devfreq/ff9a0000.gpu/max_freq),$(cat /sys/class/devfreq/dmc/cur_freq),$c,$(cut -d' ' -f1 /proc/loadavg),$(cat /sys/class/backlight/backlight/brightness)" >> $F
  sleep 10
done
