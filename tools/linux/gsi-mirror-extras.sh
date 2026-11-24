#!/usr/bin/env bash
# SATS-mirror fixes on top of gsi-prep.sh (tested on LineageOS 23.2 / Android 16 Treble GSI over the stock Android 10 vendor).
# Everything goes into the GSI system image; the vendor partition is never written (vendor files are bind-mounted at boot).
#  1. Microphone: USB-input profile 16-bit/48 kHz in the GSI's own usb_audio_policy_configuration.xml (phh bind-mounts it over
#     the vendor file). Same fix as upstream docs/doorbell-camera-performance.md section 4.
#  2. Video: copy of the vendor media_codecs.xml WITHOUT the OMX.rk.video_decoder.* entries (the VP9 path IOMMU-faults the kernel),
#     bind-mounted at post-fs; /dev/mpp_service 0660 cameraserver:camera = the camera provider (webcam MJPEG, in group camera) + media.codec (primary gid camera; hardware H.264 encoder).
#  3. Camera stills at 2592x1944: upstream's one-instruction patch of camera.device@3.4-external-impl.so, bind-mounted
#     (only if the vendor library is exactly the one the patch was made for).
#  4. Touch-to-wake daemon (v2, tools/linux/mirror/tw_daemon.sh) + first-boot defaults (60 s screen timeout, no lock screen).
#  5. Hide hardware the mirror doesn't have: <unavailable-feature> for telephony, face biometrics and the light sensor/compass
#     that Rockchip's generic sensors HAL advertises but the board lacks (only an MPU6500 is fitted); disable ParanoidSense,
#     Dialer, Messaging and the SIM/NFC/carrier helper apps on first boot.
#  6. Lighter UI for a wall-mounted mirror on a Mali-T860: no window/transition animations, animators at 0.5x, no blur
#     (product build.prop + disable_window_blurs), no doze/AOD (an LCD has nothing to show while asleep).
#  7. phh switches in build.prop so phh-prop-handler.sh keeps skiaglthreaded and blur off (Treble GSIs only).
#  8. Wi-Fi fully awake with the screen off: fabricated overlays (first-boot block v3) + wifi_keepawake.sh service.
#  9. Wall-panel defaults (first-boot block v4): animations off, unneeded bundled apps disabled (its 720p is undone by v6).
# 10. RAM: strip persistent/unneeded GSI extras (Infinity-X apps etc.) with gsi-strip-extras.sh; MIRROR_STRIP=0 skips.
# 11. Graphics (first-boot block v5 + gpu_tune service): Boosted colours = GPU composition (the HWC 1.4 overlay path
#     flickers), made fast by GPU 800 MHz + DMC 856 MHz floors and a CPU boost while the screen is on.
# 12. Fast wake (first-boot block v7): always-on display keeps the panel powered while asleep; gpu_tune blanks its backlight.
#     After persist.debug.mirror.doze_timeout seconds asleep (default 1800) gpu_tune powers the display off (slow wake again).
# 14. Firefox/Fennec flicker fix on every boot (WebRender partial present off via GeckoView debug config).
# Usage: gsi-mirror-extras.sh <prepared system img> <vendor.img from the backup> <upstream repo dir>
set -euo pipefail
IMG=${1:?prepared system img}; VENDOR=${2:?vendor.img}; REPO=${3:?repo dir}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
dfs()  { debugfs -R "$1" "$IMG" 2>/dev/null; }
dfsw() { printf '%s\n' "$@" > "$W/cmds"; debugfs -w -f "$W/cmds" "$IMG" 2>&1 | grep -iE 'error|not found|exists' || true; }
dfs "ea_get -f $W/sysfile.lab /system/etc/init/logd.rc security.selinux" >/dev/null
put() {  # put <fs dir> <name> <local file> <mode>  (new or replaced file, label system_file)
  local dir=$1 name=$2 src=$3 mode=$4
  dfs "stat $dir/$name" | grep -q Inode && dfsw "cd $dir" "rm $name"
  dfsw "cd $dir" "write $src $name" "sif $name mode 0100$mode" "sif $name uid 0" "sif $name gid 0" \
       "ea_set -f $W/sysfile.lab $name security.selinux"
  cmp -s <(dfs "cat $dir/$name") "$src" || { echo "verify failed: $dir/$name"; exit 1; }
  echo "  $dir/$name ($mode)"
}
vget() { debugfs -R "dump $1 $2" "$VENDOR" 2>/dev/null; [[ -s $2 ]] || { echo "missing in vendor: $1"; exit 1; }; }

