#!/usr/bin/env bash
# Builds MirrorWifiOverlay.apk: a static RRO for the Wi-Fi mainline module's resources (com.android.wifi.resources),
# for /system/product/overlay in the GSI image. No Android tree and no Android Studio: aapt2 + apksigner from the
# Android SDK command-line tools inside a throwaway podman container. Not yet run on the mirror.
#
#   config_wifiSuspendOptimizationsEnabled = false  Android stops sending SETSUSPENDMODE 1 at screen-off
#                                                   (dhd then keeps DTIM-1, no packet filter, no PM_MAX)
#   config_wifiSwPnoEnabled               = true    software PNO: rescan while disconnected with the screen off
#                                                   (the vendor's hardware PNO did not bring the mirror back)
#   config_wifiLowLatencyLockDisableChipPowerSave = true   (AOSP default; set explicitly so force-hi-perf-mode works)
# All three are in the module's <overlayable name="WifiCustomization"> with policy odm|product|system|vendor
# (android16-release ServiceWifiResources/res/values/overlayable.xml), and /system/product/overlay fulfils "product".
#
# Usage: build-wifi-rro.sh <out dir>    -> <out dir>/MirrorWifiOverlay.apk (+ the signing key, keep it for rebuilds)
# Install into a prepared image (gsi-mirror-extras.sh style):
#   put /system/product/overlay MirrorWifiOverlay.apk <out>/MirrorWifiOverlay.apk 644
# Check on the device after boot:
#   cmd overlay list com.android.wifi.resources          -> [x] org.sats.mirror.wifi.overlay
#   dumpsys wifi | grep -i mSuspendOptimizationsEnabled  -> false
set -euo pipefail
OUT=$(realpath "${1:?out dir}"); mkdir -p "$OUT"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
TARGET=com.android.wifi.resources      # AOSP/LineageOS name; Google-built modules use com.google.android.wifi.resources
mkdir -p "$W/res/values"
cat > "$W/AndroidManifest.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.sats.mirror.wifi.overlay">
    <application android:hasCode="false" />
    <overlay android:targetPackage="$TARGET" android:targetName="WifiCustomization"
             android:isStatic="true" android:priority="900" />
</manifest>
EOF
cat > "$W/res/values/config.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <bool name="config_wifiSuspendOptimizationsEnabled">false</bool>
    <bool name="config_wifiSwPnoEnabled">true</bool>
    <bool name="config_wifiLowLatencyLockDisableChipPowerSave">true</bool>
</resources>
EOF
[ -f "$OUT/mirror-rro.jks" ] && cp "$OUT/mirror-rro.jks" "$W/"
cat > "$W/build.sh" <<'EOF'
set -euo pipefail
cd /w
SDK=/opt/sdk
curl -fsSLo /tmp/clt.zip https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
mkdir -p $SDK/cmdline-tools && unzip -q /tmp/clt.zip -d $SDK/cmdline-tools && mv $SDK/cmdline-tools/cmdline-tools $SDK/cmdline-tools/latest
(yes || true) | $SDK/cmdline-tools/latest/bin/sdkmanager --sdk_root=$SDK "build-tools;35.0.0" "platforms;android-35" > /dev/null
BT=$SDK/build-tools/35.0.0
$BT/aapt2 compile --dir res -o res.zip
$BT/aapt2 link --manifest AndroidManifest.xml -I $SDK/platforms/android-35/android.jar -o unsigned.apk res.zip
$BT/zipalign -f -p 4 unsigned.apk aligned.apk
[ -f mirror-rro.jks ] || keytool -genkeypair -keystore mirror-rro.jks -storepass mirrorrro -keypass mirrorrro \
  -alias rro -keyalg RSA -keysize 2048 -validity 10000 -dname CN=sats-mirror-rro > /dev/null 2>&1
$BT/apksigner sign --ks mirror-rro.jks --ks-pass pass:mirrorrro --ks-key-alias rro --out MirrorWifiOverlay.apk aligned.apk
$BT/aapt2 dump resources MirrorWifiOverlay.apk | grep -E 'bool/|overlay' || true
EOF
podman run --rm -v "$W:/w:Z" docker.io/library/eclipse-temurin:17-jdk bash -c 'apt-get -qq update >/dev/null && apt-get -qq install -y unzip curl >/dev/null && bash /w/build.sh'
cp "$W/MirrorWifiOverlay.apk" "$W/mirror-rro.jks" "$OUT/"
echo "built $OUT/MirrorWifiOverlay.apk"
