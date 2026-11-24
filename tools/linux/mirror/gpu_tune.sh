#!/system/bin/sh
# SATS mirror: screen-aware Mali-T860 tuning (installed by gsi-mirror-extras.sh, started by zz_mirror.rc after boot).
# The GPU's devfreq floor sits at 200 MHz, and simple_ondemand kept it there for almost a whole 1080p scroll test
# (reports/a16-vs-a17-1080p-tuning.md). While the backlight is on, this raises the floor; while it is off, it drops back to
# the lowest step, so the presence app's camera work at night costs nothing extra.
#
# This script only sets debug.mirror.gpu.* properties; init writes them to sysfs (zz_mirror.rc), so it runs as shell.
# Live tuning over adb, no root needed (picked up within a second):
# Defaults (2026-11-24, measured with GPU composition at 1080p: 13 % -> 4 % janky): GPU floor 800 MHz + always_on,
# memory controller (DMC) floor 856 MHz, CPU boost on. All screen-on only; max clocks and thermal limits unchanged.
#   setprop debug.mirror.gpu.on_min_freq 400000000     GPU floor while the screen is on (200/300/400/600/800 MHz steps)
#   setprop debug.mirror.dmc.on_min_freq 666000000     DMC floor while the screen is on (328/416/666/856 MHz)
#   setprop debug.mirror.gpu.on_power_policy coarse_demand  Mali power policy while the screen is on (default always_on)
#   setprop debug.mirror.gpu.tune 0                     off: lowest floor + coarse_demand, as stock
# CPU (interactive governor, both clusters), screen on only; kernel values restored when off:
#   setprop debug.mirror.cpu.boost 0                    off (default on): jump to hispeed at 85 % load instead of 99 %, hold 80 ms
#   setprop debug.mirror.cpu.on_go_hispeed_load 90      / debug.mirror.cpu.on_min_sample_time 60000   to adjust
# Thermal limits stay in force (power_allocator throttles from 70 C, target 85 C); this never raises the max frequency.
# Doze blanking: with always-on display ("doze", first-boot block v7) the display stays powered while asleep, so a wake
# skips the ~3 s LT9211 bridge init (touch -> light 3.4 s -> 0.5 s). Android's lowest doze brightness is backlight 1
# (faintly visible); while Dozing this asks init to write 0 (debug.mirror.bl=0). Android writes the real level on wake.
#   setprop debug.mirror.doze_blank 0                   keep the dim doze backlight
# Doze timeout: after this long asleep the display is powered off completely (ambient display suppressed through
# `cmd power suppress-ambient-display`, no root needed), saving the doze power; the next wake then takes ~3.4 s again.
# Every wake starts the timer again, so a mirror in use wakes in 0.5 s and one left alone for a while goes fully off.
#   setprop persist.debug.mirror.doze_timeout 1800      seconds of fast-wake doze before full off (default 1800 = 30 min)
#   setprop persist.debug.mirror.doze_timeout 0         never power off (always fast wake)
# (persist.* survives reboots.)
# "Screen on" below means backlight > 1, so the doze level counts as off.
G=/sys/class/devfreq/ff9a0000.gpu
BL=/sys/class/backlight/backlight/brightness
LOW=$(tr ' ' '\n' < $G/available_frequencies | grep -E '^[0-9]+$' | sort -n | head -1)
LOW=${LOW:-200000000}
D=/sys/class/devfreq/dmc
DLOW=$(tr ' ' '\n' < $D/available_frequencies | grep -E '^[0-9]+$' | sort -n | head -1)
DHIGH=$(tr ' ' '\n' < $D/available_frequencies | grep -E '^[0-9]+$' | sort -n | tail -1)
C=/sys/devices/system/cpu/cpufreq
GHL0=$(cat $C/policy0/interactive/go_hispeed_load); MST0=$(cat $C/policy0/interactive/min_sample_time)
GHL4=$(cat $C/policy4/interactive/go_hispeed_load); MST4=$(cat $C/policy4/interactive/min_sample_time)
last=""; lastc=""; dz=""; sup=0
cmd power suppress-ambient-display mirror false >/dev/null 2>&1   # clean state if the service was restarted
while :; do
  b=$(cat $BL 2>/dev/null)
  if [ "${b:-0}" = 1 ] && [ "$(getprop debug.mirror.doze_blank)" != 0 ] && dumpsys power 2>/dev/null | grep -q 'mWakefulness=Dozing'; then
    setprop debug.mirror.bl 0; setprop debug.mirror.bl idle; b=0
  fi
  # doze timeout: count from when the screen went off (backlight <= 1), reset on every wake
  if [ "${b:-0}" -gt 1 ]; then
    dz=""
    if [ $sup = 1 ]; then cmd power suppress-ambient-display mirror false >/dev/null 2>&1; sup=0; fi
  else
    now=$(date +%s); [ -z "$dz" ] && dz=$now
    t=$(getprop persist.debug.mirror.doze_timeout); t=${t:-1800}
    if [ $sup = 0 ] && [ "$t" -gt 0 ] 2>/dev/null && [ $((now - dz)) -ge "$t" ]; then
      cmd power suppress-ambient-display mirror true >/dev/null 2>&1; sup=1
      log -t gpu_tune "doze timeout (${t} s): display powered off"
    fi
  fi
  if [ "$(getprop debug.mirror.gpu.tune)" != 0 ] && [ "${b:-0}" -gt 1 ]; then
    min=$(getprop debug.mirror.gpu.on_min_freq); min=${min:-800000000}
    pol=$(getprop debug.mirror.gpu.on_power_policy); pol=${pol:-always_on}
    dmin=$(getprop debug.mirror.dmc.on_min_freq); dmin=${dmin:-$DHIGH}
  else
    min=$LOW; pol=coarse_demand; dmin=$DLOW
  fi
  if [ "$min $pol $dmin" != "$last" ]; then
    setprop debug.mirror.gpu.min_freq "$min"
    setprop debug.mirror.gpu.power_policy "$pol"
    [ -n "$dmin" ] && setprop debug.mirror.dmc.min_freq "$dmin"
    last="$min $pol $dmin"
  fi
  if [ "$(getprop debug.mirror.cpu.boost)" != 0 ] && [ "${b:-0}" -gt 1 ]; then
    ghl=$(getprop debug.mirror.cpu.on_go_hispeed_load); ghl=${ghl:-85}
    mst=$(getprop debug.mirror.cpu.on_min_sample_time); mst=${mst:-80000}
    c="$ghl $mst $ghl $mst"
  else
    c="$GHL0 $MST0 $GHL4 $MST4"
  fi
  if [ "$c" != "$lastc" ]; then
    set -- $c
    setprop debug.mirror.cpu0.go_hispeed_load "$1"; setprop debug.mirror.cpu0.min_sample_time "$2"
    setprop debug.mirror.cpu4.go_hispeed_load "$3"; setprop debug.mirror.cpu4.min_sample_time "$4"
    lastc=$c
  fi
  sleep 1
done