echo "== 1. microphone profile"
dfs "dump /system/etc/usb_audio_policy_configuration.xml $W/usb.xml"
python3 -I - "$W/usb.xml" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
prof = '            <profile name="" format="AUDIO_FORMAT_PCM_16_BIT" samplingRates="48000" channelMasks="AUDIO_CHANNEL_IN_MONO,AUDIO_CHANNEL_IN_STEREO"/>\n'
a = '<mixPort name="usb_device input" role="sink"/>'
b = '<devicePort tagName="USB Device In" type="AUDIO_DEVICE_IN_USB_DEVICE" role="source"/>'
assert t.count(a) == 1 and t.count(b) == 1, 'unexpected usb_audio_policy layout'
t = t.replace(a, a[:-2] + '>\n' + prof + '        </mixPort>')
t = t.replace(b, b[:-2] + '>\n' + prof + '        </devicePort>')
open(p, 'w').write(t)
PY
put /system/etc usb_audio_policy_configuration.xml "$W/usb.xml" 644

echo "== 2./3. vendor overrides in /system/etc/mirror"
dfs "stat /system/etc/mirror" | grep -q Inode || dfsw "cd /system/etc" "mkdir mirror" "sif mirror mode 040755" "sif mirror uid 0" "sif mirror gid 0" \
  "ea_set -f $W/sysfile.lab mirror security.selinux"
vget /etc/media_codecs.xml "$W/media_codecs.xml"
# MIRROR_HW_DECODERS: space-separated OMX.rk.video_decoder.<x> suffixes to KEEP (default "avc"; set "" to remove all). "avc" keeps the
# hardware H.264 decoder: Chromium/WebView refuses Android's software decoders for clear H.264, so without it
# WebView can't play H.264 at all. VP9 (the rkvdec IOMMU panic) stays removed either way.
MIRROR_HW_DECODERS=${MIRROR_HW_DECODERS-avc} python3 -I - "$W/media_codecs.xml" <<'PY'
import os, re, sys
p = sys.argv[1]; t = open(p).read()
keep = set(os.environ.get('MIRROR_HW_DECODERS', '').split())
assert 'vp9' not in keep, 'VP9 on rkvdec panics the kernel'
pat = r'[ \t]*<MediaCodec name="OMX\.rk\.video_decoder\.([^"]*)"[^>]*>.*?</MediaCodec>\s*\n'
n = len(re.findall(pat, t, flags=re.S))
t2 = re.sub(pat, lambda m: m.group(0) if m.group(1) in keep else '', t, flags=re.S)
removed = n - len(re.findall(pat, t2, flags=re.S))
assert n > 0 and 'OMX.rk.video_encoder.avc' in t2
open(p, 'w').write(t2)
print(f'  removed {removed} of {n} hardware video decoders (kept: {" ".join(sorted(keep)) or "none"}), kept OMX.rk.video_encoder.avc')
PY
put /system/etc/mirror media_codecs.xml "$W/media_codecs.xml" 644
CAM_OK=0
vget /lib/camera.device@3.4-external-impl.so "$W/ext.so"
if [ "$(sha256sum "$W/ext.so" | cut -d' ' -f1)" = 7f9709755376a60b64af35d41c96a361692919f5a0b47b4ce52f70b0d9c58efa ]; then
  python3 -I "$REPO/tools/patch_external_camera_hal.py" "$W/ext.so" "$W/ext-patched.so" | tail -1
  [ "$(sha256sum "$W/ext-patched.so" | cut -d' ' -f1)" = 5faf6b7d4080e8787c3fcc7b47a07bcf1926da1753968ba6a146d70c1d63fc42 ] && \
    put /system/etc/mirror ext-impl-patched.so "$W/ext-patched.so" 644 && CAM_OK=1
else echo "  camera HAL is not the known build: skipping the stills patch"; fi

