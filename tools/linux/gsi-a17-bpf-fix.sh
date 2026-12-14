#!/usr/bin/env bash
# Android 17 (Doze-off Infinity-X 4.2 A17 Treble GSI) on the SATS mirror's kernel 4.19: make the network BPF loader work.
# Without this, NetBpfLoad loads no programs, netd aborts in a loop (DnsBpfHelper / BpfHandler::init) and the boot
# never completes. Run after gsi-prep.sh + gsi-mirror-extras.sh.
#  - extracts NetBpfLoad from the image's own tethering APEX, patches it (patch-netbpfload-a17.py: continue without
#    BTF, no same-device check, accept non-JIT programs) and stores it as /system/etc/mirror/netbpfload
#    labelled bpfloader_exec
#  - zz_a17_bpf.rc bind-mounts it over /apex/com.android.tethering/bin/netbpfload in post-fs-data, i.e. after
#    init.rc has waited for apexd.status=activated and before the load-bpf-programs trigger. The APEX itself is
#    not modified, so no re-signing is needed.
#  - build.prop: persist.sys.phh.traffic_indicator_fallback=true keeps the real kernel version, so maps/programs that
#    need 5.x (DEVMAP_HASH etc.) are skipped instead of failing ("false" would pretend 5.10.239).
# Usage: gsi-a17-bpf-fix.sh <prepared A17 system img> <repo dir>
set -euo pipefail
IMG=${1:?prepared A17 system img}; REPO=${2:?repo dir}
W=$(mktemp -d -p "$(dirname "$IMG")"); trap 'rm -rf "$W"' EXIT
dfs()  { debugfs -R "$1" "$IMG" 2>/dev/null; }
dfsw() { printf '%s\n' "$@" > "$W/cmds"; debugfs -w -f "$W/cmds" "$IMG" 2>&1 | grep -iE 'error|not found|exists' || true; }

echo "== extract NetBpfLoad from the tethering APEX"
dfs "dump /system/apex/com.android.tethering.apex $W/teth.apex"
if [[ ! -s $W/teth.apex ]]; then
  # Infinity-X 4.3 (2026-12-05) ships it compressed: a .capex is a zip whose original_apex is the plain .apex.
  # apexd decompresses it at boot to /data/apex/decompressed; the mount point /apex/com.android.tethering is the same.
  dfs "dump /system/apex/com.android.tethering.capex $W/teth.capex"
  [[ -s $W/teth.capex ]] || { echo "no com.android.tethering.apex or .capex in /system/apex"; exit 1; }
  unzip -q -o "$W/teth.capex" original_apex -d "$W" && mv "$W/original_apex" "$W/teth.apex"
fi
unzip -q -o "$W/teth.apex" apex_payload.img -d "$W"
debugfs -R "dump /bin/netbpfload $W/netbpfload.orig" "$W/apex_payload.img" 2>/dev/null
[[ -s $W/netbpfload.orig ]] || { echo "no /bin/netbpfload in the tethering APEX"; exit 1; }
python3 -I "$REPO/tools/linux/patch-netbpfload-a17.py" "$W/netbpfload.orig" "$W/netbpfload"

echo "== /system/etc/mirror/netbpfload + zz_a17_bpf.rc"
printf 'u:object_r:bpfloader_exec:s0\0' > "$W/lab.bpf"
dfs "ea_get -f $W/lab.sys /system/etc/init/logd.rc security.selinux" >/dev/null
dfs "stat /system/etc/mirror" | grep -q Inode || { echo "run gsi-mirror-extras.sh first (/system/etc/mirror missing)"; exit 1; }
cat > "$W/zz_a17_bpf.rc" <<'EOF'
# SATS mirror, Android 17 on kernel 4.19 (no BPF JIT, no BTF VAR/DATASEC): patched NetBpfLoad, see gsi-a17-bpf-fix.sh.
# init.rc's own post-fs-data action waits for apexd.status=activated; ours runs after it and before load-bpf-programs.
on post-fs-data
    mount none /system/etc/mirror/netbpfload /apex/com.android.tethering/bin/netbpfload bind
EOF
dfs "stat /system/etc/mirror/netbpfload" | grep -q Inode && dfsw "cd /system/etc/mirror" "rm netbpfload"
dfs "stat /system/etc/init/zz_a17_bpf.rc" | grep -q Inode && dfsw "cd /system/etc/init" "rm zz_a17_bpf.rc"
dfsw "cd /system/etc/mirror" "write $W/netbpfload netbpfload" "sif netbpfload mode 0100750" "sif netbpfload uid 0" \
     "sif netbpfload gid 0" "ea_set -f $W/lab.bpf netbpfload security.selinux" \
     "cd /system/etc/init" "write $W/zz_a17_bpf.rc zz_a17_bpf.rc" "sif zz_a17_bpf.rc mode 0100644" "sif zz_a17_bpf.rc uid 0" \
     "sif zz_a17_bpf.rc gid 0" "ea_set -f $W/lab.sys zz_a17_bpf.rc security.selinux"
cmp -s <(dfs "cat /system/etc/mirror/netbpfload") "$W/netbpfload" || { echo "verify failed: netbpfload"; exit 1; }

echo "== build.prop: real kernel version for the BPF loaders"
dfs "dump /system/build.prop $W/build.prop"
dfs "ea_get -f $W/lab.bp /system/build.prop security.selinux" >/dev/null
sed -i '/^persist.sys.phh.traffic_indicator_fallback=/d' "$W/build.prop"
printf '%s\n' '# SATS mirror A17: keep the real kernel version (4.19) so NetBpfLoad skips 5.x-only maps/programs' \
  'persist.sys.phh.traffic_indicator_fallback=true' >> "$W/build.prop"
dfsw "cd /system" "rm build.prop" "write $W/build.prop build.prop" "sif build.prop mode 0100600" "sif build.prop uid 0" \
     "sif build.prop gid 0" "ea_set -f $W/lab.bp build.prop security.selinux"
dfs "cat /system/build.prop" | grep -c '^persist.sys.phh.traffic_indicator_fallback=true$' >/dev/null || { echo "verify failed: build.prop"; exit 1; }
e2fsck -fn "$IMG" | tail -1
echo "A17 BPF FIX DONE"
