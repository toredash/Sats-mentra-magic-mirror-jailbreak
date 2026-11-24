#!/usr/bin/env bash
# Builds the camera-HAL leak bench (org.sats.mirror.camtest) -> tools/presence/bench/out/CamTest.apk. Same toolchain as
# ../build.sh (podman, SDK cache in ~/.cache/mirror-android-sdk). Key: ~/.android/camtest-debug.jks (outside git).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SDKCACHE=$HOME/.cache/mirror-android-sdk
KEY=$HOME/.android/camtest-debug.jks; mkdir -p "$HOME/.android" "$HERE/out"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cp -r "$HERE/AndroidManifest.xml" "$HERE/src" "$W/"
[ -f "$KEY" ] && cp "$KEY" "$W/camtest.jks"
cat > "$W/b.sh" <<'EOS'
set -euo pipefail
cd /w; SDK=/opt/sdk; BT=$SDK/build-tools/35.0.0; JAR=$SDK/platforms/android-35/android.jar
mkdir -p classes dex
javac --release 11 -encoding UTF-8 -classpath $JAR -d classes $(find src -name '*.java')
$BT/d8 --release --min-api 29 --lib $JAR --output dex $(find classes -name '*.class')
$BT/aapt2 link --manifest AndroidManifest.xml -I $JAR -o unsigned.apk
(cd dex && zip -q ../unsigned.apk classes.dex)
$BT/zipalign -f -p 4 unsigned.apk aligned.apk
[ -f camtest.jks ] || keytool -genkeypair -keystore camtest.jks -storepass android -keypass android -alias t -keyalg RSA -keysize 2048 -validity 10000 -dname CN=camtest >/dev/null 2>&1
$BT/apksigner sign --ks camtest.jks --ks-pass pass:android --ks-key-alias t --out out.apk aligned.apk
EOS
podman run --rm -v "$W:/w:Z" -v "$SDKCACHE:/opt/sdk:Z" docker.io/library/eclipse-temurin:17-jdk \
  bash -c 'command -v zip >/dev/null || { apt-get -qq update >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get -qq install -y zip >/dev/null; }; bash /w/b.sh'
cp "$W/out.apk" "$HERE/out/CamTest.apk"; cp -n "$W/camtest.jks" "$KEY" 2>/dev/null || true
echo "built $HERE/out/CamTest.apk"