echo "== 4. touch-to-wake + first-boot defaults"
# tw_daemon v2 (this repo, tools/linux/mirror): sysfs screen state, new-contact-only wakes, cmd input (2026-11-24: ~90 ms
# faster than upstream's v1 per touch on the device). Upstream's device/etc/tw_daemon.sh is v1.
put /system/etc/mirror tw_daemon.sh "$REPO/tools/linux/mirror/tw_daemon.sh" 755
cat > "$W/mirror_setup.sh" <<'EOF'
#!/system/bin/sh
# SATS mirror: once per boot after boot_completed. First boot only: mirror defaults and hiding apps for hardware it lacks.
F=/data/local/.mirror_defaults_done
if [ ! -e $F ]; then
  settings put system screen_off_timeout 60000
  settings put global stay_on_while_plugged_in 0
  cmd lock_settings set-disabled true >/dev/null 2>&1
  for p in co.aospa.sense com.android.dialer com.android.messaging; do pm disable-user --user 0 $p >/dev/null 2>&1; done
  touch $F
fi
# v2 (2026-11-21): lighter UI + more hidden apps. Separate flag so it also runs on installs that already did v1.
F2=/data/local/.mirror_defaults_v2_done
if [ ! -e $F2 ]; then
  settings put global window_animation_scale 0
  settings put global transition_animation_scale 0
  settings put global animator_duration_scale 0.5
  settings put global disable_window_blurs 1
  settings put secure doze_enabled 0
  settings put secure doze_always_on 0
  settings put system screen_brightness_mode 0
  for p in com.android.stk com.android.cellbroadcastreceiver com.android.emergency com.android.simappdialog \
           com.android.imsserviceentitlement com.google.android.iwlan me.phh.qcrilam com.android.ons com.android.telephony.qns \
           org.lineageos.mediatek.incallservice com.android.carrierdefaultapp com.android.calllogbackup com.android.apps.tag com.android.se \
           org.lineageos.aperture; do
    pm disable-user --user 0 $p >/dev/null 2>&1
  done
  touch $F2
fi
# v3 (2026-11-22): Wi-Fi stays fully awake with the screen off (docs/wall-panel-power-wake.md section 1), and phh's
# switches for the render engine/blur (step 7) also on installs whose /data already stores the old persist values.
F3=/data/local/.mirror_defaults_v3_done
if [ ! -e $F3 ]; then
  setprop persist.sys.phh.sf.renderengine.backend skiaglthreaded
  setprop persist.sys.phh.sf.background_blur disabled
  # Fabricated overlays (root only) live in /data/resource-cache and survive reboots; the Wi-Fi service reads them on
  # its next start, i.e. from the second boot on. wifi_keepawake covers the first boot.
  cmd overlay fabricate --target com.android.wifi.resources --target-name WifiCustomization --name MirrorWifiSusp \
      com.android.wifi.resources:bool/config_wifiSuspendOptimizationsEnabled 0x12 0x0 >/dev/null 2>&1
  cmd overlay fabricate --target com.android.wifi.resources --target-name WifiCustomization --name MirrorWifiPno \
      com.android.wifi.resources:bool/config_wifiSwPnoEnabled 0x12 0xffffffff >/dev/null 2>&1
  cmd overlay enable --user 0 com.android.shell:MirrorWifiSusp >/dev/null 2>&1
  cmd overlay enable --user 0 com.android.shell:MirrorWifiPno >/dev/null 2>&1
  settings put global wifi_scan_always_enabled 0
  touch $F3
fi
# v4 (2026-11-22): wall-panel defaults. 720p rendering (owner's choice: no HD content; roughly halves UI jank on the
# Mali-T860 and shrinks the framebuffers), all animations off, and apps a wall panel doesn't need disabled for user 0
# (undo any with `pm enable <pkg>`; names missing on a given GSI are simply skipped). DocumentsUI is left on (file picker).
F4=/data/local/.mirror_defaults_v4_done
if [ ! -e $F4 ]; then
  wm size 720x1280
  wm density 213
  settings put global animator_duration_scale 0
  for p in com.stevesoltys.seedvault org.calyxos.backup.contacts com.android.cellbroadcastreceiver.module \
           org.lineageos.etar org.lineageos.jelly org.lineageos.recorder org.lineageos.twelve org.lineageos.glimpse \
           com.android.gallery3d com.android.calculator2 com.android.healthconnect.controller com.android.devicediagnostics \
           com.android.printspooler com.android.printservice.recommendation com.android.wallpaper.livepicker \
           org.lineageos.audiofx com.google.android.apps.googlecamera.fishfood; do
    pm disable-user --user 0 $p >/dev/null 2>&1
  done
  touch $F4
