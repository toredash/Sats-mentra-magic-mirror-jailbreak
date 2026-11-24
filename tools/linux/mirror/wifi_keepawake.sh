#!/system/bin/sh
# wifi_keepawake: keep the mirror's Wi-Fi (AP6398S = BCM4359C0, bcmdhd 1.579.77.41.22) fully awake with the screen off,
# and rejoin when the AP drops it while the screen is dark. Port of device/data-local/net_watchdog.sh for the GSI image
# (init service, no adb handling). Background and measurements: docs/wall-panel-power-wake.md section 1.
#
# Layers, cheapest first (each one makes the next one have less to do):
#  1. Framework (once per boot): `cmd wifi force-hi-perf-mode enabled` -> WifiLockManager keeps chip power save off on
#     every connection, screen on or off (needs config_wifiLowLatencyLockDisableChipPowerSave=true, the AOSP default).
#     The RRO / fabricated overlay (config_wifiSuspendOptimizationsEnabled=false) stops Android sending SETSUSPENDMODE 1.
#  2. Driver (this loop): if `iwconfig wlan0` reports "Power Management:on", undo dhd's suspend settings and switch
#     802.11 power save off. Order matters: SETSUSPENDMODE 0 restores PM_FAST (2), so `iwconfig power off` must follow.
#  3. Link: ping the gateway; 3 misses in a row -> `svc wifi enable` + `wpa_cli reconnect` if the supplicant is idle
#     (Android does not rescan while the screen is off on this vendor; observed 35 min offline). Max 3 repairs / 30 min.
# It never wakes the screen and never disconnects a working link.
# Tunables in /data/local/wifi_keepawake.conf (sourced): INTERVAL, FORCE_HIPERF, LOG
INTERVAL=20                       # seconds between checks
FORCE_HIPERF=1                    # 0 = do not touch the framework lock mode
LOG=/data/local/wifi_keepawake.log
[ -r /data/local/wifi_keepawake.conf ] && . /data/local/wifi_keepawake.conf
IF=wlan0
WPA="/vendor/bin/wpa_cli -p /data/vendor/wifi/wpa/sockets -i $IF"
IWCONFIG=/vendor/bin/iwconfig
BL=/sys/class/backlight/backlight/brightness

log() {
  echo "$(date '+%m-%d %H:%M:%S') $*" >> $LOG
  if [ "$(wc -c < $LOG)" -gt 100000 ]; then tail -n 300 $LOG > $LOG.tmp && mv $LOG.tmp $LOG; fi
}
gateway() { ip route show table $IF 2>/dev/null | awk '/^default/ {print $3; exit}'; }
wifi_ok() { gw=$(gateway); [ -n "$gw" ] && ping -c 1 -W 2 "$gw" > /dev/null 2>&1; }
connected() { [ "$($WPA status 2>/dev/null | sed -n 's/^wpa_state=//p')" = COMPLETED ]; }

last_fix_log=0
keep_awake() {
  connected || return 0
  pm=$($IWCONFIG $IF 2>/dev/null | grep -o 'Power Management:[a-z]*')
  case $pm in
    *:off) return 0 ;;
    "") return 0 ;;          # iwconfig missing/failed: nothing we can check
  esac
  $WPA driver SETSUSPENDMODE 0 > /dev/null 2>&1   # clears dhd "extra suspend" (DTIM skip, packet filter, PM_MAX)
  $IWCONFIG $IF power off > /dev/null 2>&1        # WLC_SET_PM 0 (CAM)
  now=$(date +%s)
  if [ $((now - last_fix_log)) -ge 300 ]; then
    last_fix_log=$now
    s=on; read -r b < $BL 2>/dev/null; [ "$b" = 0 ] && s=off
    log "power save was on (screen $s), switched off: $($IWCONFIG $IF 2>/dev/null | grep -o 'Power Management:[a-z]*')"
  fi
}

hiperf() {
  [ "$FORCE_HIPERF" = 1 ] || return 0
  out=$(cmd wifi force-hi-perf-mode enabled 2>&1)
  [ "$out" != "$hiperf_last" ] && { hiperf_last=$out; log "force-hi-perf-mode enabled: ${out:-ok}"; }
}

router_wait() { t=0; while [ $t -lt $1 ]; do wifi_ok && return 0; sleep 3; t=$((t + 3)); done; return 1; }
wheals=0; wwin=$(date +%s)
wifi_heal() {
  now=$(date +%s)
  [ $((now - wwin)) -gt 1800 ] && { wwin=$now; wheals=0; }
  [ $wheals -ge 3 ] && { log "skip: 3 repairs in 30 min already"; return; }
  wheals=$((wheals + 1))
  st=$($WPA status 2>/dev/null | sed -n 's/^wpa_state=//p')
  log "no answer from the gateway (repair $wheals, supplicant $st)"
  svc wifi enable
  case "$st" in
    DISCONNECTED|INACTIVE|SCANNING|"") $WPA reconnect > /dev/null 2>&1; log "asked the supplicant to reconnect" ;;
  esac
  if router_wait 40; then hiperf; keep_awake; log "Wi-Fi is back"; else log "Wi-Fi is still down"; fi
}

n=0; while [ "$(getprop sys.boot_completed)" != 1 ] && [ $n -lt 120 ]; do sleep 2; n=$((n + 1)); done
sleep 20   # let the framework connect first
log "started (pid $$)"
hiperf
bad=0; tick=0; prev_bl=""
while :; do
  if wifi_ok; then bad=0; else bad=$((bad + 1)); [ $bad -ge 3 ] && { wifi_heal; bad=0; }; fi
  keep_awake
  tick=$((tick + 1))
  # the forced lock mode lives in system_server memory: re-assert every ~10 min (cheap, idempotent)
  [ $((tick % 30)) -eq 0 ] && hiperf
  # react within ~5 s to a screen-off (that is when Android re-enables power save)
  i=0
  while [ $i -lt $INTERVAL ]; do
    sleep 5; i=$((i + 5))
    b=""; read -r b < $BL 2>/dev/null
    if [ "$b" = 0 ] && [ "$prev_bl" != 0 ]; then prev_bl=0; sleep 2; keep_awake; fi
    [ "$b" != 0 ] && prev_bl=$b
  done
done
