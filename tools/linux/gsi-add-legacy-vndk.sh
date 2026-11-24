#!/usr/bin/env bash
# EXPERIMENT: give a newer GSI (16/17) what an Android 10 vendor needs but Google dropped:
#   - the VNDK v29 apex (com.android.vndk.v29.apex) and
#   - the framework compatibility matrix for FCM level 4 (compatibility_matrix.4.xml)
# both copied from the Android 13 GSI, with their SELinux labels, mode and owner.
# Run AFTER gsi-prep.sh on the newer image.  Usage: gsi-add-legacy-vndk.sh <a13 system.img> <target prepared img>
set -euo pipefail
SRC=${1:?a13 system.img}; DST=${2:?target img}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
copy() {  # copy <path in SRC> <dir in DST>
  local p=$1 dir=$2 name=${1##*/} mode
  debugfs -R "dump $p $W/$name" "$SRC" 2>/dev/null
  debugfs -R "ea_get -f $W/$name.lab $p security.selinux" "$SRC" >/dev/null 2>&1
  mode=$(debugfs -R "stat $p" "$SRC" 2>/dev/null | sed -n 's/.*Mode: *\([0-7]*\).*/\1/p' | head -1)
  mode=$(printf '0%o' $((8#100000 | 8#$mode)))   # debugfs prints "0644"; "01000644" would be rejected by sif
  [[ -s $W/$name && -s $W/$name.lab ]] || { echo "could not read $p"; exit 1; }
  if debugfs -R "stat $dir/$name" "$DST" 2>/dev/null | grep -q Inode; then echo "$dir/$name already exists"; exit 1; fi
  printf '%s\n' "cd $dir" "write $W/$name $name" "sif $name mode $mode" "sif $name uid 0" "sif $name gid 0" \
    "ea_set -f $W/$name.lab $name security.selinux" > "$W/cmds"
  debugfs -w -f "$W/cmds" "$DST" 2>&1 | grep -iE 'error|not found|allocated' || true
  cmp <(debugfs -R "cat $dir/$name" "$DST" 2>/dev/null) "$W/$name" && echo "copied $p -> $dir/$name ($mode, $(tr -d '\0' < "$W/$name.lab"))"
}
copy /system/system_ext/apex/com.android.vndk.v29.apex /system/system_ext/apex
copy /system/etc/vintf/compatibility_matrix.4.xml /system/etc/vintf
e2fsck -fn "$DST" | tail -1