fi
# v5 (2026-11-24): Boosted colour mode (1), set explicitly. Natural (0) is smoother (layers go to the VOP's overlay planes
# instead of GPU composition), but the vendor HWC 1.4 overlay path made icons flicker while scrolling in Firefox, so we
# keep GPU composition and make it fast with gpu_tune (GPU/DMC floors + CPU boost while the screen is on).
# Try Natural: settings put system display_color_mode 0.
F5=/data/local/.mirror_defaults_v5_done
if [ ! -e $F5 ]; then
  settings put system display_color_mode 1
  touch $F5
fi
# v6 (2026-11-23): back to native 1080p. With Natural colours (v5) and the GPU tuning (gpu_tune) the owner found 1080p
# "very smooth" in real use, so v4's 720p is undone. Back to 720p: wm size 720x1280; wm density 213.
F6=/data/local/.mirror_defaults_v6_done
if [ ! -e $F6 ]; then
  wm size reset
  wm density reset
  touch $F6
fi
# v7 (2026-11-24): always-on display ("doze") keeps the display powered while asleep: touch/presence wake 3.4 s -> 0.5 s.
# gpu_tune blanks the doze backlight (1 -> 0). Undo: settings put secure doze_always_on 0; settings put secure doze_enabled 0.
F7=/data/local/.mirror_defaults_v7_done
if [ ! -e $F7 ]; then
  settings put secure doze_enabled 1
  settings put secure doze_always_on 1
  touch $F7
fi
# Every boot: manual brightness. There is no light sensor, so auto-brightness drops to the minimum (backlight 1);
# something (probably the Mentra launcher) had switched it back on.
settings put system screen_brightness_mode 0
# Every boot: Firefox/Fennec flicker fix. WebRender's partial present (redraw only changed rects, EGL buffer age) gives
# blank/garbled half-frames on the Mali-T860 wherever a video or GIF plays. GeckoView reads prefs from
# /data/local/tmp/<package>-geckoview-config.yaml when the app is the debug app (allowed: ro.debuggable=1). Only one
# debug app at a time, so the first installed package wins.
# Opt out: touch /data/local/.mirror_no_gecko_fix
if [ ! -e /data/local/.mirror_no_gecko_fix ]; then
  for P in org.mozilla.fennec_fdroid org.mozilla.firefox org.mozilla.fenix org.ironfoxoss.ironfox; do
    pm path $P >/dev/null 2>&1 || continue
    printf 'prefs:\n  gfx.webrender.max-partial-present-rects: 0\n  gfx.webrender.allow-partial-present-buffer-age: false\n' \
      > /data/local/tmp/$P-geckoview-config.yaml
    chmod 644 /data/local/tmp/$P-geckoview-config.yaml
    am set-debug-app --persistent $P
    break
  done
fi
EOF
put /system/etc/mirror mirror_setup.sh "$W/mirror_setup.sh" 755
put /system/etc/mirror wifi_keepawake.sh "$REPO/tools/linux/mirror/wifi_keepawake.sh" 755
put /system/etc/mirror gpu_tune.sh "$REPO/tools/linux/mirror/gpu_tune.sh" 755

echo "== 5. features the mirror does not have"
cat > "$W/feat.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<!-- SATS mirror: no modem and no face-unlock camera; stop apps and settings from offering them -->
<permissions>
    <unavailable-feature name="android.hardware.telephony" />
    <unavailable-feature name="android.hardware.telephony.calling" />
    <unavailable-feature name="android.hardware.telephony.data" />
    <unavailable-feature name="android.hardware.telephony.gsm" />
    <unavailable-feature name="android.hardware.telephony.cdma" />
    <unavailable-feature name="android.hardware.telephony.ims" />
    <unavailable-feature name="android.hardware.telephony.messaging" />
    <unavailable-feature name="android.hardware.telephony.radio.access" />
    <unavailable-feature name="android.hardware.telephony.subscription" />
    <unavailable-feature name="android.hardware.biometrics.face" />
    <!-- advertised by the generic Rockchip sensors HAL, not fitted on this board -->
    <unavailable-feature name="android.hardware.sensor.light" />
    <unavailable-feature name="android.hardware.sensor.compass" />
