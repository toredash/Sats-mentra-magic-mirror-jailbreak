#!/usr/bin/env bash
# Builds MirrorPresence.apk (org.sats.mirror.presence) without Android Studio: javac + d8 + aapt2 + zipalign +
# apksigner from the Android SDK command-line tools inside a throwaway podman container (eclipse-temurin:17-jdk).
#
# Usage: tools/presence/build.sh [out dir]        -> <out dir>/MirrorPresence.apk   (default: tools/presence/out)
#
# The SDK (build-tools 35, platform android-35) is cached in ~/.cache/mirror-android-sdk so rebuilds are quick.
# The debug signing key lives in ~/.android/mirror-presence-debug.jks (created on first build, outside git).
# Keep it: `adb install -r` of an update only works when the APK is signed with the same key.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(realpath -m "${1:-$HERE/out}"); mkdir -p "$OUT"
SDKCACHE=${SDKCACHE:-$HOME/.cache/mirror-android-sdk}; mkdir -p "$SDKCACHE"
KEYDIR=$HOME/.android; mkdir -p "$KEYDIR"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cp -r "$HERE/AndroidManifest.xml" "$HERE/src" "$W/"
[ -f "$KEYDIR/mirror-presence-debug.jks" ] && cp "$KEYDIR/mirror-presence-debug.jks" "$W/"
cat > "$W/build.sh" <<'EOF'
set -euo pipefail
cd /w
SDK=/opt/sdk
if [ ! -x $SDK/build-tools/35.0.0/d8 ] || [ ! -f $SDK/platforms/android-35/android.jar ]; then
  curl -fsSLo /tmp/clt.zip https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
  rm -rf $SDK/cmdline-tools; mkdir -p $SDK/cmdline-tools
  unzip -q /tmp/clt.zip -d $SDK/cmdline-tools && mv $SDK/cmdline-tools/cmdline-tools $SDK/cmdline-tools/latest
  (yes || true) | $SDK/cmdline-tools/latest/bin/sdkmanager --sdk_root=$SDK "build-tools;35.0.0" "platforms;android-35" > /dev/null
fi
BT=$SDK/build-tools/35.0.0
JAR=$SDK/platforms/android-35/android.jar
mkdir -p classes dex
javac --release 11 -encoding UTF-8 -classpath $JAR -d classes $(find src -name '*.java')
$BT/d8 --release --min-api 29 --lib $JAR --output dex $(find classes -name '*.class')
$BT/aapt2 link --manifest AndroidManifest.xml -I $JAR --min-sdk-version 29 --target-sdk-version 35 -o unsigned.apk
(cd dex && zip -q ../unsigned.apk classes.dex)
$BT/zipalign -f -p 4 unsigned.apk aligned.apk
[ -f mirror-presence-debug.jks ] || keytool -genkeypair -keystore mirror-presence-debug.jks -storepass android \
  -keypass android -alias presence -keyalg RSA -keysize 2048 -validity 10000 -dname CN=sats-mirror-presence > /dev/null 2>&1
$BT/apksigner sign --ks mirror-presence-debug.jks --ks-pass pass:android --ks-key-alias presence --out MirrorPresence.apk aligned.apk
$BT/apksigner verify MirrorPresence.apk
EOF
podman run --rm -v "$W:/w:Z" -v "$SDKCACHE:/opt/sdk:Z" docker.io/library/eclipse-temurin:17-jdk \
  bash -c 'command -v unzip >/dev/null && command -v zip >/dev/null || { apt-get -qq update >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y unzip zip curl >/dev/null; }; bash /w/build.sh'
cp "$W/MirrorPresence.apk" "$OUT/"
cp -n "$W/mirror-presence-debug.jks" "$KEYDIR/" 2>/dev/null || true
echo "built $OUT/MirrorPresence.apk ($(stat -c %s "$OUT/MirrorPresence.apk") bytes)"
