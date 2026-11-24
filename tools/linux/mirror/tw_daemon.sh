#!/system/bin/sh
# tw_daemon v2: touch-to-wake for the SATS mirror (eGalax USB touch, Android GSI on the RK3399 Android 10 vendor).
# Android does not wake this panel on touch, so a touch DOWN on the sleeping screen sends KEYCODE_WAKEUP.
#
# Differences from device/etc/tw_daemon.sh (v1), see docs/wall-panel-power-wake.md section 4:
#  - Screen state comes from sysfs (backlight brightness, bl_power, DRM dpms), read with the shell's own `read`:
#    no `dumpsys power` (a binder dump of the whole power service) per touch.
#  - The touchscreen is only listened to while the screen is off. While it is on, the daemon polls sysfs once a
#    second and never sees the touch stream (no work during dashboard drags / 3D orbiting).
#  - Only a NEW contact wakes (BTN_TOUCH 1 or a new ABS_MT_TRACKING_ID). A finger lifting or still moving after the
#    screen went dark (e.g. the "switch mirror off" button) does not, and nothing is armed during a grace period
#    right after screen-off.
#  - The eGalax node is looked up by name every time listening starts, and again when getevent exits (USB reset /
#    re-enumeration gives a new /dev/input/eventN).
#  - At most one wake per TW_DEBOUNCE seconds; `cmd input keyevent` directly (no extra sh from /system/bin/input).
#  - Logs to logcat (tag tw_daemon) only at start, on device changes, on wakes and on failures (rate-limited).
#
# Usage: tw_daemon.sh            run (init service, user root, group input)
#        tw_daemon.sh probe      print the state indicators and the device it would use, then exit
# Tunables (environment or /data/local/tw_daemon.conf, sourced if present):
TW_NAME=${TW_NAME:-eGalax}        # substring of the input device name (/proc/bus/input/devices "N: Name=")
TW_DEV=${TW_DEV:-}                # force a node, e.g. /dev/input/event6 (skips the name lookup)
TW_GRACE=${TW_GRACE:-2}           # seconds after screen-off is first seen before a touch may wake (min. 1)
TW_DEBOUNCE=${TW_DEBOUNCE:-2}     # min. seconds between two wake key events
TW_POLL=${TW_POLL:-1}             # seconds between sysfs checks while the screen is on
TW_USE_DPMS=${TW_USE_DPMS:-1}     # 0 = ignore /sys/class/drm/*DSI*/dpms if it turns out to be wrong on this BSP
TW_LOG_WAKES=${TW_LOG_WAKES:-1}   # 0 = do not log every wake
CONF=/data/local/tw_daemon.conf
[ -r $CONF ] && . $CONF

BL=/sys/class/backlight/backlight
FIFO=/data/local/tmp/tw_daemon.fifo
TAG=tw_daemon

log_i() { log -t $TAG -p i "$*" 2>/dev/null; }
log_w() { log -t $TAG -p w "$*" 2>/dev/null; }

# --- screen state, fork-free -------------------------------------------------------------------------------
DPMS=""
for f in /sys/class/drm/card*-DSI-*/dpms; do [ -r "$f" ] && { DPMS=$f; break; }; done
[ "$TW_USE_DPMS" = 1 ] || DPMS=""

# returns 0 when the panel is dark. Any single indicator saying "off" counts: brightness 0 (what the lights HAL
# writes when Android is Asleep/Dozing), bl_power != 0 (backlight_disable() from the DRM panel), dpms != On.
screen_off() {
  v=""; read -r v < $BL/brightness 2>/dev/null
  [ "$v" = 0 ] && return 0
  v=""; read -r v < $BL/bl_power 2>/dev/null
  [ -n "$v" ] && [ "$v" != 0 ] && return 0
  if [ -n "$DPMS" ]; then
    v=""; read -r v < "$DPMS" 2>/dev/null
    [ -n "$v" ] && [ "$v" != On ] && return 0
  fi
  return 1
}