</permissions>
EOF
put /system/etc/permissions zz-sats-mirror-unavailable.xml "$W/feat.xml" 644

echo "== 6. no blur (product build.prop is loaded last, so the change has to be made there)"
PP=/system/product/etc/build.prop
dfs "dump $PP $W/product.prop"
if grep -q '^ro.surface_flinger.supports_background_blur=1' "$W/product.prop"; then
  sed -i -e 's/^ro.surface_flinger.supports_background_blur=1/ro.surface_flinger.supports_background_blur=0/' \
         -e 's/^ro.sf.blurs_are_expensive=0/ro.sf.blurs_are_expensive=1/' "$W/product.prop"
  put /system/product/etc build.prop "$W/product.prop" 644
else echo "  no blur property in $PP: skipped"; fi

echo "== 13. boot: shorter boot animation (64-bit-only zygote only with MIRROR_ZYGOTE64=1, breaks boot)"
# Boot animation (Infinity-X): part0 once, part1 looped with "c" (each loop plays to the end before boot can finish),
# part2 = 211-frame exit animation played AFTER boot completes; at 1080x1080 on the Mali it took ~5 s before the
# home screen appeared. Make part1 interruptible ("p") and drop part2.
if dfs "stat /system/media/bootanimation.zip" | grep -q Inode; then
  dfs "dump /system/media/bootanimation.zip $W/ba.zip"
  python3 -I - "$W/ba.zip" "$W/ba2.zip" <<'PY2'
import sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
zi = zipfile.ZipFile(src); desc = [l for l in zi.read('desc.txt').decode().splitlines() if l.strip()]
out, looped = [desc[0]], False
for l in desc[1:]:
    f = l.split()
    if looped and f[0] == 'c':                       # exit animation after the looped part: drop
        continue
    if len(f) >= 4 and f[1] == '0':                  # count 0 = loop until boot completes: make it interruptible
        f[0] = 'p'; looped = True
    out.append(' '.join(f))
zo = zipfile.ZipFile(dst, 'w', zipfile.ZIP_STORED)
for it in zi.infolist():
    data = zi.read(it.filename)
    if it.filename == 'desc.txt': data = ('\n'.join(out) + '\n').encode()
    n = zipfile.ZipInfo(it.filename, it.date_time); n.compress_type = zipfile.ZIP_STORED; n.external_attr = it.external_attr
    zo.writestr(n, data)
zo.close(); print('  bootanimation desc.txt: ' + ' | '.join(out))
PY2
  put /system/media bootanimation.zip "$W/ba2.zip" 644
else echo "  no /system/media/bootanimation.zip: skipped"; fi
# 64-bit-only zygote: OFF by default (MIRROR_ZYGOTE64=1 to try). Tested 2026-11-24: Android 17 does NOT boot. The system
# WebView package is registered with a 32-bit primary ABI (Chromium's memory layout on 64-bit devices), so
# WebViewUpdateService starts its zygote from the 32-bit zygote -> NullPointerException in system_server
# (ChildZygoteProcess.getZygoteProcessAsManaged) -> boot loop. It would have saved ~80 MB RAM and ~2 s of boot.
if [ "${MIRROR_ZYGOTE64-0}" = 1 ]; then
  dfs "dump /system/product/etc/build.prop $W/product.prop"
  sed -i -e '/^ro.zygote=/d' -e '/^ro.product.cpu.abilist/d' -e '/^ro.product.product.cpu.abilist/d' -e '/^# SATS mirror: 64-bit only/d' "$W/product.prop"
  printf '%s\n' '# SATS mirror: 64-bit only (gsi-mirror-extras.sh step 13)' 'ro.zygote=zygote64' \
    'ro.product.cpu.abilist=arm64-v8a' 'ro.product.cpu.abilist32=' 'ro.product.cpu.abilist64=arm64-v8a' \
    'ro.product.product.cpu.abilist=arm64-v8a' 'ro.product.product.cpu.abilist32=' 'ro.product.product.cpu.abilist64=arm64-v8a' >> "$W/product.prop"
  put /system/product/etc build.prop "$W/product.prop" 644
