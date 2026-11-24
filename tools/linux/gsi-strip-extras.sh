#!/usr/bin/env bash
# Strip GSI extras a wall panel doesn't need, to save RAM (measured on Infinity-X 4.2 / Android 17, see
# docs/android-version-comparison.md). Persistent apps keep running even after `pm disable-user`, so they have to go
# from the image. Each <dir>/<name>.apk is renamed to <name>.apk.off: PackageManager skips a package dir without an .apk,
# and the reverse rename restores it. Dirs that don't exist (other GSIs) are skipped. Run on an unmounted ext4 image.
# 2026-11-24: + QcRilAm (Qualcomm RIL helper), MtkInCallService (MediaTek) and SecureElement (no NFC/SE): persistent,
# started at every boot, useless on this Rockchip board without a modem.
# Usage: gsi-strip-extras.sh <system img> [extra dir ...]   (dirs relative to /system)
set -euo pipefail
IMG=${1:?system img}; shift
dfs()  { debugfs -R "$1" "$IMG" 2>/dev/null; }
DIRS="system_ext/priv-app/AxQuickLook system_ext/priv-app/AxSandbox system_ext/priv-app/AxThemeStore
 system_ext/priv-app/ColumbusService system_ext/priv-app/GameSpace system_ext/priv-app/LMOFreeform
 system_ext/priv-app/LMOFreeformSidebar system_ext/priv-app/ImsStack system_ext/priv-app/ImsMediaService
 system_ext/app/OmniJaws system_ext/priv-app/OmniStyle system_ext/priv-app/AppLocker system_ext/priv-app/FaceUnlock
 priv-app/RestlessAttention system_ext/app/BatteryStatsViewer app/EasterEgg
 app/QcRilAm priv-app/MtkInCallService app/SecureElement $*"
for d in $DIRS; do
  dir=/system/$d
  dfs "stat $dir" | grep -q Inode || continue
  f=$(dfs "ls $dir" | grep -oE '[^ ]+\.apk(\.off)?' | grep -v '\.off$' | head -1 || true)
  [ -n "$f" ] || { echo "  $dir: already stripped"; continue; }
  printf '%s\n' "cd $dir" "ln $f $f.off" "unlink $f" | debugfs -w -f - "$IMG" >/dev/null 2>&1
  dfs "stat $dir/$f.off" | grep -q Inode && ! dfs "stat $dir/$f" | grep -q Inode \
    && echo "  $dir/$f -> $f.off" || { echo "rename failed: $dir/$f"; exit 1; }
done
e2fsck -fn "$IMG" >/dev/null 2>&1 || { echo "e2fsck reports problems on $IMG"; exit 1; }
echo "strip done"