# --- find the touch node by name (fork-free parse of /proc/bus/input/devices) --------------------------------
find_dev() {
  if [ -n "$TW_DEV" ]; then [ -c "$TW_DEV" ] && { echo "$TW_DEV"; return 0; }; return 1; fi
  # one block per device: N: (name), H: (handlers, e.g. "mouse0 event6"), B: ABS= (only if it has absolute axes).
  # Take the first matching block with absolute axes (the touch interface); else the first matching one.
  match=0; ev=""; best=""; first=""
  while IFS= read -r line; do
    case $line in
      "N: Name="*) ev=""; case $line in *"$TW_NAME"*) match=1 ;; *) match=0 ;; esac ;;
      "H: Handlers="*)
        for h in ${line#H: Handlers=}; do case $h in event[0-9]*) ev=/dev/input/$h ;; esac; done
        [ $match = 1 ] && [ -n "$ev" ] && [ -z "$first" ] && first=$ev ;;
      "B: ABS="*) [ $match = 1 ] && [ -n "$ev" ] && { best=$ev; break; } ;;
      "") match=0; ev="" ;;
    esac
  done < /proc/bus/input/devices
  [ -z "$best" ] && best=$first
  [ -n "$best" ] && [ -c "$best" ] && { echo "$best"; return 0; }
  return 1
}

if [ "$1" = probe ]; then
  for f in brightness actual_brightness bl_power; do v=""; read -r v < $BL/$f 2>/dev/null; echo "$BL/$f = $v"; done
  if [ -n "$DPMS" ]; then v=""; read -r v < "$DPMS"; echo "$DPMS = $v"; else echo "no DSI dpms node (or TW_USE_DPMS=0)"; fi
  if screen_off; then echo "=> daemon thinks: OFF"; else echo "=> daemon thinks: ON"; fi
  dumpsys power | grep -m1 mWakefulness=
  echo "touch node: $(find_dev || echo none)"
  exit 0
fi

# --- main loop ------------------------------------------------------------------------------------------------
rm -f $FIFO; mkfifo -m 600 $FIFO || { log_w "mkfifo $FIFO failed"; exit 1; }
log_i "started (name=$TW_NAME grace=${TW_GRACE}s dpms=${DPMS:-none})"
cur_dev=""; last_wake=-100; last_err=-1000; gpid=""

stop_listener() {
  [ -n "$gpid" ] && kill $gpid 2>/dev/null; gpid=""
  exec 4<&- 2>/dev/null
}
trap 'stop_listener; rm -f $FIFO; exit 0' TERM INT

while :; do
  # 1) screen on: nothing to do but watch sysfs
  while ! screen_off; do sleep $TW_POLL; done
  off_since=$SECONDS

  # 2) screen off: (re)resolve the node and listen to it
  dev=$(find_dev)
  if [ -z "$dev" ]; then
    if [ $((SECONDS - last_err)) -ge 600 ]; then log_w "no input device matching '$TW_NAME'"; last_err=$SECONDS; fi
    sleep 5; continue
  fi
  [ "$dev" != "$cur_dev" ] && { log_i "touch device $dev"; cur_dev=$dev; }

  getevent "$dev" > $FIFO 2>/dev/null &
  gpid=$!
  exec 4< $FIFO
  woke=0
  # getevent with one device prints "TTTT CCCC VVVVVVVV" (hex), no device prefix. EOF = getevent exited
  # (device unplugged / USB reset), which drops us back to the top and re-resolves the node.
  while read -r t c v rest <&4; do
    case $t in */dev/input/*:) t=$c; c=$v; v=$rest ;; esac   # tolerate a "/dev/input/eventN:" prefix
    down=0
    case "$t $c $v" in
      "0001 014a 00000001") down=1 ;;                         # BTN_TOUCH pressed
      "0003 0039 ffffffff") ;;                                # ABS_MT_TRACKING_ID -1 = contact lifted
      "0003 0039 "*) down=1 ;;                                # new contact
    esac
    [ $down = 1 ] || continue
    now=$SECONDS
    [ $((now - off_since)) -lt $TW_GRACE ] && continue      # finger from the touch that put it to sleep
    [ $((now - last_wake)) -lt $TW_DEBOUNCE ] && continue
    if ! screen_off; then break; fi                          # woken by something else meanwhile: stop listening
    cmd input keyevent 224 > /dev/null 2>&1
    last_wake=$now; woke=1
    [ "$TW_LOG_WAKES" = 1 ] && log_i "wake on touch"
    break
  done
  stop_listener
  if [ $woke = 1 ]; then
    # give Android a moment; if it is still dark the next pass re-arms with the grace period
    sleep 1
    # (from full sleep the LT9211 bridge takes ~3 s to light the panel; from doze ~0.3 s)
    if screen_off; then sleep 3; screen_off && log_w "still dark 4 s after KEYCODE_WAKEUP"; fi
  elif screen_off; then
    # getevent ended while dark: device went away. Avoid a tight loop if it keeps failing.
    if [ $((SECONDS - last_err)) -ge 60 ]; then log_w "getevent on $dev ended, re-resolving"; last_err=$SECONDS; fi
    sleep 2
  fi
done