fi

echo "== 7. phh/TrebleDroid switches (else phh-prop-handler.sh undoes our render engine and blur settings)"
# On Treble GSIs (A16 LOS, A17 Infinity-X) phh-prop-handler.sh runs on persist.sys.phh.sf.* at boot:
#  - renderengine.backend "" -> resetprop --delete debug.renderengine.backend (drops skiaglthreaded from gsi-prep)
#  - background_blur "kawase" (Infinity-X default) -> supports_background_blur=1, disable_window_blurs=0
# A persist value already stored in /data/property wins over build.prop; set it with adb setprop on existing installs.
if dfs "cat /system/bin/phh-prop-handler.sh" | grep -q 'persist.sys.phh.sf.renderengine.backend'; then
  dfs "dump /system/build.prop $W/build.prop"
  dfs "ea_get -f $W/bp.lab /system/build.prop security.selinux" >/dev/null
  BPMODE=$(dfs "stat /system/build.prop" | sed -n 's/.*Mode: *\([0-7]*\).*/\1/p' | head -1)
  sed -i -e '/^persist.sys.phh.sf.renderengine.backend=/d' -e '/^persist.sys.phh.sf.background_blur=/d' "$W/build.prop"
  printf '%s\n' '# SATS mirror: keep skiaglthreaded and no blur (phh-prop-handler.sh)' \
    'persist.sys.phh.sf.renderengine.backend=skiaglthreaded' 'persist.sys.phh.sf.background_blur=disabled' >> "$W/build.prop"
  dfsw "cd /system" "rm build.prop" "write $W/build.prop build.prop" "sif build.prop mode $(printf '0%o' $((8#100000 | 8#$BPMODE)))" \
       "sif build.prop uid 0" "sif build.prop gid 0" "ea_set -f $W/bp.lab build.prop security.selinux"
  cmp -s <(dfs "cat /system/build.prop") "$W/build.prop" || { echo "verify failed: /system/build.prop"; exit 1; }
  echo "  /system/build.prop: phh renderengine.backend=skiaglthreaded, background_blur=disabled"
else echo "  no phh-prop-handler.sh: skipped"; fi

