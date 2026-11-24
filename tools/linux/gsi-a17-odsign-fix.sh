#!/usr/bin/env bash
# Android 17 on the SATS mirror: replace odsign (ART on-device signing) with plain odrefresh, no keystore key.
# Why: keystore2 protects odsign's keys with a "boot level" key whose root (the level-zero HMAC key) must carry
# MAX_USES_PER_BOOT or EARLY_BOOT_ONLY as a TEE-enforced tag. The stock keymaster@3.0 (TEE) reports neither, so
# keystore2 rejects and regenerates the level-zero key on every boot ("get_level_zero_key: required param
# MaxUsesPerBoot(1) absent"). Last boot's odsign keys then fail to decrypt, odsign deletes
# /data/misc/apexdata/com.android.art/dalvik-cache and its HMAC key, and the boot after that recompiles everything.
# Result: boots alternate between ~58 s of dex2oat before zygote and a boot with no usable boot image (the /system one
# is built for the userfaultfd GC that 4.19 lacks). No property can fix the keystore side.
# This fix: zz_odsign_nokey.rc overrides the odsign service with /system/etc/mirror/odsign_nokey.sh, which runs
# `odrefresh --compile` (compiles only if the artifacts are missing or stale) and sets the odsign.* properties
# itself. The artifacts are no longer signed, so tampering with them under /data is not detected (this
# guest has no verified boot anyway). Idempotent. Run after gsi-mirror-extras.sh.
# Usage: gsi-a17-odsign-fix.sh <prepared A17 system img> [repo dir, unused]
set -euo pipefail
IMG=${1:?prepared A17 system img}
W=$(mktemp -d -p "$(dirname "$IMG")"); trap 'rm -rf "$W"' EXIT
dfs()  { debugfs -R "$1" "$IMG" 2>/dev/null; }
dfsw() { printf '%s\n' "$@" > "$W/cmds"; debugfs -w -f "$W/cmds" "$IMG" 2>&1 | grep -iE 'error|not found|exists' || true; }

dfs "stat /system/etc/init/odsign.rc" | grep -q Inode || { echo "no /system/etc/init/odsign.rc in the image"; exit 1; }
dfs "stat /system/etc/mirror" | grep -q Inode || { echo "run gsi-mirror-extras.sh first (/system/etc/mirror missing)"; exit 1; }
dfs "ea_get -f $W/lab.sys /system/etc/init/logd.rc security.selinux" >/dev/null
[[ -s $W/lab.sys ]] || { echo "no label on /system/etc/init/logd.rc"; exit 1; }

cat > "$W/odsign_nokey.sh" <<'EOF'
#!/system/bin/sh
# SATS mirror A17: odsign replacement, see tools/linux/gsi-a17-odsign-fix.sh. No keystore key is used, so tell init
# at once; zygote-start still waits for odsign.verification.done.
setprop odsign.key.done 1
/apex/com.android.art/bin/odrefresh --compile
rc=$?
log -p i -t odsign_nokey "odrefresh --compile exit $rc (0 ok, 80 compiled, 81 partial, 82 cleanup failed)"
# 82 = kCleanupFailed: stale artifacts may remain, keep ART off them (zygote then adds -Xdeny-art-apex-data-files)
if [ $rc -eq 82 ]; then setprop odsign.verification.success 0; else setprop odsign.verification.success 1; fi
setprop odsign.verification.done 1
EOF
cat > "$W/zz_odsign_nokey.rc" <<'EOF'
# SATS mirror, Android 17 over keymaster@3.0: odsign's keystore keys don't survive a reboot (see
# gsi-a17-odsign-fix.sh), so run odrefresh without signing. "override" replaces the service from odsign.rc.
service odsign /system/bin/sh /system/etc/mirror/odsign_nokey.sh
    override
    class core
    user root
    group system
    disabled
    oneshot
    seclabel u:r:shell:s0
EOF

echo "== /system/etc/mirror/odsign_nokey.sh + /system/etc/init/zz_odsign_nokey.rc"
dfs "stat /system/etc/mirror/odsign_nokey.sh" | grep -q Inode && dfsw "cd /system/etc/mirror" "rm odsign_nokey.sh"
dfs "stat /system/etc/init/zz_odsign_nokey.rc" | grep -q Inode && dfsw "cd /system/etc/init" "rm zz_odsign_nokey.rc"
dfsw "cd /system/etc/mirror" "write $W/odsign_nokey.sh odsign_nokey.sh" "sif odsign_nokey.sh mode 0100755" \
     "sif odsign_nokey.sh uid 0" "sif odsign_nokey.sh gid 0" "ea_set -f $W/lab.sys odsign_nokey.sh security.selinux" \
     "cd /system/etc/init" "write $W/zz_odsign_nokey.rc zz_odsign_nokey.rc" "sif zz_odsign_nokey.rc mode 0100644" \
     "sif zz_odsign_nokey.rc uid 0" "sif zz_odsign_nokey.rc gid 0" \
     "ea_set -f $W/lab.sys zz_odsign_nokey.rc security.selinux"
cmp -s <(dfs "cat /system/etc/mirror/odsign_nokey.sh") "$W/odsign_nokey.sh" || { echo "verify failed: odsign_nokey.sh"; exit 1; }
cmp -s <(dfs "cat /system/etc/init/zz_odsign_nokey.rc") "$W/zz_odsign_nokey.rc" || { echo "verify failed: zz_odsign_nokey.rc"; exit 1; }
e2fsck -fn "$IMG" | tail -1
echo "A17 ODSIGN FIX DONE"
