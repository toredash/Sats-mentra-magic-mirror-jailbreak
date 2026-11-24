#!/usr/bin/env bash
# Prepare an official Google GSI system.img for DSU testing on the SATS mirror (vendor Android 10, kernel 4.19).
# Rootless Linux equivalent of build/a13-build1.sh + build/a13-mod.sh:
#  - no loop/FUSE mounts: on an SELinux host a FUSE mount reports the HOST's label for security.selinux, which would
#    silently relabel every file. debugfs reads/writes the on-disk xattrs directly.
#  - no mke2fs -d rebuild: Google's GSI already uses a 4.19-friendly feature set (no orphan_file/metadata_csum/64bit/
#    flex_bg); we only grow the image and run `e2fsck -E unshare_blocks` so files can be modified.
# Works for Google GSIs and Treble GSIs (TrebleDroid/phh, Doze-off). Needs debugfs/e2fsck/resize2fs (e2fsprogs) and python3.
# Usage: gsi-prep.sh <gsi system.img> <vendor_sepolicy.cil> <out.img> [size, default: input + 512M]
set -euo pipefail
IN=${1:?gsi system.img}; VCIL=${2:?vendor_sepolicy.cil}; OUT=${3:?out.img}
INSZ=$(stat -c %s "$IN")
SIZE=${4:-$(( (INSZ / 1048576 + 512) ))M}
[[ $SIZE =~ ^[0-9]+M$ ]] || { echo "size must be given in M, e.g. 4096M"; exit 1; }
(( ${SIZE%M} * 1048576 >= INSZ + 268435456 )) || { echo "size $SIZE is not at least 256M larger than the input ($INSZ bytes): refusing to shrink"; exit 1; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
dfs()  { debugfs -R "$1" "$OUT" 2>/dev/null; }
dfsw() { printf '%s\n' "$@" > "$W/cmds"; debugfs -w -f "$W/cmds" "$OUT" 2>&1 | grep -vE '^debugfs [0-9]|^$' || true; }
label() { dfs "ea_get -f $W/lab.$2 $1 security.selinux" >/dev/null; [[ -s $W/lab.$2 ]] || { echo "no label on $1"; exit 1; }; }

echo "== copy, grow to $SIZE, unshare blocks"
cp --sparse=always "$IN" "$OUT"
truncate -s "$SIZE" "$OUT"
resize2fs -f "$OUT" >/dev/null 2>&1 || { echo "resize2fs failed"; exit 1; }   # -f: resize2fs refuses shared_blocks otherwise
e2fsck -fy -E unshare_blocks "$OUT" >/dev/null 2>&1 || (( $? < 4 )) || { echo "e2fsck unshare_blocks failed"; exit 1; }   # 1/2 = fixed
e2fsck -fn "$OUT" | tail -1
F=$(dumpe2fs -h "$OUT" 2>/dev/null | grep 'features')
echo "$F"; [[ $F != *shared_blocks* ]] || { echo "shared_blocks still set"; exit 1; }
for bad in orphan_file metadata_csum 64bit flex_bg; do [[ $F != *" $bad"* ]] || { echo "feature $bad present: 4.19 risk"; exit 1; }; done

# replace_file <fs path> <local file>: keep mode, uid/gid and SELinux label of the original
replace_file() {
  local p=$1 src=$2 dir=${1%/*} name=${1##*/} mode
  mode=$(dfs "stat $p" | sed -n 's/.*Mode: *\([0-7]*\).*/\1/p' | head -1)
  label "$p" "$name"
  mode=$(printf '0%o' $((8#100000 | 8#$mode)))   # debugfs prints "0600"; "01000600" would be rejected by sif
  dfsw "cd $dir" "rm $name" "write $src $name" "sif $name mode $mode" "sif $name uid 0" "sif $name gid 0" \
       "ea_set -f $W/lab.$name $name security.selinux"
}
# add_file <fs path> <local file> <mode> <label source path>
add_file() {
  local p=$1 src=$2 mode=$3 dir=${1%/*} name=${1##*/}
  label "$4" "$name"
  dfsw "cd $dir" "write $src $name" "sif $name mode 0100$mode" "sif $name uid 0" "sif $name gid 0" \
       "ea_set -f $W/lab.$name $name security.selinux"
}

echo "== build.prop"
dfs "dump /system/build.prop $W/build.prop"
python3 -I - "$W/build.prop" <<'PY'
import os, sys
p = sys.argv[1]; t = open(p).read()
for a, b in {'ro.secure=1': 'ro.secure=0', 'ro.adb.secure=1': 'ro.adb.secure=0', 'ro.debuggable=0': 'ro.debuggable=1'}.items():
    # userdebug Treble builds (e.g. LineageOS 21 bvN) already ship ro.debuggable=1 and ro.adb.secure=0
    assert a in t or b in t, 'missing ' + a
    t = t.replace(a, b)
t = t.rstrip('\n') + '''

# --- SATS mirror: RK3399 (vendor Android 10, kernel 4.19) GSI tweaks ---
persist.sys.usb.config=adb
service.adb.root=1
debug.hwui.use_partial_updates=false
debug.hwui.use_buffer_age=false
debug.renderengine.backend=gles
'''
extra = os.environ.get('EXTRA_PROPS', '').strip()
if extra:   # later lines override earlier non-ro.* ones when Android loads build.prop
    t += '# --- per-image overrides (EXTRA_PROPS) ---\n' + extra.replace('\\n', '\n') + '\n'
open(p, 'w').write(t)
PY
replace_file /system/build.prop "$W/build.prop"

echo "== SELinux: every platform + vendor type permissive"
dfs "dump /system/etc/selinux/plat_sepolicy.cil $W/plat.cil"
python3 -I - "$W/plat.cil" "$VCIL" <<'PY'
import re, sys
plat, vend = sys.argv[1], sys.argv[2]
types = []
for path in (plat, vend):
    for l in open(path, errors='ignore'):
        m = re.match(r'^\(type\s+([A-Za-z0-9_]+)\)\s*$', l.strip())
        if m: types.append(m.group(1))
types = list(dict.fromkeys(types))
t = open(plat).read()
marker = '; --- SATS mirror: all types permissive'
assert marker not in t, 'already patched'
have = set(re.findall(r'^\(typepermissive\s+([A-Za-z0-9_]+)\)', t, re.M))   # e.g. phh's (typepermissive su) in LOS 21
types = [x for x in types if x not in have]
add = '\n' + marker + ' (bring-up on vendor Android 10) ---\n' + ''.join(f'(typepermissive {x})\n' for x in types)
open(plat, 'a').write(('' if t.endswith('\n') else '\n') + add)
print('typepermissive lines:', len(types))
PY
replace_file /system/etc/selinux/plat_sepolicy.cil "$W/plat.cil"

# Treble GSIs declare their own domains (e.g. phh's hal_audio_sysbta, the system Bluetooth audio HAL) in
# system_ext_sepolicy.cil. plat can't reference them, so they get their typepermissive lines in that file. Without
# this, hal_audio_sysbta stays enforcing, can't open ashmem, and com.android.bluetooth aborts in a loop (A17).
SE=/system/system_ext/etc/selinux/system_ext_sepolicy.cil
if dfs "stat $SE" | grep -q Inode; then
  dfs "dump $SE $W/se.cil"
  python3 -I - "$W/se.cil" <<'PY'
import re, sys
p = sys.argv[1]; t = open(p, errors='ignore').read()
marker = '; --- SATS mirror: system_ext types permissive'
assert marker not in t, 'already patched'
types = list(dict.fromkeys(re.findall(r'^\(type\s+([A-Za-z0-9_]+)\)\s*$', t, re.M)))
have = set(re.findall(r'^\(typepermissive\s+([A-Za-z0-9_]+)\)', t, re.M))
types = [x for x in types if x not in have]
open(p, 'a').write(('' if t.endswith('\n') else '\n') + '\n' + marker + ' ---\n' + ''.join(f'(typepermissive {x})\n' for x in types))
print('system_ext typepermissive lines:', len(types))
PY
  replace_file "$SE" "$W/se.cil"
fi

echo "== boot diagnostics -> /metadata/dbg + 240 s watchdog (DSU is one-shot: a reboot returns to stock)"
cat > "$W/dbg_log.sh" <<'EOF'
#!/system/bin/sh
D=/metadata/dbg
mkdir -p $D 2>/dev/null; chmod 777 $D 2>/dev/null
echo "dbg_log started: $(date) uptime $(cut -d' ' -f1 /proc/uptime) $(getprop ro.build.version.release)" >> $D/boot.txt
echo 1 > /proc/sys/kernel/sysrq 2>/dev/null
( i=0; while [ $i -lt 100 ]; do dmesg > $D/dmesg.new 2>/dev/null && mv -f $D/dmesg.new $D/dmesg.txt; i=$((i+1)); sleep 3; done ) &
( i=0; while [ $i -lt 60 ]; do { date; getprop | grep -E 'init\.svc|sys\.boot|ro\.boottime|vold|apex|keystore|crypto|sys\.usb'; } > $D/props.new 2>/dev/null && mv -f $D/props.new $D/props.txt; i=$((i+1)); sleep 8; done ) &
( sleep 240
  if [ "$(getprop sys.boot_completed)" != "1" ]; then
    echo "WATCHDOG: boot_completed != 1 after 240 s -> rebooting ($(date))" >> $D/boot.txt
    dmesg > $D/dmesg_final.txt 2>/dev/null; sync
    setprop sys.powerctl reboot,dbgwd; sleep 20; echo b > /proc/sysrq-trigger
  else
    echo "boot_completed=1 at $(date); watchdog idle" >> $D/boot.txt
    # booted fine: keep logging 10 more minutes, then stop writing to the eMMC (/metadata)
    sleep 600; setprop ctl.stop dbg_logcat; echo "dbg_logcat stopped at $(date)" >> $D/boot.txt
  fi ) &
wait
EOF
cat > "$W/zz_dbg.rc" <<'EOF'
# SATS mirror GSI test: debug logging + boot watchdog
on early-init
    mkdir /metadata/dbg 0777 root system
    start dbg_log

on property:logd.ready=true
    start dbg_logcat

# The BSP rkvdec/mpp driver (kernel 4.19) IOMMU-faults and takes the kernel down on VP9 (e.g. YouTube).
# Only the camera provider may use the VPU (webcam MJPEG decode, see upstream report 9.1); media codecs fall back to software.
on boot
    chown cameraserver root /dev/mpp_service
    chmod 0600 /dev/mpp_service

service dbg_log /system/bin/sh /system/etc/dbg_log.sh
    user root
    group root system log shell
    seclabel u:r:shell:s0
    oneshot
    disabled

service dbg_logcat /system/bin/logcat -b all -v threadtime -f /metadata/dbg/logcat.txt -r 1024 -n 3
    user root
    group root system log shell
    seclabel u:r:shell:s0
    oneshot
    disabled
EOF
add_file /system/etc/dbg_log.sh "$W/dbg_log.sh" 755 /system/etc/init/logd.rc
add_file /system/etc/init/zz_dbg.rc "$W/zz_dbg.rc" 644 /system/etc/init/logd.rc

echo "== verify"
e2fsck -fn "$OUT" | tail -1
dfs "cat /system/build.prop" | grep -E '^ro\.(secure|adb\.secure|debuggable)=|^debug\.renderengine'
echo "typepermissive in image: $(dfs 'cat /system/etc/selinux/plat_sepolicy.cil' | grep -c typepermissive)"
for f in /system/build.prop /system/etc/selinux/plat_sepolicy.cil /system/etc/dbg_log.sh /system/etc/init/zz_dbg.rc; do
  printf '%-40s %s  %s\n' "$f" "$(dfs "stat $f" | sed -n 's/.*\(Mode: *[0-7]*\).*/\1/p' | head -1)" "$(dfs "ea_get $f security.selinux" | tr -d '\n')"
done
ls -l "$OUT"; echo "PREP DONE"