echo "== init rc"
{
cat <<'EOF'
# SATS mirror extras (gsi-mirror-extras.sh). Parsed after zz_dbg.rc, so its "on boot" wins.
on post-fs
    mount none /system/etc/mirror/media_codecs.xml /vendor/etc/media_codecs.xml bind
EOF
[ $CAM_OK = 1 ] && echo '    mount none /system/etc/mirror/ext-impl-patched.so /vendor/lib/camera.device@3.4-external-impl.so bind'
cat <<'EOF'

on boot
    chown cameraserver camera /dev/mpp_service
    chmod 0660 /dev/mpp_service

on property:sys.boot_completed=1
    start mirror_setup
    start tw_daemon
    start wifi_keepawake
    start gpu_tune

# GPU knobs (step 11). Init does the sysfs writes, so they can be set live from adb as debug.* props without root.
# gpu_tune sets min_freq/power_policy by screen state; the others are manual (unset = kernel default).
on property:debug.mirror.gpu.min_freq=*
    write /sys/class/devfreq/ff9a0000.gpu/min_freq ${debug.mirror.gpu.min_freq}
on property:debug.mirror.gpu.power_policy=*
    write /sys/devices/platform/ff9a0000.gpu/power_policy ${debug.mirror.gpu.power_policy}
on property:debug.mirror.gpu.governor=*
    write /sys/class/devfreq/ff9a0000.gpu/governor ${debug.mirror.gpu.governor}
on property:debug.mirror.gpu.polling_interval=*
    write /sys/class/devfreq/ff9a0000.gpu/polling_interval ${debug.mirror.gpu.polling_interval}
on property:debug.mirror.gpu.dvfs_period=*
    write /sys/devices/platform/ff9a0000.gpu/dvfs_period ${debug.mirror.gpu.dvfs_period}
on property:debug.mirror.bl=0
    write /sys/class/backlight/backlight/brightness 0
on property:debug.mirror.dmc.min_freq=*
    write /sys/class/devfreq/dmc/min_freq ${debug.mirror.dmc.min_freq}
# CPU knobs (interactive governor, policy0 = A53 x4, policy4 = A72 x2); gpu_tune sets go_hispeed_load/min_sample_time
# while the screen is on if debug.mirror.cpu.boost=1, the rest are manual.
on property:debug.mirror.cpu0.go_hispeed_load=*
    write /sys/devices/system/cpu/cpufreq/policy0/interactive/go_hispeed_load ${debug.mirror.cpu0.go_hispeed_load}
on property:debug.mirror.cpu0.min_sample_time=*
    write /sys/devices/system/cpu/cpufreq/policy0/interactive/min_sample_time ${debug.mirror.cpu0.min_sample_time}
on property:debug.mirror.cpu0.hispeed_freq=*
    write /sys/devices/system/cpu/cpufreq/policy0/interactive/hispeed_freq ${debug.mirror.cpu0.hispeed_freq}
on property:debug.mirror.cpu0.above_hispeed_delay=*
    write /sys/devices/system/cpu/cpufreq/policy0/interactive/above_hispeed_delay ${debug.mirror.cpu0.above_hispeed_delay}
on property:debug.mirror.cpu0.min_freq=*
    write /sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq ${debug.mirror.cpu0.min_freq}
on property:debug.mirror.cpu4.go_hispeed_load=*
    write /sys/devices/system/cpu/cpufreq/policy4/interactive/go_hispeed_load ${debug.mirror.cpu4.go_hispeed_load}
on property:debug.mirror.cpu4.min_sample_time=*
    write /sys/devices/system/cpu/cpufreq/policy4/interactive/min_sample_time ${debug.mirror.cpu4.min_sample_time}
on property:debug.mirror.cpu4.hispeed_freq=*
    write /sys/devices/system/cpu/cpufreq/policy4/interactive/hispeed_freq ${debug.mirror.cpu4.hispeed_freq}
on property:debug.mirror.cpu4.above_hispeed_delay=*
    write /sys/devices/system/cpu/cpufreq/policy4/interactive/above_hispeed_delay ${debug.mirror.cpu4.above_hispeed_delay}
on property:debug.mirror.cpu4.min_freq=*
    write /sys/devices/system/cpu/cpufreq/policy4/scaling_min_freq ${debug.mirror.cpu4.min_freq}

service mirror_setup /system/bin/sh /system/etc/mirror/mirror_setup.sh
    user root
    group root system shell
    seclabel u:r:shell:s0
    oneshot
    disabled

service tw_daemon /system/bin/sh /system/etc/mirror/tw_daemon.sh
    user root
    group root input shell
    seclabel u:r:shell:s0
    disabled

# Wi-Fi keep-awake + rejoin watchdog (tools/linux/mirror/wifi_keepawake.sh); log in /data/local/wifi_keepawake.log
service wifi_keepawake /system/bin/sh /system/etc/mirror/wifi_keepawake.sh
    user root
    group root system shell wifi inet net_admin net_raw
    seclabel u:r:shell:s0
    disabled

# Screen-aware GPU floor + optional CPU boost (tools/linux/mirror/gpu_tune.sh); only sets debug.mirror.* props
service gpu_tune /system/bin/sh /system/etc/mirror/gpu_tune.sh
    user shell
    group shell
    seclabel u:r:shell:s0
    disabled
EOF
} > "$W/zz_mirror.rc"
put /system/etc/init zz_mirror.rc "$W/zz_mirror.rc" 644
if [ "${MIRROR_STRIP-1}" = 1 ]; then echo "== 10. strip unneeded GSI extras (MIRROR_STRIP=0 to keep)"; "$REPO/tools/linux/gsi-strip-extras.sh" "$IMG"; fi
e2fsck -fn "$IMG" | tail -1
echo "EXTRAS DONE"
