# Notes from a Linux run (Fedora 42)

Working notes from backing up a third SATS Mentra Rflex mirror from a Linux PC (Fedora 42, x86_64, ThinkPad). This follows the macOS method in [Olsenius' notes](https://github.com/Olsenius/Sats-mentra-magic-mirror-jailbreak/blob/main/notat.md) (`rkdeveloptool` + a self-built loader) and not RKDevTool on Windows. The later sections go past upstream's Android 13: **Android 16 (LineageOS 23.2) and Android 17 (Infinity-X 4.2) Treble GSIs boot and work as DSU guests** on the stock Android 10 vendor and kernel 4.19. Status 2026-11-22; the run log below is kept in the order things happened, so the recipe right below is the place to start.

## How to reproduce (Android 16 and 17)

Everything runs as a normal user on the host; only the GSI image is changed, never the mirror's flash (DSU installs into `/data`). Paths: `$REPO` = this repository, `$WORK` = a work directory with room for a few 4 GiB images.

**Prerequisites**
- A verified full eMMC backup (sections 2–3) and the lock removed. `adb root` works on the stock Android 10 after the wipe; the DSU steps below need it.
- From the backup: `vendor.img` (`lpunpack` on `super`) and `vendor_sepolicy.cil` (`debugfs -R "dump /etc/selinux/vendor_sepolicy.cil vendor_sepolicy.cil" vendor.img`).
- Host packages: `e2fsprogs` (`debugfs`, `e2fsck`, `resize2fs`, `dumpe2fs`), `android-tools` (`adb`, `lpunpack`), `python3`, `unzip`, `xz`, `gzip`. `podman` only for the optional Wi-Fi RRO (`tools/linux/mirror/build-wifi-rro.sh`; not needed by default).

**Recipe**

1. **Get the GSI** (arm64, A/B, VANILLA, ext4) and unpack it to a raw `system.img`:
   - Android 16: Doze-off `lineage_treble` LineageOS 23.2 (tested: 2026-06-03 build).
   - Android 17: Doze-off [Infinity-X 4.2 A17](https://github.com/Doze-off/ProjectInfinity-X_gsi/releases/tag/2026-11-20) (tested: `…-VANILLA-Official-20261120`).
   - Google's own Android 16/17 GSIs do not work on this vendor/kernel (no `29.0.cil`, no VNDK v29, BPF loader); see [below](#dsu-test-of-the-official-android-17-gsi-dp11261030003-fails-in-first-stage-init).
2. **`gsi-prep.sh`** (root/adb properties, all SELinux types permissive incl. `system_ext`, boot watchdog + logs in `/metadata/dbg`, VPU lock):
   ```sh
   # Android 16
   EXTRA_PROPS='debug.renderengine.backend=skiaglthreaded\nservice.sf.prime_shader_cache=0' \
     $REPO/tools/linux/gsi-prep.sh system.img vendor_sepolicy.cil $WORK/out.img 4096M
   # Android 17: the same plus debug.hwui.renderer=skiagl
   EXTRA_PROPS='debug.renderengine.backend=skiaglthreaded\nservice.sf.prime_shader_cache=0\ndebug.hwui.renderer=skiagl' \
     $REPO/tools/linux/gsi-prep.sh system.img vendor_sepolicy.cil $WORK/out.img 4096M
   ```
   The size argument is optional (default: input + 512M); the script refuses sizes less than 256M above the input.
3. **`gsi-mirror-extras.sh $WORK/out.img vendor.img $REPO`**: microphone, VPU/codec, camera stills, touch-to-wake, hidden phone/face/fake-sensor features, lighter UI, phh switches, Wi-Fi awake with the screen off ([details](#mirror-fixes-for-android-16-toolslinuxgsi-mirror-extrassh-2026-11-21)).
4. **Android 17 only: `gsi-a17-bpf-fix.sh $WORK/out.img $REPO`** (patched NetBpfLoad, [why](#android-17-infinity-x-42-a17-gsi--what-it-took-2026-11-21)), then `gsi-a17-odsign-fix.sh $WORK/out.img` (odrefresh without keystore signing, [why](#why-a17-boots-alternate-between-slow-and-less-slow-odsign-vs-keymaster-3-2026-11-23)).
5. **Clean `/metadata`** on the stock Android 10 (`adb root`). It is only 11 MB, and Android 15+ keeps its feature flags there (`aconfig`); a full `/metadata` stops the boot. Pull and delete old `/metadata/dbg*`, delete `/metadata/aconfig/*`, and remove an earlier DSU install with `gsi_tool wipe`.
6. **Install with the DSU app** (the `gsi_tool install < image` route fails on this unit, [see](#dsu-boot-of-android-13-2026-11-20)):
   ```sh
   gzip -1 -k $WORK/out.img && adb push $WORK/out.img.gz /sdcard/Download/system_mod.img.gz
   adb shell setprop persist.sys.fflag.override.settings_dynamic_system true
   adb shell am start-activity -n com.android.dynsystem/com.android.dynsystem.VerificationActivity \
     -a android.os.image.action.START_INSTALL -d file:///storage/emulated/0/Download/system_mod.img.gz \
     --el KEY_SYSTEM_SIZE $(stat -c %s $WORK/out.img) --el KEY_USERDATA_SIZE 8589934592
   ```
   Confirm on the screen and wait for the "ready" notification (~4 min).
7. **Add the DSU metadata Android 10's installer doesn't write** (as root on stock Android 10, before the first boot). Without it Android 11+ init can't find the DSU slot and `/data` is never mounted ([why](#dsu-test-lineageos-232-android-16-qpr2-doze-off-lineage_treble-2026-06-03-vanilla-ext4)):
   ```sh
   cd /metadata/gsi/dsu && printf dsu > active && mkdir -p dsu && cp lp_metadata install_dir dsu/ \
     && printf system_gsi,userdata_gsi > lp_names
   ```
   Then tap "Restart" in the DSU notification. DSU is one-shot: every reboot returns to stock Android 10, and each later boot into the guest is `gsi_tool enable -s` + `adb reboot`. To keep the guest across reboots, use `gsi_tool enable` without `-s` ([sticky DSU](#keeping-android-17-across-reboots-sticky-dsu-2026-11-23)).
8. **First boot** takes 150–170 s. If `sys.boot_completed` isn't set after 240 s, the watchdog reboots to Android 10 and the logs are in `/metadata/dbg` (or `/sys/fs/pstore` for very early failures). If the boot completes but apps crash with `SQLITE_CANTOPEN` after failed attempts, run `gsi_tool wipe-data` on Android 10 and boot again.
9. **Rebuilt image, keep the guest's data:** from stock Android 10 as root, `dd if=new.img of=/data/gsi/dsu/system_gsi.img.0000 bs=4M conv=notrunc,fsync` (same size; compare sha256), then `gsi_tool enable -s` + `adb reboot`.
10. **Check:** `tools/linux/feature-check.sh [report.md]` prints a read-only report over adb (Android version, display/GPU, declared features, Wi-Fi, Bluetooth, audio, camera, codecs, sensors, input, crashes since boot, VPU/IOMMU kernel warnings). It needs no root and works on stock Android 10 and on the GSIs. For video, install a Camera2 app such as Open Camera ([why](#camera-app-use-a-camera2-app-not-camerax)).

Known open issues are at the [end of this file](#android-17-known-issues-2026-11-22). Android 14 (LineageOS 21) probably works with the Android 16 recipe but is untested ([notes](#other-android-versions-status-2026-11-21)).

## 1. Tooling

| Tool | How |
|---|---|
| `rkdeveloptool` 1.32 | `sudo dnf install rkdeveloptool` (in Fedora's own repos, no build needed) |
| udev rule | `/etc/udev/rules.d/51-rockchip.rules`: `SUBSYSTEM=="usb", ATTR{idVendor}=="2207", MODE="0660", TAG+="uaccess"`, then `sudo udevadm control --reload` (lets you use the device without root) |
| `rk3399_loader_v1.30.130.bin` | Built from `rockchip-linux/rkbin` with `tools/boot_merger RKBOOT/RK3399MINIALL.ini` (see below) |
| `adb`, `fastboot`, `e2fsprogs` | Fedora packages |

### Building the loader in a container

`boot_merger` is a static x86-64 Linux binary, so it runs natively. It was still run in a throwaway podman container with no network, so a downloaded binary does not run on the host:

```sh
git clone --depth 1 https://github.com/rockchip-linux/rkbin.git
mkdir out
podman run --rm --network=none -v "$PWD/rkbin:/rkbin:ro,Z" -v "$PWD/out:/out:Z" \
  docker.io/library/debian:bookworm-slim sh -c '
  set -e; mkdir -p /work/bin/rk33 /work/RKBOOT /work/tools
  cp /rkbin/bin/rk33/rk3399_ddr_800MHz_v1.30.bin /rkbin/bin/rk33/rk3399_usbplug_v1.30.bin \
     /rkbin/bin/rk33/rk3399_miniloader_v1.30.bin /work/bin/rk33/
  cp /rkbin/RKBOOT/RK3399MINIALL.ini /work/RKBOOT/
  cp /rkbin/tools/boot_merger /work/tools/
  cd /work && ./tools/boot_merger RKBOOT/RK3399MINIALL.ini && cp rk3399_loader_v1.30.130.bin /out/'
```

- Pitfall: `boot_merger` writes temporary files (`FlashData.bin`, `FlashBoot.bin`) **next to its own binary**. If it runs from a read-only mount, it fails with `failed to create /rkbin/tools/FlashData.bin, err=30`. Copy it into the work dir first.
- Result (rkbin `3e288fe8`, boot_merger 1.38): 454,990 bytes, starts with `BOOT`. That is the same size as in Olsenius' notes. **The SHA-256 differs between builds** because the header has the build time at offset `0x0E` (year LE16, month, day, hour, minute, second). Don't expect a matching hash. Compare size and magic instead.

## 2. Backup scripts (`tools/linux/`)

- `gpt_regions.py`: reads a dump of sectors 0–33, checks the GPT header and entry CRCs and that the backup header sits at `total-1`, and prints a region list that covers the **whole disk** with no gaps or overlaps (`00_head`, every partition, any `gapNN`, `99_tail` with the backup GPT). It takes offsets from the device itself, never from this repo's partition map.
- `backup-emmc.sh <outdir>`: uses **only** `rkdeveloptool rl`. It reads every region, splits large ones into 2 GiB chunks, and adds a timeout, a size check and up to 3 retries per chunk. It can be resumed (finished chunks are skipped). It writes `ORDER.txt`, `SHA256SUMS` and `FULL.sha256` (hash of the concatenated image).
- `verify-emmc.sh <backupdir>`: a second, independent read of everything except `cache`/`userdata`, compared chunk by chunk with `SHA256SUMS`. A failed or short read is retried before a chunk counts as DIFF.

Precondition for both scripts: the mirror is in maskrom and the loader is running (`rkdeveloptool db rk3399_loader_v1.30.130.bin`, then `rkdeveloptool rfi` answers).

## 3. Run log

### Connecting (2026-11-20)

- Plugged directly into a USB-2 port on the laptop (no hub). In maskrom, `lsusb` shows `2207:330c Fuzhou Rockchip Electronics Company RK3399 in Mask ROM mode`.
- **Without the udev rule** `rkdeveloptool ld` still lists the device, because listing doesn't open it. But the node is `root:dialout 0664`, so `db` and everything after it fails for a normal user. Add the rule (section 1) and run `sudo udevadm trigger --attr-match=idVendor=2207`. You don't need to replug.
- `db` worked on the first try. As on macOS, `ld` still shows `Maskrom` after the loader is running. `rfi` is the check that the loader is up.
- `rfi`: SAMSUNG, 59000 MB, **120,832,000 sectors**, the same as the two earlier units.
- `ppt`: 15 partitions, same names and start LBAs as `docs/partition-map.txt`. `gpt_regions.py` (CRCs OK, backup header at `total-1`) gives the same sizes, with no gaps between partitions.
- `vbmeta`: `AVB0` v1.0, no auth/aux block, **0 descriptors, flags=2** (verification disabled). The same as Olsenius' unit, so `odm` is not verity-protected here either.

### Backup

- `backup-emmc.sh` took **52 minutes** for the whole eMMC (19:02:56–19:54:35, hashing included). There were no failed reads and no retries, over a direct USB-2 port. That's faster than on Windows and macOS.
- 44 files, **61,865,984,000 bytes** in total (= `rfi` × 512). Both GPT headers have `EFI PART`.
- `verify-emmc.sh` (an independent second read of everything except `cache`/`userdata`): **16 OK, 0 DIFF**.
- Copied to a second disk and checked with `sha256sum -c SHA256SUMS`: all 44 files OK. (The first `cp -a` attempt, run while the verify was in progress, failed because the verify temp dir was inside the backup dir. Fixed: it is now created in the parent dir.)

### Offline inspection of the backup (no device access)

- `tools/lp_tool.py dump` on the first MiB of `super`: slots 0 and 1 are identical, and the backup copies match. `system` 896 MiB @ super sector 2048, `vendor` 228 MiB @ 1837056, `product` 284 MiB @ 2306048, `odm` 19.7 MiB @ 2887680. Same as the original unit.
- Build: `rk3399_Android10-userdebug 10 QD4A.200805.003 eng.glorys.20211101.110356`, security patch 2020-11-05.
- `odm` features: `ext_attr resize_inode dir_index filetype extent sparse_super large_file huge_file uninit_bg dir_nlink extra_isize`, so **no `metadata_csum`** and directory blocks have no checksum. `e2fsck -fn` is clean.
- The kiosk APK is `/bundled_uninstall_back-app/com.mentra.launcher/com.mentra.launcher.apk` (inode 14). Its directory is a single linear block (odm block 15). The name is at byte 32, so renaming `.apk` → `.off` (same length) changes **one 512-byte sector**: odm sector 120 = eMMC LBA `1379328 + 2887680 + 120 = 4267128`. We did a dry run on a copy of `odm`: exactly one sector changed, `debugfs` shows `com.mentra.launcher.off`, and `e2fsck -fn` is clean.
- `misc`: sector 0 (BCB) is empty. There's an old `boot-recovery` / `--wipe_` left over from the factory at offset `0x4000`, the same as Olsenius' unit.

### Lock removal (2026-11-20)

We used Olsenius' one-sector method, driven from Linux with `rkdeveloptool` and checks before and after every write:

1. `rl 4267128 1` from the device, `cmp` against the backup's sector: identical.
2. `wl 4267128` with the patched sector, then read back and `cmp`: identical. Then we read **the whole `odm`** from the device (`rl <odm start> 40408`) and compared it with the patched image: identical, so exactly one sector changed.
3. BCB: the first 4 sectors of `misc` (LBA 32768) were zero before writing. We wrote `boot-recovery` @0 + `recovery\n--wipe_data\n--locale=en_US\n` @64, read it back (identical), and checked that the rest of `misc` (8188 sectors) was unchanged against the backup.
4. `rkdeveloptool rd`. Recovery came up with adb (`<serial> recovery`, shell uid, `userdebug`) during the wipe, then Android 10 booted to first-time setup. **No device owner, and `com.mentra.launcher` isn't installed.** `adb root` works on the stock Android 10 after the wipe.

Differences from the upstream report:
- **SELinux is already `Permissive` on the stock Android 10** (`getenforce`; kernel cmdline `androidboot.selinux=permissive`, also seen in Olsenius' `last_kmsg`). The report describes making all types permissive for the GSI. That's still needed for the GSI's own policy, but the stock system was never enforcing.
- Device facts: `ro.vndk.version=29`, `ro.product.first_api_level=29`, kernel `4.19.111 ... #258 SMP PREEMPT Mon Nov 1 09:51:44 CST 2021`. `gsi_tool status` = `normal`, and `com.android.dynsystem` is present.

### GSIs on Linux without root

The upstream build scripts (`build/a13-*.sh`) loop-mount images as root in WSL. On Linux everything works without root: `fuse2fs` (with `fakeroot`) to read the GSI including owners and `security.selinux` xattrs, `mke2fs -d`, `debugfs`, and `simg2img`/`lpunpack` from Fedora's `android-tools`. The vendor CIL that `a13-mod.sh` needs (`/path/to/vendor_sepolicy.cil`) can be taken straight from the backup: `debugfs -R "dump /etc/selinux/vendor_sepolicy.cil ..." vendor.img` (222 `type` lines).

Google's official GSI page now goes past Android 13: the `udc` (14), `vic` (15), `baklava` (16) and `cinnamonbun` (17) builds are all listed at https://developer.android.com/about/versions/13/gsi-release-notes. DSU will install any of them, but that doesn't mean they boot here: Google's 16 and 17 GSIs don't (below), and the official 14/15 GSIs were not tried.

### Preparing the Android 13 GSI without root (`tools/linux/gsi-prep.sh`)

- Google's `aosp_arm64-exp-TQ3A.230805.001.A3` `system.img` already has the same 4.19-friendly feature set as the mirror's stock partitions (`ext_attr dir_index filetype extent sparse_super large_file huge_file uninit_bg dir_nlink extra_isize` + `shared_blocks`). So **we didn't rebuild it with `mke2fs -d`**. We grew it to 3 GiB with `resize2fs -f` and ran `e2fsck -fy -E unshare_blocks`, then changed it with `debugfs` (`rm`/`write`/`sif`/`ea_set`). The upstream report's `orphan_file`/`metadata_csum` problem came from the PC's newer `mke2fs`, not from the GSI.
- Why not FUSE/`fuse2fs` + `mke2fs -d` on Linux: on an SELinux host, `getxattr("security.selinux")` on a FUSE mount returns the host's label (`fusefs_t`), not the Android label on disk, so every file would be relabelled silently. `debugfs ea_get/ea_set` works on the raw xattrs.
- Same changes as `build/a13-mod.sh`: `ro.secure/adb.secure/debuggable`, `service.adb.root`, the HWUI/RenderEngine properties, **1820** `typepermissive` lines (platform + vendor CIL from the backup; the same count as upstream), and `dbg_log.sh` + `zz_dbg.rc` with a 240 s watchdog (after a successful boot the logcat to `/metadata` stops after 10 more minutes). Labels, modes and owners were copied from existing files and checked after writing.
- Tried first, **did not work**: DSU install without the DSU app, `adb push system_mod.img /data/local/tmp/` (149 MB/s), then `gsi_tool install --gsi-size <bytes> --userdata-size 8589934592 --wipe < /data/local/tmp/system_mod.img` as root. It fails at commit (next section); use the DSU app. `gsi_tool status` blocks while `gsid` is installing.

### Newer official GSIs vs. the Android 10 vendor (VNDK 29, FCM level 4)

Read from the images with `debugfs` (`/system/apex`, `/system/system_ext/apex`, `/system/etc/vintf`):

| GSI | VNDK apexes | Framework compatibility matrices |
|---|---|---|
| 13 `TQ3A.230805.001.A3` | v28, **v29**, v30, v31, v32 | 3, **4**, 5, 6, 7 |
| 16 `CP11.251209.009.A1` | v31–v34 | 5, 6, 7, 8, 202404, 202504 |
| 17 `DP11.261030.003` | v31–v34 | 7, 8, 202404, 202504, 202604 |

So Google's own Android 16/17 GSIs no longer cover an Android 10 vendor: there's no VNDK v29 and no matrix level 4. Android 13 is the newest official GSI that does. Both 16 and 17 are still ext4 (not EROFS), so the 4.19 kernel can mount them.

### DSU boot of Android 13 (2026-11-20)

- `gsi_tool install ... < image` (device-side redirect, and `cat image | gsi_tool install ...`), run detached with `nohup`, allocated both images ("create userdata/system 100%") and then failed with `Could not commit live image data: error code 1`. logcat: `gsid: read gsi chunk: Bad file descriptor`. We cleaned up with `gsi_tool wipe`.
- **What worked: the DSU app**, as upstream. `gzip -1` gave 1.09 GB, pushed to `/sdcard/Download/`, then `setprop persist.sys.fflag.override.settings_dynamic_system true` and `am start-activity -n com.android.dynsystem/com.android.dynsystem.VerificationActivity -a android.os.image.action.START_INSTALL -d file:///storage/emulated/0/Download/system_mod.img.gz --el KEY_SYSTEM_SIZE 3221225472 --el KEY_USERDATA_SIZE 8589934592`. It reached status 3 (ready) after 4 minutes.
- Rebooting into it: `gsi_tool enable -s` answers "Could not find GSI install to re-enable", and `am startservice ... -a android.os.image.action.REBOOT_TO_DYN_SYSTEM` is logged by the service but does nothing. **Tap "Restart" in the DSU notification on the screen.**
- Result: `TQ3A.230805.001.A3` booted to `boot_completed=1` **62 s** after power-on, with `ro.gsid.image_running=1`, root adb, 1080x1920 @ 240 dpi, `Mali-T860 OpenGL ES 3.2 r18p0`, no tombstones and an empty crash buffer.

### Android 16/17 and the 4.19 kernel: the BPF loader

- In the official Android 17 GSI, `/system/etc/init/netbpfload.rc` has `service bpfloader /system/bin/false ... reboot_on_failure reboot,netbpfload-missing ... updatable`. The real loader comes from the signed Tethering module (`com.android.tethering.capex`). According to `NetBpfLoad.cpp` in `packages/modules/Connectivity`, the loader refuses to run below kernel 4.19 on Android 15 and below **5.4 on Android 16 ("25Q2")** and later. Google's kernel matrix doesn't list 4.19 for Android 15–17 at all. **Expect official 16/17 GSIs to reboot during boot on this kernel.** With DSU the reboot just returns to stock Android 10.
- Community Treble GSIs patch this out (TrebleDroid-based builds mention "BPF patches"). Candidates found 2026-11-20 (not tested yet):
  - AndyYan `lineage-21.0-…-arm64_bvN.img.gz` (Android 14, TrebleDroid patches, ext4): the safest next step.
  - MisterZtr `LineageOS-23.2-…-VANILLA-EXT4-GSI` and Doze-off `lineage_treble` 23.2 (Android 16; Doze-off lists VNDK v28–v36).
  - Android 17 / LineageOS 24 GSIs were EROFS-only or unpatched at the time of writing. EROFS needs kernel 5.4+ according to the builders. *Superseded:* Doze-off's ext4 Infinity-X 4.2 A17 GSI appeared on 2026-11-20 and boots, see [the Android 17 section](#android-17-infinity-x-42-a17-gsi--what-it-took-2026-11-21).

### DSU test of the official Android 17 GSI (DP11.261030.003): fails in first-stage init

Even with VNDK v29 + `compatibility_matrix.4.xml` added (`gsi-add-legacy-vndk.sh`), the mirror showed only the boot logo after "Restart". `lsusb` showed `18d1:d00d` (U-Boot fastboot, `product: evb_rk3399`, `U-Boot 2017.09-dirty #glorystar1`). `fastboot reboot` went back to stock Android 10 (DSU is one-shot), and nothing in flash changed.

`/metadata/dbg` was never created (the crash came before `early-init`). `/sys/fs/pstore/console-ramoops-0` showed:
```
init: /system/etc/selinux/plat_sepolicy_and_mapping.sha256 and /odm/etc/selinux/precompiled_sepolicy.plat_sepolicy_and_mapping.sha256 differ
init: Compiling SELinux policy
init: Missing /system/etc/selinux/plat_sepolicy_genfs_202404.cil; skipping
reboot: Restarting system with command 'bootloader'
```
Cause: the vendor's `/vendor/etc/selinux/plat_sepolicy_vers.txt` is `29.0`. The Android 13 GSI has `system/etc/selinux/mapping/{28.0..33.0}.cil`, but Android 17 only has `31.0` and up (`31.0–34.0`, `202404–202604`). With no `29.0.cil`, `secilc` fails, and init's fatal-error handler reboots into the **bootloader**, which on this unit is U-Boot fastboot with the logo on screen. Tip: pstore keeps the console of the failed boot, so it's the first place to look when `/metadata/dbg` is empty.

Even past SELinux, the Android 16+ BPF loader (kernel 5.4 minimum, see above) would be the next problem. **Google's official Android 16/17 GSIs are a dead end on this vendor and kernel.** Community Treble builds that keep the old mappings, VNDKs and BPF patches are the only way above Android 13–14.

### DSU test: LineageOS 23.2 (Android 16 QPR2, Doze-off `lineage_treble` 2026-06-03, VANILLA, ext4)

The image has what the Android 10 vendor needs: `system/etc/selinux/mapping/29.0.cil`, VNDK apexes v28–v34, and the phh/TrebleDroid scripts. It still lacks `compatibility_matrix.4.xml`, which hasn't been a problem so far.

**First boot (only `gsi-prep.sh`):** the logo, a glitchy screen, then black. adb came up as `release=16`, `ro.gsid.image_running=1` (a `user` build, so no `adb root`, but `dmesg` and `logcat` work). Our 240 s watchdog rebooted it back to Android 10 and the logs landed in `/metadata/dbg`. Findings:
- ✅ **`bpf.progs_loaded=1`**: the TrebleDroid BPF patches get past Android 16's kernel 5.4 check on **4.19.111**.
- ❌ **`/data` was never mounted:**
  ```
  init: [libfstab] ReadFstabFromFile(): failed to get active DSU slot: No such file or directory
  init: Could not read default fstab
  vold: Failed to prepare /data/data: Read-only file system
  ```
  Android 11+ reads the DSU slot name from `/metadata/gsi/dsu/active` (and per-slot `/metadata/gsi/dsu/<slot>/lp_metadata`, `install_dir`). **Android 10's DSU installer writes the old flat layout** (`install_status`, `install_dir`, `lp_metadata`, `one_shot_boot`) and no `active`. Without it, libfstab refuses the whole fstab, so there's no `mount_all` and no `/data`. The same line is in the failed Android 17 pstore log. (It didn't stop Google's Android 13 GSI.) Fix: write the missing files on stock Android 10 after the install, see recipe step 7 at the [top](#how-to-reproduce-android-16-and-17).
- ❌ **SurfaceFlinger crash loop:** `Abort message: 'Failed to create a valid texture. [...]:[384,384] ... format:22'` (22 = `RGBA_FP16`). The backtrace: `GaneshBackendTexture` ← `SkiaRenderEngine::mapExternalTextureBuffer` ← `skia::Cache::primeShaderCache`. The shader-cache warm-up makes an FP16 buffer that the Mali-T860 r18p0 blob can't import. Fix: `service.sf.prime_shader_cache=0` (the string is in this surfaceflinger binary). Also, `debug.renderengine.backend=gles` is obsolete on 16 ("Non-threaded RenderEngine not supported"), so use `skiaglthreaded`. Both are added with `EXTRA_PROPS='...' gsi-prep.sh ...`.
- Tip: run `gsi_tool wipe` after a failed DSU test. We rebooted by hand once while the failed Android 17 install was still installed, and it was tried again (into fastboot) before it was removed.

**Second attempt: Android 16 boots.** The image was rebuilt with `EXTRA_PROPS` (`debug.renderengine.backend=skiaglthreaded`, `service.sf.prime_shader_cache=0`) and installed through the DSU app. Then the newer DSU metadata was added by hand on stock Android 10 (as root), in two rounds; the [recipe](#how-to-reproduce-android-16-and-17) does both at once:
1. Before tapping "Restart": `printf dsu > /metadata/gsi/dsu/active`. The boot animation came up (SurfaceFlinger fixed), but `/data` still wasn't mounted: `ReadFstabFromFile(): failed to read DSU LP names`.
2. After the watchdog fallback (the install is then "installed/disabled" with Android 10's flat metadata): `printf "system_gsi,userdata_gsi" > /metadata/gsi/dsu/lp_names` (names taken from the strings in `/metadata/gsi/dsu/lp_metadata`), `gsi_tool enable -s`, `adb reboot`. **No tap on "Restart" needed for later boots.**

Result: **LineageOS `23.2-20260603-UNOFFICIAL-gsi`, Android 16, security patch 2026-05-01**, `boot_completed=1` after **152 s** (first boot). `/data` mounted, `bpf.progs_loaded=1` on kernel 4.19.111, `Mali-T860 OpenGL ES 3.2 r18p0`, 1080x1920, Wi-Fi up, empty crash buffer.

Summary of what an Android 16 Treble GSI needs on this mirror, on top of upstream's Android 13 recipe: (a) a GSI that still ships SELinux `mapping/29.0.cil` + VNDK v29 and TrebleDroid's BPF patches; (b) `service.sf.prime_shader_cache=0` (Mali-T860 can't import the FP16 buffer used to warm up the shader cache); (c) the DSU metadata files Android 10's installer doesn't write: `/metadata/gsi/dsu/active` (`dsu`) and `/metadata/gsi/dsu/lp_names` (`system_gsi,userdata_gsi`).

**Video decoder crash on Android 16 (same bug as upstream report section 9):** setup, Wi-Fi and navigation worked. Opening YouTube rebooted the whole mirror. pstore (`dmesg-ramoops-0`) showed a flood of `mpp_rkvdec ff660000.rkvdec: fault addr 0xfe9e0... status 8b` plus `mpp_iommu_handle` register dumps at the moment playback started. `gsi-prep.sh`'s `zz_dbg.rc` now applies upstream's fix to every test image: `on boot` → `chown cameraserver root /dev/mpp_service`, `chmod 0600 /dev/mpp_service`, so only the camera provider (webcam MJPEG) can reach the VPU and apps fall back to software decoding.

Screen: Android's 60 s timeout puts the panel to sleep, and touch doesn't wake it (no touch-to-wake on this panel; upstream adds `tw_daemon`). For testing: `adb shell input keyevent 224; svc power stayon true`.

**User test of Android 16 (LineageOS 23.2) with the VPU block:** setup, Wi-Fi, touch, audio, **YouTube (software decode, no reboot)**, and webcam photos work. Screen latency is OK. Problems found (from the crash buffer):
- `co.aospa.sense` (ParanoidSense face unlock) crash-loops: `NumberFormatException: For input string: "/dev/video5"`. The external (USB) camera HAL uses device paths as camera IDs and the app expects numbers. Harmless; disable it (`pm disable-user --user 0 co.aospa.sense`).
- The camera app `org.lineageos.aperture` crashes when recording video (`Video frame rate not supported with the requested video quality`). Recording would also pick `OMX.rk.video_encoder.avc`, which needs `/dev/mpp_service` (blocked at that point). Both were solved later, see the table below and [Camera app](#camera-app-use-a-camera2-app-not-camerax).
- The browser `org.lineageos.jelly` crashed once (a ListView adapter bug in its suggestions, an app bug).
- Setup's screen-lock page doesn't show all options on this panel (layout); "Skip" works.

### Mirror fixes for Android 16: `tools/linux/gsi-mirror-extras.sh` (2026-11-21)

Runs after `gsi-prep.sh`; only the GSI image is changed (vendor files are bind-mounted at boot). Build used for the tests below:
```
EXTRA_PROPS='debug.renderengine.backend=skiaglthreaded
service.sf.prime_shader_cache=0' tools/linux/gsi-prep.sh system.img vendor_sepolicy.cil system_mod.img 4096M
tools/linux/gsi-mirror-extras.sh system_mod.img vendor.img .
```
To test a rebuilt image without reinstalling, and keep the guest's userdata, we overwrote the installed DSU image in place from stock Android 10 (as root): `dd if=new.img of=/data/gsi/dsu/system_gsi.img.0000 bs=4M conv=notrunc,fsync`. It's the same size; the file is pinned by gsid, and `/data` is ext4. We compared sha256 with the local image, then ran `gsi_tool enable -s` and `adb reboot`. Later boots took 69–101 s.

| Problem | Cause | Fix | Verified |
|---|---|---|---|
| Webcam mic records silence (upstream) | phh bind-mounts the GSI's `/system/etc/usb_audio_policy_configuration.xml` over the vendor file. It has the same dynamic USB-input profile | Add a 16-bit/48 kHz mono+stereo profile **in the GSI's file** (phh's existing mount carries it) | `dumpsys media.audio_policy`: "USB Device In" has `PCM_16_BIT 48000`. Test video audio track mean −61.6 dB / max −41.8 dB (room noise, not zeros) |
| YouTube reboots the mirror | VP9 via `OMX.rk.video_decoder.*` → rkvdec IOMMU faults | Bind-mount a copy of `/vendor/etc/media_codecs.xml` **without the 9 `OMX.rk.video_decoder.*`** entries (encoder kept) | YouTube plays (software decode); no rkvdec faults |
| Video recording fails in every app | MediaCodec picks `OMX.rk.video_encoder.avc`, which needs `/dev/mpp_service` | `/dev/mpp_service` `0660 cameraserver:camera`: the camera provider (uid cameraserver, supplementary gid camera) and `media.codec` (uid mediacodec, **primary gid camera**) can open it, apps can't. (`cameraserver:mediacodec` didn't work: `vcodec_service: open /dev/mpp_service failed`.) | `screenrecord` → valid H.264 1080x1920; the encoder also works on stock Android 10 |
| Camera app (Aperture) crashes in video mode | CameraX expects a numeric camera ID; the webcam is `/dev/video5` ([details](#camera-app-use-a-camera2-app-not-camerax)) | Use a Camera2 app: **Open Camera** | 8.5 s 1920x1080 H.264 ~22 fps + AAC, correct colours |
| 2592x1944 stills crash the camera provider (upstream) | AOSP external-camera bug (upstream report) | Upstream's one-instruction patch (`tools/patch_external_camera_hal.py`; our vendor lib has the same sha256 `7f97…8efa`, giving `5faf…fc42`), bind-mounted over `/vendor/lib/camera.device@3.4-external-impl.so` | Open Camera 2592x1944 JPEG; the provider PID didn't change |
| Screen sleeps and touch doesn't wake it | No touch-to-wake on this panel | Upstream `device/etc/tw_daemon.sh` as a service (`seclabel u:r:shell:s0`) | Sleep with keyevent 223 → `sendevent` on the eGalax node → `Awake` |
| Fake phone/SIM and face-unlock features; ParanoidSense crash loop | GSI's `/system/etc/permissions/android.hardware.telephony.{gsm,ims}.xml`, `android.hardware.biometrics.face.xml` | `/system/etc/permissions/zz-sats-mirror-unavailable.xml` with `<unavailable-feature>` for telephony.* and biometrics.face. First boot: `pm disable-user` co.aospa.sense, com.android.dialer, com.android.messaging | `pm list features`: 0 telephony/face. Packages disabled. Crash buffer empty |
| Clock 12 h wrong | Setup skipped → timezone `Pacific/Midway` | Pick a timezone in setup/Settings (from adb: `cmd alarm set-timezone Europe/Oslo`) | `date` shows CET |

**Not fixable in the image / still open:** setup's screen-lock page is cut off on this panel ("Skip" works). LineageOS's browser (Jelly) crashed once in its suggestion list (an app bug). CameraX-based camera apps can't record video from the USB webcam ([Camera app](#camera-app-use-a-camera2-app-not-camerax)).

### Feature parity: upstream Android 13 vs. our Android 16

| Upstream Android 13 feature (README "Outcome") | Android 16 (LineageOS 23.2 GSI, DSU) |
|---|---|
| Kiosk lock removed | ✅ (one-sector `odm` rename; doesn't depend on the GSI) |
| Newer Android standalone in `super` | ⏳ DSU only so far. Size: LineageOS 23.2 uses 2726 MiB, room for `system` in `super` is ~2580 MiB (3112 − vendor 228.2 − product 283.6 − odm 19.7 − 1). Removing the VNDK apexes this vendor doesn't use (v28, v30–v34 = 365 MiB; keep **v29**) brings it to ~2361 MiB |
| App store (Aurora) | not tested (expected to work: plain APK). The Doze-off GAPPS variant would add Google Play |
| Screen off after 60 s + tap to wake | ✅ (`mirror_setup` + `tw_daemon`) |
| Camera (USB webcam, MJPEG, no green image) | ✅ stills incl. 2592x1944; ✅ video with Open Camera (new: upstream had no video recording) |
| Microphone / Assist | ✅ profile in place and records non-zero audio. Assist itself not tested |
| Home Assistant dashboard (Fully), doorbell, screen off from HA | not tested (app/HA level; adb `input keyevent 223/224` works) |
| adb over Wi-Fi persistent | not set up. **Note:** a LineageOS `user` build has no `adb root`. `gsi-prep.sh` sets `ro.adb.secure=0`, so adb over the network would be unauthenticated (shell, not root) |
| Hardware video decode disabled | ✅ (only decoders hidden; the **hardware encoder works**) |
| No Google Play services | same (VANILLA); a GAPPS build exists |
| Boot logo | same (lives in `boot`, independent of the GSI) |
| — | new on 16: Bluetooth on (BLE), accelerometer + gyroscope (MPU6500, the only real sensor; the light sensor and compass the HAL lists are fake and hidden by `gsi-mirror-extras.sh`, see [display.md](display.md#sensors-that-affect-the-display)), security patch 2026-05-01 |

### Hardware self-test with CTS Verifier (optional)
Google's CTS Verifier (the APK matching the Android version, here 16.1_r5) walks through manual hardware tests (camera, audio, sensors, Wi-Fi, BT, ...) and can save a report. It needs permissions that can only be granted from a computer; without them it just jumps to the "All files access" screen in Settings:
```sh
adb install -r -g CtsVerifier.apk
P=com.android.cts.verifier
adb shell appops set $P MANAGE_EXTERNAL_STORAGE allow
adb shell appops set $P android:read_device_identifiers allow
```
Tests for hardware the mirror lacks (telephony, NFC, fingerprint, face, GPS, proximity) can be skipped. Expected failures here are only those, plus video in apps using CameraX (see the camera notes).
Some tests (Battery Saver, Bluetooth) crash with `NoSuchMethodError` because they call internal test APIs that Android blocks for normal apps (logcat: `hiddenapi: Accessing hidden method ... api=blocked,test-api`). Allow them while testing and restore the default afterwards:
```sh
adb shell settings put global hidden_api_policy 1     # while testing
adb shell settings delete global hidden_api_policy    # afterwards
```

### Mirror-specific tuning (gsi-mirror-extras.sh, "v2" first-boot block, 2026-11-21)
What the device is (a mains-powered, wall-mounted 21.5" portrait touch panel without modem, battery, NFC, GPS, light sensor, compass or proximity sensor) decides what is worth keeping. Applied live on the LOS23 test boot and added to the script:

| Change | Why | How |
|---|---|---|
| Window/transition animations off, animators 0.5x | No zoom/slide effects; the Mali-T860 drops frames on them. Animators kept at 0.5x so progress spinners still move | `settings put global window_animation_scale 0` (+ `transition_animation_scale 0`, `animator_duration_scale 0.5`) |
| No blur | Blur (notification shade, recents) is expensive on Mali-T860 | `settings put global disable_window_blurs 1`; in the image `ro.surface_flinger.supports_background_blur=0` and `ro.sf.blurs_are_expensive=1` in `/system/product/etc/build.prop` (product is loaded last and overrides `/system/build.prop`) |
| No doze / ambient display | SystemUI's DozeService kept running with the backlight at 0 while "asleep" (`mWakefulness=Dozing`). An LCD has nothing useful to show | `settings put secure doze_enabled 0`, `doze_always_on 0`. Touch-to-wake still works: `tw_daemon` wakes from any state that is not Awake |
| Hide the light sensor and compass | Not fitted; only the MPU6500 is real ([display.md](display.md#sensors-that-affect-the-display)). Auto-brightness never gets a lux value | `<unavailable-feature>` `android.hardware.sensor.light` / `.compass`; auto-brightness forced off |
| Disable SIM/carrier/NFC helper apps | No modem, no NFC | `pm disable-user` on com.android.stk, cellbroadcastreceiver, emergency, simappdialog, imsserviceentitlement, iwlan, me.phh.qcrilam, ons, telephony.qns, mediatek.incallservice, carrierdefaultapp, calllogbackup, apps.tag, se (reversible with `pm enable`) |

#### Camera app: use a Camera2 app (not CameraX)

LineageOS's own camera app (Aperture, built on CameraX) is disabled by the v2 first-boot block. It can take photos, but video crashes because CameraX expects a numeric camera ID and the Android 10 external webcam HAL uses device paths (`EncoderProfilesProviderAdapter: Camera id is not an integer: /dev/video5`; an app/vendor mismatch, not fixable in the GSI); worse, once video mode has been selected it remembers it and crashes on every start. **Install a Camera2-based app instead**, e.g. Open Camera (F-Droid `net.sourceforge.opencamera`, tested with versionCode 96), which records 1080p H.264 with sound from the webcam. Any app that uses Camera2 directly (not CameraX) should work; apps that use CameraX for video will not.

Not changed on purpose: `com.android.phone`/telecom and the telephony providers (system services depend on them), `android.hardware.camera.front` (video-call and Home Assistant apps need a front camera; the webcam faces the user). Doze/app-standby limits don't matter: the mirror always reports AC power, so device idle never kicks in.

### Other Android versions (status 2026-11-21)
- **Android 14, LineageOS 21** (`lineage-21.0-20261109-UNOFFICIAL-arm64_bvN`, userdebug, UQ1A, patch 2026-11-01): offline check GO for a DSU test. Has `mapping/29.0.cil`, VNDK v28–v33, matrices 4–8, and the classic `bpfloader` (no kernel ≥5.4 requirement). Needs the same `service.sf.prime_shader_cache=0`. Risk: Android 14's bpfloader writes `bpf_jit_enable` itself and the kernel has no BPF JIT. Size after unsharing is 3067 MiB; dropping VNDK v28 and v30–v33 brings it to ~2413 MiB. **Not booted: we skipped it in favour of Android 17, but it looks likely to work — worth testing by someone who wants Android 14 (e.g. as a fallback if Android 16/17 misbehave).** A prepared image is reproducible with `gsi-prep.sh` (EXTRA_PROPS `service.sf.prime_shader_cache=0`) + `gsi-mirror-extras.sh`.
- **Android 17: boots** (2026-11-21) — Doze-off's Infinity-X 4.2 A17 Treble GSI (CP2A.260605.016, patch 2026-11-01) as a DSU guest, after a loader fix. Google's own A17 GSI stays a NO-GO (no `29.0.cil`). Details in the next section and [android17-feasibility.md](android17-feasibility.md).
- `gsi-prep.sh` fixes made while preparing LOS21: replaced files keep their real mode (the old `sif mode 0100$mode` was rejected by debugfs for 4-digit modes, leaving 0644); the build.prop and typepermissive steps tolerate images that already have those values.
- Script changes 2026-11-22: `gsi-prep.sh` defaults to input + 512M and refuses to shrink, `resize2fs`/`e2fsck` errors are fatal, and it also makes every type in `system_ext_sepolicy.cil` permissive (Bluetooth fix, see known issues). `gsi-mirror-extras.sh` steps 7 (phh render-engine/blur switches) and 8 (Wi-Fi awake, see the [wall-panel doc](wall-panel-power-wake.md#1-keep-wi-fi-fully-active-with-the-screen-off)). `gsi-add-legacy-vndk.sh` keeps file modes correctly; `build-wifi-rro.sh` no longer dies of SIGPIPE in `yes |`; `feature-check.sh` exits 0 on success.

## Android 17 (Infinity-X 4.2 A17 GSI) — what it took (2026-11-21)

Recipe: see [How to reproduce](#how-to-reproduce-android-16-and-17) (Android 16 steps plus `debug.hwui.renderer=skiagl`, **`gsi-a17-bpf-fix.sh`** and an empty `/metadata`). First successful boot: 166 s to `boot_completed`.

What went wrong on the way, in order (each one stops the boot; the 240 s watchdog brought it back to Android 10 every time):

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Watchdog; `aconfigd_system: failed to copy ... system.package.new: StorageFull` | `/metadata` is only **11 MB** and was 98% full of our own earlier debug logs (`/metadata/dbg.*`). Android 15+ keeps its feature-flag storage in `/metadata/aconfig` | Archive and delete old `/metadata/dbg*`; also delete `/metadata/aconfig/*` (Android 16's flag maps; each system rebuilds its own). **Keep `/metadata` nearly empty** |
| 2 | Watchdog; `netd` aborts in a loop (`DnsBpfHelper: init: No such file or directory`) | `NetBpfLoad: Android 25Q4 requires kernel 5.10.` → with the real kernel version and the stock loader nothing gets loaded | see 4–6 |
| 3 | `reboot,netd1shot-fail` after setting `persist.sys.phh.traffic_indicator_fallback=false` ("pretend 5.10") | Loader now tries, but stops the whole object list at the first object whose BTF the kernel rejects (`[5] Invalid kind:14` = BTF_KIND_VAR, needs 5.2) | patched loader (below) |
| 4 | `btf__load_into_kernel retry failed`, `Failed to create maps` | Android 17's NetBpfLoad treats a BTF rejection as fatal | patch 1: drop the BTF handle and continue → maps are created without BTF (`btf:0 -> N`) |
| 5 | `offload.o is on device X, while we are on device Y` + abort | Anti-tamper check: objects must be on the loader's filesystem; our copy is bind-mounted from `/system` | patch 2: NOP the branch |
| 6 | `bpf_create_map[tether_dev_map] ... errno:22` with "pretend 5.10" | DEVMAP_HASH needs 5.4; with a fake 5.10 the loader doesn't skip it | `persist.sys.phh.traffic_indicator_fallback=true` (real 4.19), the loader then skips 5.x-only maps/programs |
| 7 | `Kernel eBPF JIT failure ... ret=-95` | API ≥ 36 rejects programs the kernel didn't JIT; our kernel has no `CONFIG_BPF_JIT` (interpreter only) | patch 3: accept non-JIT programs, as Android ≤ 15 did |
| 8 | Boot completes, but launcher/contacts/media crash: `SQLITE_CANTOPEN` | `vold: ... /data/data already has a different encryption policy`: the DSU userdata kept FBE keys from the failed attempts | from Android 10: `gsi_tool wipe-data`, then `gsi_tool enable -s` + reboot |

The patches (`tools/linux/patch-netbpfload-a17.py`, 5 instructions, each verified against the expected original) go into a copy of NetBpfLoad at `/system/etc/mirror/netbpfload` (label `bpfloader_exec`), bind-mounted over `/apex/com.android.tethering/bin/netbpfload` in `on post-fs-data` — the APEX itself is untouched, so nothing has to be re-signed. Timing matters: an `on property:apexd.status=activated` trigger fires too late (property triggers queue behind `load-bpf-programs`).

Debugging tips that made this possible: `NetBpfLoad` logs mostly to `/dev/kmsg`, where the kernel rate-limits it (`netbpfload: 75 output lines suppressed`) — write `on` to `/proc/sys/kernel/printk_devkmsg` from a root script (an early-init `write` didn't stick). `adb root` does not work on this A17 build, so everything has to be collected by the boot itself. Doze-off's loader patch also has a 45 s fail-safe that sets `bpf.progs_loaded=1` even when nothing loaded, so `bpf.progs_loaded=1` proves nothing — check `ls /sys/fs/bpf/netd_shared` (46 entries when it works).

#### Android 17 user test (2026-11-22)
- Works: boot, touch, Wi-Fi (connects at 585 Mbit/s link speed), YouTube playback, sound. Display runs at a constant 60 Hz (the panel only has 60 Hz).
- ADB works without extra setup once Developer options are enabled.
- No Play Store (VANILLA build). Open Camera (F-Droid, `net.sourceforge.opencamera`, versionCode 96) installs with `adb install`. Aperture is disabled by the v2 first-boot block.
- The "Infinity" menus in Settings are not part of Android 17. They come from the custom ROM: Project Infinity X, built on LineageOS. They include LineageParts, AxThemeStore and GameSpace. Nothing on the mirror needs them.

#### Android 17 known issues (2026-11-22)
- **Built-in browser (WebView 156) can't play H.264 video. VP9 plays.** The test page shows `<video>` H.264 → `PipelineStatus::DECODER_ERROR_NOT_SUPPORTED` (MediaError 4). WebView never even creates a MediaCodec, even though `MediaSource.isTypeSupported` and `canPlayType` say "probably". VP9 decodes in software inside the browser engine and plays, so YouTube works. Sites that only send H.264, such as bt.no's video player, fail. The H.264 decoder itself is fine: Firefox (Fennec, F-Droid) creates `c2.android.avc.decoder` and plays the same file, so the cause is WebView's video path. Cause, found later: Chromium refuses OS software decoders for clear H.264 (see the follow-up below). Workaround: use Firefox for web video. The Home Assistant app also uses WebView, so H.264 camera streams in a dashboard are likely to fail too; MJPEG still works.
- **Bluetooth crash-loops on the first A17 image; fixed in `gsi-prep.sh` for the next build (not yet re-tested on the device)** (com.android.bluetooth aborts in `FetchAudioProvider`, client_interface_aidl.cc:192). Cause: phh's system Bluetooth audio HAL runs in the `hal_audio_sysbta` domain, which is declared in `system_ext_sepolicy.cil`. `gsi-prep.sh` only makes the types in plat and vendor permissive, so this one domain stays enforcing. The kernel then refuses `open` on `ashmem_libcutils_device` and the FMQ gets no memory. Fix: `gsi-prep.sh` now appends `(typepermissive …)` for every type in `system_ext_sepolicy.cil`. Fallback on an old image: set `persist.bluetooth.system_audio_hal.enabled=false` and `persist.bluetooth.bluetooth_audio_hal.disabled=true` (removes A2DP), or turn Bluetooth off.
- **Open Camera 1080p recording stutters**: the H.264 encoder runs in software, because `/dev/mpp_service` only belongs to the camera provider (the VPU workaround). 720p is smoother.

#### Android 17 follow-up (2026-11-22, clean image `gsi-prep` + `gsi-mirror-extras` + `gsi-a17-bpf-fix`)
- **Checked on the device after the clean rebuild:** 0 crashes at boot. `debug.renderengine.backend=skiaglthreaded`, blur off. Both Wi-Fi overlays (`com.android.shell:MirrorWifiSusp`/`MirrorWifiPno`) are enabled and `wifi_keepawake` is running. **Bluetooth turns on with no crash and no enforced SELinux denial**, thanks to the `system_ext` typepermissive fix. Apps and the Wi-Fi setup in the existing DSU userdata survived the `dd` re-install, with no `wipe-data` needed.
- **phh overrode our graphics props:** `phh-prop-handler.sh` deletes `debug.renderengine.backend` when `persist.sys.phh.sf.renderengine.backend` is empty, and its `persist.sys.phh.sf.background_blur=kawase` default turns blur back on. Fixed in `gsi-mirror-extras.sh` step 7 and the first-boot v3 block.
- **Why H.264 fails in WebView/Chromium:** `media/gpu/android/media_codec_video_decoder.cc` (`GenerateSupportedConfigs`). For codecs that Chromium counts as built in, it accepts an OS **software** MediaCodec decoder only for encrypted content, unless the feature `AllowMediaCodecSoftwareDecoder` is enabled. `MediaCodecUtil.isSoftwareCodec()` counts every `c2.android.*` decoder as software. The mirror has no usable hardware decoder, because the `OMX.rk.video_decoder.*` entries are removed (VPU workaround). So H.264 falls through to an error. VP9 decodes in Chromium itself (libvpx), which is why it works.
  - **Verified fix in Cromite 153:** write `_ --enable-features=AllowMediaCodecSoftwareDecoder` to `/data/local/tmp/chrome-command-line`, run `adb shell am set-debug-app --persistent org.cromite.cromite`, and enable `chrome://flags/#enable-command-line-on-non-rooted-devices`. After that it uses `c2.android.avc.decoder` and plays H.264.
  - **System WebView (Jelly, Home Assistant, Fully):** not solved yet. WebView reads `/data/local/tmp/webview-command-line` only on debuggable devices or for debuggable apps. `ro.debuggable` stays 0 at runtime: `ro.debuggable=1` in `/system/build.prop` **and** in `/system/product/etc/build.prop` are both overridden (`ro.build.type=user`, `ro.force.debuggable=0`). `am set-debug-app` doesn't help, and the feature is not in WebView DevTools' flag list.
  - **Workarounds:** Firefox (Fennec) uses MediaCodec without this rule. Cromite needs the flag above.
- **Graphics performance (Settings, 12 scroll swipes, `dumpsys gfxinfo`):**

  | Render size | Janky frames | p50 / p90 / p99 |
  |---|---|---|
  | 1080x1920 (native) | 19.6 % | 15 / 29 / 46 ms |
  | 720x1280 (`wm size 720x1280; wm density 213`) | 8.9 % | 15 / 22 / 36 ms |

  The misses are GPU-side ("slow issue draw commands", missed frame deadlines). The Mali-T860 fill rate at 1080p is the limit, and 720p roughly halves the jank. (Correction 2026-11-23: with the default Boosted colour mode the GPU, not the VOP, did the scaling, because every layer was GPU-composited; see "Colour mode and GPU tuning" below.) Revert with `wm size reset; wm density reset`.

#### WebView H.264 solved: keep the hardware H.264 decoder (2026-11-22)
- `gsi-mirror-extras.sh` now **keeps `OMX.rk.video_decoder.avc`** by default (`MIRROR_HW_DECODERS`, default `avc`; `MIRROR_HW_DECODERS=""` restores the old remove-all behaviour). All other `OMX.rk.video_decoder.*` entries, including the VP9 one that panics the kernel, stay removed.
- `/dev/mpp_service` is still `0660 cameraserver:camera`. That's enough, because the vendor OMX service (`vendor.media.omx`, user `mediacodec`) already has the supplementary group `camera`.
- **Result on Android 17 (WebView 156, Jelly):**
  - Chromium creates `OMX.rk.video_decoder.avc` (`cr_MediaCodecBridge`). The 640x360 H.264 test ran at 29.5 fps with **0 dropped** frames over 19 s, and the picture is correct.
  - bt.no's video player works.
  - No `iommu`/`rkvdec` faults in dmesg.
  - ACodec logs `setPortMode on output to DynamicANWBuffer failed w/ err -1010` (as upstream saw on Android 13), then falls back and renders fine.
- VP9 (YouTube) still decodes in software inside Chromium (libvpx), and other apps fall back to `c2.android.*`.

See [android-version-comparison.md](android-version-comparison.md) for the measured Android 10/13/16/17 comparison and the recommendation.

## Original Mentra app on Android 16 (2026-11-22)
- The kiosk APK (`com.mentra.launcher` 1.2.0, minSdk 29, targetSdk 31) installs as a normal user app on the A16 GSI (`adb install`). Without `su` it cannot make itself device owner, so no kiosk lock.
- It registers as a HOME app. Keep the normal launcher as Home with `cmd package set-home-activity com.android.launcher3/.uioverrides.QuickstepLauncher`.
- It shows the language picker, then **crashes** on the BLE pairing screen: `SecurityException: Need android.permission.BLUETOOTH_CONNECT` from `BluetoothManager.openGattServer`. The app targets SDK 31 but never declares the Android 12 Bluetooth permissions (on the stock A10 the old `BLUETOOTH` permission was enough). `pm grant` cannot grant an undeclared permission.
- **Fix (private, not in the repo):** decode with apktool (`d -s`, code untouched), add `BLUETOOTH_CONNECT`, `BLUETOOTH_ADVERTISE` and `BLUETOOTH_SCAN` to the manifest, rebuild, zipalign, sign with an own key. Then `pm grant` those three plus location/camera/mic, and `appops set com.mentra.launcher SYSTEM_ALERT_WINDOW allow` (otherwise A16 blocks its foreground service from bringing the activity back after the language restart: "Background activity launch blocked").
- Result: BLE advertising and the GATT server start; the screen says "Download the Mentra app … or go to 'Rflex setup'", with "Set up manually" leading to a Wi-Fi picker. `api.mentra.co` still answers (`/health` 200, Nov 2026), and `mentra.co` redirects to SATS Online. Pairing with the SATS Online phone app and login: **not tested yet**.
- Open question: after login the launcher downloads the actual training app (`com.mentra.fitness.screen`). Without device owner, that install may need a confirmation prompt or fail.

## Webcam presence detector: built, NOT yet tested (2026-11-22, follow up!)
- Goal: wake the screen when someone moves in front of the mirror while it is off. **A dark room means the owner is asleep, so it must not wake then.**
- No root on the A16/A17 GSIs (`ro.debuggable=0`, no `su`), so instead of the root V4L2 daemon from `optimization-ideas.md` (section A) a small Android app was built: `tools/presence/` (package `org.sats.mirror.presence`, plain Java, built in a podman container like `build-wifi-rro.sh`; see its README).
- Design: a camera foreground service opens the webcam through Camera2 at low resolution and a few fps. It computes mean brightness (below a threshold = dark = never wake) and frame differencing on a coarse grid against a running-average background. It ignores the first seconds after screen-off (the light change from the panel looks like motion), wakes the screen on N consecutive motion frames, and releases the camera when the screen is on.
- Status: installed and running on the A16 DSU guest (2026-11-22). Grants needed (no root): `pm grant` CAMERA + POST_NOTIFICATIONS, `appops set org.sats.mirror.presence TURN_SCREEN_ON allow` and `... SYSTEM_ALERT_WINDOW allow`. Debug: `adb logcat -s MirrorPresence`.
- Findings:
  - The external camera HAL's YUV_420_888 buffers come back **all zeros** at 320x240/640x360 on the GSI; the JPEG (BLOB) stream works. So the app takes 320x240 JPEG and decodes it with `inSampleSize=2` into a 32x24 block grid.
  - The HAL can't go below 5 fps at 320x240 ("cannot reach fps 3! Will do 5"); the app analyses ~1.8 fps.
  - Detection: dark gate at mean luma < 30 (never wake); a block counts as changed at |cur − bg·gain| > 18 with exposure-gain compensation; ≥ 10 changed blocks is a hit, 2 hits in a row wake the screen; > 60 % changed at once = lighting change, ignored. Ignores 8 s after screen-off, 10 s cooldown.
  - Wake: `SCREEN_BRIGHT_WAKE_LOCK|ACQUIRE_CAUSES_WAKEUP` works on A16 ("Waking up from Dozing … MirrorPresence:wake").
  - A15+/A16 won't start a camera foreground service from BOOT_COMPLETED. Workaround: the receiver opens the app's activity (allowed by the SYSTEM_ALERT_WINDOW appop), which starts the service and moves itself to the back. Verified via package update, **not across a real reboot**.
  - Cost with the screen off: ~13.5 % of one core in total (app 2.5 %, external camera provider 8.8 %, cameraserver 2.2 %) ≈ 2 % of the SoC. App PSS 26 MB.
  - At rest: 0–2 changed blocks per frame over 3.5 min, no false hits. Room luma with lights on ~130.
  - **Two unexplained wakes** during the agent's test (300–400 blocks changed, luma 132 → 141): maybe a person or a light change. Change masks are logged from now on to tell them apart.
- **Memory leak in the vendor's external camera HAL (found 2026-11-23, important):** after a night with the screen mostly off (camera streaming 320x240 JPEG at 5 fps), `android.hardware.camera.provider@2.4-external-service` held **~547 MB** (all native heap) and the presence app 155 MB; Free RAM on A17 fell from ~2.4 GB to 1.85 GB. The HAL grows **~1 MB/min (~1.5 GB/day, ~3–4 kB per frame)** while streaming, and the memory is **not freed when the camera is closed** (force-stopping the app left it at 546 MB). Only a restart of the HAL process frees it, which needs root or a reboot (and on DSU every reboot drops to A10). The leak is in the vendor HAL (Android 10 vendor, MJPEG → hardware decode → software JPEG re-encode path), so the Mentra app's camera use probably leaks the same way. The presence app was stopped on 2026-11-23 07:12. Options: (a) take single frames every few seconds instead of a 5 fps stream (≈10× less leak, still not zero); (b) **read the webcam directly via the USB host API (UVC from userspace) and bypass the HAL entirely**; (c) a root V4L2 daemon once the image is installed permanently with su; (d) an mmWave sensor in Home Assistant instead. Check whether the leak also happens on A16, and with the Mentra app's camera use.
- **Leak root cause and fix (2026-11-23, A17):** it is a true leak, per JPEG encode, not allocator retention. The HAL (an AOSP Android 10 `ExternalCameraDeviceSession` with Rockchip's MPP MJPEG decoder added) re-encodes every BLOB frame with libjpeg in `OutputThread::encodeJpegYU12()`, which calls `jpeg_create_compress()` but never `jpeg_destroy_compress()` (same in the AOSP android10 source; the vendor library does not even import it). Each encode leaks libjpeg's permanent pool, ~2.8 KB; a JPEG frame is encoded twice (picture + thumbnail), so ~5.5 KB per frame, independent of resolution. Measured on a freshly restarted HAL with a small bench app (`tools/presence/bench/`): JPEG 300 frames +1.66–1.70 MB, JPEG without thumbnail +0.84 MB, YUV +0.03 MB, PRIVATE −0.04 MB, 20 open/close +0.08 MB. Leaked chunks are never freed, so nothing can shrink. Fix in the app: `stream=2` (default) renders the camera into a SurfaceTexture and computes the block means on the GPU, so the HAL never encodes; HAL + cameraserver CPU halves too. JPEG fallback now requests no thumbnail.
- **Reclaiming without root:** `adb shell setprop ctl.restart vendor.camera-provider-2-4-ext` works on the A17 GSI (shell SELinux domain is permissive), restarting the HAL with ~1.5 MB and the camera listed again after a few seconds. The HAL has `oom_score_adj -1000`, so lmkd/OOM never kill it.
- **False wakes fixed (2026-11-23, tested with the lens covered by a cover that lets light through, plus the ceiling light):** (1) after a lighting change (> 60 % of blocks changed), hits are ignored for 3 s while the background settles; (2) a frame whose mean brightness moves > 30 % from the background also counts as a lighting change; (3) `ignoreSec` default raised from 8 to 15 s (the panel's own fade after screen-off woke it at 8.3 s). Retest: the ceiling light switched on and off, no wake. Remaining limit: a cover that isn't light-tight (luma ~60–65 vs `darkLuma` 30) still lets a moving shadow wake it.
- **TODO (follow up):** test with a real person in front after the screen sleeps, in daylight and lamp light; check that it stays off in a dark room and with the lens covered; tune thresholds; check that it survives reboot/boot start and doesn't block Open Camera or the Mentra app (both use the same webcam); measure power/CPU over a night; then decide whether to put it in the image. Alternative if it's unreliable: an mmWave sensor in Home Assistant.

## Decision: render at 720p (2026-11-22) — superseded 2026-11-23: back to native 1080p
**Update 2026-11-23:** after the Natural colour mode and GPU tuning (see "Colour mode and GPU tuning"), the owner tested 1080p in real use and found it very smooth; native 1080p is the default again (first-boot block v6 runs `wm size reset; wm density reset`).

The owner considers 720p (`wm size 720x1280; wm density 213`) more than good enough: no HD content is planned, and if there is, quality doesn't matter. It is now the default for new images: `gsi-mirror-extras.sh` first-boot block v4 sets 720x1280 @ 213 dpi, all animations off and disables the unneeded bundled apps. Not yet in an image on the device. To do: re-measure jank and RAM on A16/A17 at 720p with density 213; the A16 720p run on 2026-11-22 used density 160 and is invalid).

### Mentra follow-up on Android 17: the training app runs (2026-11-22, late)
- On A17 the launcher's "Software update" page offers two downloads: **"Mentra App" v1031170** and **"Launcher" v1030253**. Its install step fails on Android 12+: `Targeting S+ (version 31 and above) requires that one of FLAG_IMMUTABLE or FLAG_MUTABLE be specified when creating a PendingIntent` (the PackageInstaller callback). On the stock A10 it installed silently as device owner.
- Second private patch of the launcher (same own key, so its data is kept): `targetSdkVersion` 31 → 30 (avoids the PendingIntent rule; the old BLUETOOTH permissions then work too), plus `REQUEST_INSTALL_PACKAGES` and `android:debuggable="true"`. Debuggable makes `run-as com.mentra.launcher` work, so the download can be copied out: `adb exec-out run-as com.mentra.launcher cat files/app_installer.apk > app.apk`.
- The download is the real training app: **`com.mentra.fitness.screen` 1.22.0** (versionCode 1031170, 81 MB, minSdk 24, targetSdk 33, signed "CN=Mentra Fitness Screen, O=Mentra, Budapest"). It is installed **unmodified** with `adb install`; grant CAMERA, RECORD_AUDIO, BLUETOOTH_CONNECT/ADVERTISE/SCAN, ACCESS_FINE_LOCATION with `pm grant`. Activity: `com.mentra.rflex.presentation.page.splash.SplashActivity`.
- It starts and shows **"Log in to your SATS Online account"**. Login, workouts, camera/mirror features: to be tested by the owner.
- The APKs stay private (`archive/mentra-app/`), never in the repo.
- 2026-11-23: **login works** (SATS Online account, the program catalogue loads; premium programs ask for an upgrade). Workouts and the camera/mirror features are still to be tested.
- **Launcher update fetched** (2026-11-23) the same way: tap "Install" on "Launcher", then `run-as … cat files/app_installer.apk`. It is **`com.mentra.launcher` 1.6.0** (versionCode 1030253, 19 MB, minSdk 29, targetSdk 31), signed with the same Mentra Launcher certificate as the original 1.2.0 (CN=Mentra Launcher, Budapest). Compared with 1.2.0 it now **declares BLUETOOTH_CONNECT/ADVERTISE/SCAN** (so Mentra fixed the Android 12 Bluetooth crash themselves); otherwise the same permissions, and still no `REQUEST_INSTALL_PACKAGES`, so its own updater can't install on a normal Android 12+ either. Its self-update to 1.6.0 did nothing on the device (our 1.2.0 is re-signed with our key: signature mismatch).
- **Done 2026-11-23: swapped to the unmodified 1.6.0.** `pm uninstall com.mentra.launcher`, `adb install` 1.6.0, `pm grant` BLUETOOTH_CONNECT/ADVERTISE/SCAN, ACCESS_FINE/COARSE_LOCATION, CAMERA, RECORD_AUDIO, POST_NOTIFICATIONS; `appops set … SYSTEM_ALERT_WINDOW allow` and `WRITE_SETTINGS allow`; Home re-pinned to Launcher3 with `cmd package set-home-activity`. It starts without crashes, asks for the language once, then hands over to the training app, which stayed logged in. The training app talks to the launcher via broadcasts (`com.mentra.launcher.action.GET_BLUETOOTH_CONNECTION`, `DO_SLEEP_MODE`, `NOTIFY_NEW_BRIGHTNESS`, `NOTIFY_WIFI_CONNECTION_STATE`, `DO_INSTALL_UPDATES` …), so the launcher is needed for the phone link (BLE), sleep mode and brightness. Phone pairing over BLE is not tested yet. Updates from Mentra/SATS are not expected (the app versions on the server are old and the product is discontinued), so installing future updates by hand is not a real concern; the installed versions are treated as final. Original reasoning: and `adb install` the **unmodified, Mentra-signed 1.6.0** (grant the Bluetooth/location/camera permissions with `pm grant`). That removes the debuggable app (a small local risk: `run-as` gives adb access to its data, including the token) and any patching. App updates would then be fetched by hand (or by a temporarily patched copy) and installed with `adb install`.

## Keeping Android 17 across reboots (sticky DSU) (2026-11-23)
By default we boot the guest with `gsi_tool enable -s` (one-shot), so every reboot or power cut returns to stock Android 10. Without `-s` the guest stays. Nothing in flash changes, only two small files in `/metadata/gsi/dsu/`.

**Enable (stock Android 10, as root):**
```sh
adb root
adb shell 'rm -f /metadata/dbg/*; rm -rf /metadata/aconfig/*; gsi_tool enable'   # no -s
adb reboot
```
`active` (`dsu`) and `lp_names` (`system_gsi,userdata_gsi`) from recipe step 7 must already be there; `gsi_tool enable` doesn't touch them.

**What it writes**, per AOSP `system/gsid` (`gsi_service.cpp` `ReenableGsi`/`SetBootMode`, `libgsi.cpp` `CanBootIntoGsi`; same logic in android10-release and main) and checked on the device:
- `install_status` = `0`, and `one_shot_boot` is deleted. (`-s` writes `one_shot_boot` = `1`; first-stage init then sets `install_status` to `disabled` on the way into the guest.)
- First-stage init (Android 10's, from the boot image) treats a number as a boot-attempt counter: `0` → writes `1` and boots the guest. `kMaxBootAttempts` is **1**.
- In the guest, `gsid run-startup-tasks` (`on boot` in `gsid.rc`) sees the counter and writes `ok`. From then on, every boot goes into the guest.
- **Automatic fallback** only covers a guest that dies **before `on boot`**: the status is still `1`, and the next boot gives "exceeded max boot attempts" and goes to Android 10. The file then stays `1`, and stock `gsi_tool enable` refuses ("not currently disabled"), so run `gsi_tool disable` first, then `gsi_tool enable`.
- **Caveat:** `ok` is written early, long before `sys.boot_completed`. A guest that hangs or crash-loops *after* `on boot` is not caught. The image's boot watchdog (`watchdogd-gsi`) then just reboots back into the same guest. Use one of the escapes below.
- On stock Android 10, `gsi_tool status` says `disabled` even after enable (its `isGsiEnabled` only accepts `ok`). The guest's `gsi_tool status` says `running / installed / enabled`.

**Escape / restore to stock Android 10** (keeps the DSU images and the guest's data):
1. From the guest, **no root needed**: `adb shell gsi_tool disable`, then `adb reboot`. gsid allows `disableGsi` for `AID_SHELL` as long as the slot name doesn't end in `.lock` (ours is `dsu`). Tested. It also works while the guest is crash-looping, as long as adbd comes up (its key is in the guest's userdata).
2. From stock Android 10, as root: `gsi_tool disable` (writes `disabled`).
3. If the guest won't come up at all: first-stage init skips DSU in recovery mode. From the recovery shell, mount `/metadata` and `echo disabled > /metadata/gsi/dsu/install_status`. Android 10's fastbootd also has `fastboot gsi disable`. *Not tested here.* U-Boot's fastboot (`18d1:d00d`) has no `gsi` command, and maskrom plus the backup is the last resort.
4. Back to sticky later: the **Enable** commands above. After a `disable`, the status is `disabled`, which `gsi_tool enable` accepts.

**Test, 2026-11-23** (Infinity-X 4.2 A17 guest with the user's data: logged-in training app, launcher 1.6.0, Home pinned to Launcher3, presence app, Firefox/F-Droid/Aurora/Open Camera, Wi-Fi configured):

| Step | Result |
|---|---|
| `gsi_tool enable` on Android 10 → `adb reboot` | A17, `boot_completed` after 79 s (`adb reboot` to done) |
| sticky `adb reboot` #1, #2 | A17 both times (117 s, 78 s) |
| `gsi_tool disable` as shell in A17 → reboot | stock Android 10 in 32 s, its own Launcher3 in front; `install_status` = `disabled`, images untouched |
| `gsi_tool enable` again → reboot, then one more reboot | A17 both times (117 s, 59 s) |

After every A17 boot: same 7 user apps, the training app (`MainActivity`, still logged in) in front, Home still Launcher3, Wi-Fi reconnected with internet, and the presence app's camera foreground service started by itself (BootReceiver). `/metadata` stayed at ~5 MB used of 11 MB: the image's debug logger (`/metadata/dbg`) rotates at ~4.4 MB, and aconfig is rebuilt each boot. **Not tested:** a real power cut (pull the plug while A17 is running and while it boots), and the escape from a guest that hangs after `on boot`.

#### Why A17 boots alternate between slow and less slow: odsign vs. keymaster 3 (2026-11-23)
- **Cause:** keystore2 protects odsign's keys with a boot-level key. Its root, the level-zero HMAC key, must carry `MAX_USES_PER_BOOT` (or `EARLY_BOOT_ONLY`) as a TEE-enforced tag. The vendor's keymaster@3.0 doesn't report it, so keystore2 regenerates that key on **every** boot (`get_level_zero_key: required param … MaxUsesPerBoot(1) absent`). On the next boot, last boot's odsign keys can't be decrypted (`super_key.rs … Decryption failed`, odsign: `Signature of public key did not match` → `Failed to sign public key`). odsign then deletes `/data/misc/apexdata/com.android.art/dalvik-cache` and its HMAC key. The boot after that starts clean, and odrefresh recompiles everything. No property fixes this: `ro.keystore.boot_level_key.strategy` can't help, because keymaster 3 enforces neither tag.
- **Cost, measured** (two consecutive sticky boots):
  - *Compile boot:* init waits for `odsign.key.done` for 58.7 s. dex2oat runs from 17 s to 75 s, zygote starts at 76.5 s, and the boot animation ends at 102.8 s.
  - *Wipe boot:* odsign takes ~1.5 s and sets `odsign.verification.success=0`, and zygote starts at 19.5 s. There is no usable boot image: the one on `/system` is built for the userfaultfd GC, which 4.19 lacks (`read barrier state mismatch`). So `system_server` needs 30.5 s instead of 21.7 s, and the boot animation ends at 66.5 s. Each swap also invalidates the apps' runtime app images (`Boot image checksum mismatch`).
  - `/data/misc/odrefresh/compilation-log.txt` (world-readable) shows one line per compile, with trigger 1 and exit 80.
- **Fix (installed 2026-11-23 via `gsi-update.sh install`):** `tools/linux/gsi-a17-odsign-fix.sh <img>` adds `/system/etc/init/zz_odsign_nokey.rc`, which overrides the `odsign` service, and `/system/etc/mirror/odsign_nokey.sh`. The script sets `odsign.key.done=1`, runs `odrefresh --compile` (this compiles only when artifacts are missing or stale, e.g. after an ART APEX change), then sets `odsign.verification.success=1` (`0` on exit 82) and `odsign.verification.done=1`. It is linked from `tools/linux/gsi-fixes.d/`, so `gsi-update.sh build` includes it. Trade-off: the artifacts under `/data` are no longer signed, so tampering with them goes undetected. The guest has no verified boot anyway. ART still checks them against the dex files and APEX versions on every boot. Measured: `odsign.verification.success=1`, zygote at 19.2 s, boot animation ends at 46.1 s (was 66–103 s alternating). The first boot after install compiles once (111 s).
- **"Select USB mode" dialog after boot:** this comes from Infinity-X's SystemUI (`com.android.systemui.usb.UsbModePickerDialogDelegate`, a CoreStartable). It opens once per connection whenever `USB_STATE` reports `connected=true`, i.e. when a USB host such as the adb PC is attached. Tapping it opens Settings' `UsbDetailsActivity`. No setting or flag controls it, and it won't appear with no PC on the USB port.

## Updating Android 17 (gsi-update.sh) and the release watcher (2026-11-23)
New Doze-off releases are the only way the A17 guest gets security and framework fixes (no OTA, no Play system updates). `tools/linux/gsi-update.sh` wraps the recipe above, and `tools/linux/gsi-watch.sh` checks for new releases once a week. Settings come from environment variables or `KEY=value` lines in `~/.config/sats-mirror/gsi-update.conf`: `GSI_WORK` (work dir on a disk with ~10 GB free per build; holds downloads, images, `logs/` and the state file `gsi-update.state`), `VENDOR_IMG`, `VENDOR_CIL`, `GSI_VARIANT` (default `VANILLA`), `GSI_MATCH` (release-name filter, default `A17`). The script header lists the rest.

```sh
gsi-update.sh check                      # GitHub API: newest A17 release vs. the installed one (exit 10 = new)
gsi-update.sh build [<tag> | <file.img.xz>]   # default: the newest release -> $GSI_WORK/infx-<ver>-<date>-VANILLA.img
gsi-update.sh install <img> --dry-run    # print the plan, no adb at all
gsi-update.sh install <img>              # asks for 'yes' before anything on the device changes
gsi-update.sh mark-installed <img> --tag <tag>   # record what is installed (no device access)
```

- **build** downloads the arm64 asset of the chosen variant (or reuses a copy already in `$GSI_WORK`), checks it against the sha256 `digest` the GitHub API publishes per asset (or a `SHA256SUMS` next to a local archive), unpacks it to a temp file and runs `gsi-prep.sh` (4096M, the Android 17 `EXTRA_PROPS`) → `gsi-mirror-extras.sh` → `gsi-a17-bpf-fix.sh` → `gsi-strip-extras.sh` on a **new** image. Then `e2fsck -fn`, a size check, `<img>.sha256` and `<img>.info` (release, asset and raw sha256, repo revision, sha256 of each script used). The scripts' own anchor checks make a release with changed internals fail here, not on the mirror.
- **Extra fixes:** scripts named in `EXTRA_FIXES` (or `--fix`), plus every executable in `tools/linux/gsi-fixes.d/` and `$GSI_WORK/fixes.d/`, run last as `<script> <img> <repo>`, in name order. They must work on the unmounted image (debugfs), be idempotent and exit non-zero on failure.
- **install** sequence: from the guest, `gsi_tool disable` + reboot to stock Android 10 → `adb root` → check that `/data/gsi/dsu/system_gsi.img.0000` is **exactly** the image's size (one file) and that `active`/`lp_names` exist → push to `/data/local/tmp` (or stream with `adb exec-in` if `/data` is short of space), `dd … conv=notrunc,fsync`, sha256 must match → empty `/metadata/dbg` and `/metadata/aconfig` (the logs are pulled to `$GSI_WORK/logs/` first) → **one-shot** `gsi_tool enable -s` + reboot → wait for `sys.boot_completed` (new `boot_id`, 420 s) → health: Android 17, `com.mentra.launcher`, `com.mentra.fitness.screen`, `org.sats.mirror.presence` installed, Wi-Fi connected (`HEALTH_PACKAGES` to change the list) → reboot (one-shot, so back to Android 10) → `adb root`, empty `/metadata`, **sticky** `gsi_tool enable` + reboot → health again. Sticky can only be set from Android 10 as root: the guest has no `adb root`, and `gsi_tool` there only allows `disable` for the shell user.
- **On failure** (no boot, or a failed health check) the script leaves the mirror on stock Android 10 (`gsi_tool disable` + reboot if the guest is up), marks the state `failed` and prints the rollback: the same `install` command with the previous image. Old images are never deleted. `--no-sticky` stops after the one-shot boot.
- **Size:** the in-place swap needs an image of exactly the size of the DSU slot (4096M here). The slot is a pinned file whose blocks are listed in the DSU's `lp_metadata`, so a bigger image would write past the mapped extents. A smaller one would probably boot but is untested. Any other size means a fresh DSU install (recipe steps 5–7), and `install` refuses before writing.
- **Not yet run against the mirror** (2026-11-23). On the host, `check` (latest = installed = `2026-11-20`, the first A17 build), `build` and `install --dry-run` were tested. `build` used the stored 2026-11-20 archive (API digest OK, 6 min) and produced `infx-4.2-20261120-VANILLA.img`. Compared with the installed `infx42_strip.img`, the only difference is `/system/etc/mirror/mirror_setup.sh`, which now has the first-boot v4 block (720p etc.); it was added to `gsi-mirror-extras.sh` after that image was built and was applied by hand on the device. The device steps are the documented manual steps, scripted.
- Small quirk in `gsi-strip-extras.sh`: a second run doesn't print "already stripped" (`grep -oE '[^ ]+\.apk'` also matches `X.apk.off`), and it reports renames that are really no-ops. The image stays correct; `gsi-update.sh` skips the extra run when `gsi-mirror-extras.sh` has already stripped it.

**Release watcher:** `gsi-watch.sh` runs `gsi-update.sh check` and calls `notify-send` only when a newer release exists (errors only go to the journal). Unit files are in `tools/linux/systemd/` (weekly, `Persistent=true`). They read `SATS_MIRROR_REPO=<repo dir>` from the same config file. Not enabled by default; to enable:

```sh
systemctl --user link $REPO/tools/linux/systemd/gsi-watch.service
systemctl --user enable --now $REPO/tools/linux/systemd/gsi-watch.timer
```

`systemctl --user list-timers gsi-watch.timer` shows the next run and `journalctl --user -u gsi-watch` the last result. The state file also has a copy in `~/.local/state/sats-mirror/`, so `check` still works when the work disk isn't mounted. Suggested cadence: install monthly or when the security patch level changes, and wait a few days after a new release (Doze-off often re-spins within a week).

#### Colour mode and GPU tuning (2026-11-23)
- **Most of the 1080p jank on Android 17 came from the colour mode**, not from the Mali-T860 being too slow. Infinity-X defaults to "Boosted" (`persist.sys.sf.color_saturation=1.1`, `display_color_mode` unset). The stock vendor display HAL is HWC 1.4 behind `HWC2On1Adapter` and can't apply a colour matrix, so SurfaceFlinger composed **every layer on the GPU** (CLIENT) at full resolution. `settings put system display_color_mode 0` (Natural) gives an identity matrix and the layers go to the VOP's overlay planes (DEVICE). Live, reversible (`settings delete system display_color_mode`); colours are ~10 % less saturated. Upstream doesn't mention this (its Android 10 has no colour modes).

  | Settings scroll, janky frames | Boosted | Natural |
  |---|---|---|
  | 1080p | 20.3 / 18.5 / 26.7 % | 7.3 / 6.2 / 8.1 % |
  | 720p @213 | 10.7 / 10.3 % | 7.5 / 1.7 % |

  Natural is now first-boot block v5 in `gsi-mirror-extras.sh` (step 11). At 720p the status and navigation bars are still GPU-composited (only 2 VOP windows can scale); at 1080p everything is on overlays. Details: reports/a16-vs-a17-1080p-tuning.md.
- **GPU floor:** Mali devfreq (`/sys/class/devfreq/ff9a0000.gpu`, `simple_ondemand`, 200–800 MHz, `polling_interval` 20 ms) stayed at 200 MHz for 15.2 of 15.3 s of a 1080p scroll. Its files are `root:system 0664`/`root 0644`, so neither adb shell nor the shell-domain services can write them, and `adb root` doesn't work on A17. Step 11 therefore adds init triggers in `zz_mirror.rc` that write `debug.mirror.gpu.{min_freq,power_policy,governor,polling_interval,dvfs_period}` and `debug.mirror.dmc.min_freq` to sysfs (debug props are settable from adb), plus `gpu_tune.sh` (runs as shell), which sets the floor to `debug.mirror.gpu.on_min_freq` (default 400 MHz) while the backlight is on and back to 200 MHz while it is off. Tune live, no root: `adb shell setprop debug.mirror.gpu.on_min_freq 600000000`; disable: `setprop debug.mirror.gpu.tune 0`.
- Ruled out live: HWUI Vulkan, `debug.hwui.use_buffer_age`/`use_partial_updates` (no gain), refresh rate (one 60 Hz mode), uclamp (4.19 kernel lacks it), WebView command-line flags (user build).
- **GPU floor measured (image `infx-4.2-20261120-gpu.img`, Natural colours, Settings scroll, 3 runs each, mean janky % / p90 / p99):**

  | Screen-on setting | 720p @213 | 1080p |
  |---|---|---|
  | 200 MHz floor (stock) | 4.7 % / 20 / 25 ms | 7.2 % / 24 / 36 ms |
  | 400 MHz | 3.2 % / 18 / 29 ms | 6.1 % / 21 / 33 ms |
  | 600 MHz | 2.0 % / 18 / 25 ms | 6.3 % / 22 / 31 ms |
  | 800 MHz | 3.0 % / 18 / 25 ms | 5.2 % / 18 / 28 ms |
  | 400 MHz + `always_on` power policy | 2.6 % / 18 / 26 ms | 4.9 % / 18 / 28 ms |

  Run-to-run noise is ±2 points, so the janky % differences are small; p90 frame time improves consistently. 400 MHz + `always_on` (Mali cores stay powered between frames while the screen is on) is as good as an 800 MHz floor at 1080p and is now the `gpu_tune.sh` default. With the screen off, the floor goes back to 200 MHz and `coarse_demand`. The colour mode was by far the bigger win.
- **CPU boost (image `infx-4.2-20261120-gpucpu.img`):** the CPUs use the `interactive` governor with `go_hispeed_load=99` and `min_sample_time=40000`, so they jump to `hispeed_freq` late, and the vendor power HAL never sends `boostpulse`. `gpu_tune.sh` can set 85 % / 80 ms on both clusters while the screen is on (`setprop debug.mirror.cpu.boost 1`, off by default; the kernel values are restored when it's off). Maximum frequencies and thermal limits are unchanged (`power_allocator`, trips 70/85/115 °C; the SoC was at 42–45 °C during the tests). 1080p, Natural, GPU 400 MHz + always_on, Settings scroll: boost off 6.9 / 7.9 % janky, p90 21 ms (a third run was invalid); boost on 4.7 / 3.1 / 4.4 %, p90 18 ms.
- **Installed now (2026-11-23):** `infx-4.2-20261120-gpucpu.img` (sticky), native 1080p, Natural colours, GPU tuning on, CPU boost off. The image predates first-boot block v6 (1080p default); the device already had 1080p set, so it doesn't need it. The next build includes it.
- **Power-cut test passed (2026-11-24):** after pulling the power cord, the mirror came back on Android 17 (sticky DSU) with all settings.
- **No Mentra autostart (owner's choice, 2026-11-24):** the Mentra launcher (`com.mentra.launcher`, 1.6.0) starts everything at boot: its `BootReceiver` starts `FitnessScreenForegroundService`, which opens `FitnessScreenLauncherActivity`, which launches the fitness app (allowed by its `SYSTEM_ALERT_WINDOW` grant). On this user build adb can't disable another app's component (`pm disable <component>`: "Shell cannot change component state"), and a force-stopped app still got `BOOT_COMPLETED`. Fix: `adb shell pm disable-user --user 0 com.mentra.launcher`. Home is Launcher3 anyway; the fitness app (`com.mentra.fitness.screen`) still opens and works when started by hand. Undo: `pm enable com.mentra.launcher`. `gsi-update.sh`'s health check still passes (`pm path` finds disabled packages).
- **Overlay flicker → back to Boosted (2026-11-24):** with Natural colours every layer goes to the VOP overlay planes, and in Firefox (Fennec) on bt.no already-loaded icons **flickered while scrolling** (calmer once the page had finished loading). Firefox's page is a SurfaceView whose source crop changes every frame; nothing was logged (no HWC/gralloc/Mali errors). Switching to Boosted (`settings put system display_color_mode 1`) puts every layer back on GPU composition (CLIENT) and **the flicker was gone** (owner's test, 07:20:53); scrolling felt "OK". Conclusion: the vendor HWC 1.4 / VOP overlay path is not reliable for fast-changing layers, so the image defaults to Boosted again (first-boot block v5 now sets mode 1) and smoothness has to come from making GPU composition cheaper. `service call SurfaceFlinger 1008 i32 1` (disable HW overlays with identity colours) is refused for the shell uid ("Permission Denial").
- **Making GPU composition fast (Boosted, 1080p, Settings scroll, 3 runs each, janky % / p90):** GPU floor 400 MHz + always_on: 14.2 / 16.5 / 9.5 %, 23–28 ms. GPU floor 800 MHz: 9.8 / 7.4 / 4.9 %, 19–27 ms. DMC (memory controller, `/sys/class/devfreq/dmc`, `dmc_ondemand`, 328–856 MHz) floor 856 MHz: 5.8 / 16.9 / 7.9 %. **GPU 800 + DMC 856 + CPU boost: 3.7 / 5.7 / 3.3 %, p90 16–18 ms**, as good as the overlay path without its flicker. SoC 40 °C afterwards. These are the new `gpu_tune.sh` defaults (screen on only; DMC back to 328 MHz, GPU to 200 MHz/coarse_demand, CPU to kernel values when the screen is off). Override live: `setprop debug.mirror.gpu.on_min_freq`, `debug.mirror.dmc.on_min_freq`, `debug.mirror.cpu.boost 0`. Image `infx-4.2-20261120-r3.img`.

#### Display/responsiveness analysis (2026-11-24, images r4–r6)
Full report: [display-performance-analysis.md](display-performance-analysis.md). What changed in the image and why:
- **Instant wake via doze (first-boot block v7):** from full sleep, touch → backlight took **3.4–3.5 s**: ~0.1–0.2 s for the touch daemon and ~3.0 s for SurfaceFlinger `setPowerMode(ON)` = the ODM LT9211 bridge driver's fixed delays (display.md "Wake latency"). With always-on display (`doze_enabled=1`, `doze_always_on=1`) the display stays powered while asleep (HWC 1.4 has no doze mode, so it stays ON), and touch → light is **0.44–0.50 s** (incl. ~0.15 s of `sendevent` injection overhead); a presence-app wake takes ~0.1 s. Android's lowest doze brightness is backlight 1 (`custom_doze_brightness`/`doze_brightness` can't go lower), so `gpu_tune.sh` asks init to write 0 while `mWakefulness=Dozing` (`on property:debug.mirror.bl=0`). Cost: SurfaceFlinger + HWC keep composing (~4 % of one core) and the panel/bridge stay powered (power not measured; see the report for the temperature proxy). Undo: `settings put secure doze_always_on 0`.
- **tw_daemon v2** (`tools/linux/mirror/tw_daemon.sh`, now in the image instead of upstream's v1): sysfs screen state instead of `dumpsys power`, `cmd input`; ~90 ms faster per touch. Measured by writing a tap straight into the eGalax node (`/dev/input/event6` is 0666) with `sendevent`. Its post-wake check now waits 4 s (the bridge takes ~3 s from full sleep).
- **Auto-brightness was switched back on** (`screen_brightness_mode=1`, probably by the Mentra launcher); with no light sensor that means backlight 1. `mirror_setup.sh` now forces manual brightness at every boot.
- **Boot:** reboot → `boot_completed` 57.7–60.4 s → **50.2–54.2 s**. The Infinity-X boot animation looped part1 with `c` (play to the end) and then played a 211-frame exit animation *after* boot completed (~5 s at 1080x1080 on the Mali); step 13 makes the loop interruptible (`p`) and drops the exit part. Remaining big blocks (uptime): phh `rw-system.sh` 3.3 s, `vdc cryptfs enablefilecrypto` (fbeEnable) 4.9 s, zygote preload 4 s, system_server ~9 s, SystemUI/launcher ~6 s.
- **64-bit-only zygote breaks boot** (tested, r5): the system WebView is registered with a 32-bit primary ABI, so `WebViewUpdateService` needs the 32-bit zygote → NPE in system_server → boot loop; `gsi-update.sh` fell back to Android 10 after the 240 s watchdog. Left in step 13 as `MIRROR_ZYGOTE64=1` (off).
- **Stripped** QcRilAm, MtkInCallService, SecureElement (persistent, started every boot, useless here). MemAvailable after boot ~2.4 GB, swap unused: RAM is not a bottleneck.
- **Presence detector fps 3 → 5:** fps 3 selects the camera's [1,3] range and gave ~1.8 fps; 5 selects [2,5] and gives ~3.3 fps for the same CPU (camera HAL + cameraserver + app + SF ≈ 9 % of one core); detection with 2 hits ~1.4 s → ~0.9 s. fps 10 = 10 fps for ~20 % and a darker picture.
- **Thermals:** 30 min of continuous Firefox scrolling with all floors: SoC 50–58 °C, levels off, no throttling (GPU 800 MHz, A72 1.8 GHz throughout). Then 10 min with all 6 cores at 100 %: 69.4 °C and still rising, just under the first trip (70 °C); no throttling yet.
- **Firefox:** on bt.no it scrolls at ~43 fps with GPU composition (Boosted) and ~50 fps with overlays (Natural, flickers); the clock floors make no difference there (Gecko already drives the GPU to 800 MHz). With bt.no open in the background its tab process uses ~11 % CPU while the screen is asleep.
- **Firefox (Fennec) flicker with video/GIFs (2026-11-24, FIXED, confirmed by the owner: "no glitches on any level of bt.no"):** on bt.no, any area with a running video or GIF made the page flicker badly. `screenrecord` showed it is in Firefox's own frames, not the display path: every other frame the lower half of the page was blank or showed a garbled glyph atlas. Suspected cause: WebRender partial present (redraw only changed rects, relying on EGL buffer age) on the Mali-T860 driver, which animated content triggers every frame. Workaround without root: GeckoView's debug config, which the app reads when it is the debug app (allowed because `ro.debuggable=1`):

      printf 'prefs:\n  gfx.webrender.max-partial-present-rects: 0\n  gfx.webrender.allow-partial-present-buffer-age: false\n' > gv.yaml
      adb push gv.yaml /data/local/tmp/org.mozilla.fennec_fdroid-geckoview-config.yaml
      adb shell am set-debug-app --persistent org.mozilla.fennec_fdroid; adb shell am force-stop org.mozilla.fennec_fdroid

  Logcat confirms `GeckoRuntime: Adding debug configuration from: …`. Undo: `adb shell am clear-debug-app`. The same two prefs can be set in `about:config`. The earlier Firefox icon flicker with Natural colours (overlay path) may have the same cause; not retested. Built in from image r7: `mirror_setup.sh` writes the config and sets the debug app at every boot for the first installed of Fennec/Firefox/Fenix/IronFox (opt out: `touch /data/local/.mirror_no_gecko_fix`).
### First release update: Infinity-X 4.3 over 4.2 data (image r8c, 2026-12-14)
The first real update with `gsi-update.sh` (4.2 2026-11-20 → 4.3 2026-12-05, December security patch, same AOSP build `CP2A.260605.016`). It needed two changes:

- **Compressed APEXes.** 4.3 ships every APEX in `/system/apex` as `.capex` (27 of them), so `gsi-a17-bpf-fix.sh` found no `com.android.tethering.apex`. A `.capex` is a zip whose `original_apex` is the plain APEX; the script now falls back to it. apexd decompresses it at boot into `/data/apex/decompressed`, and the bind-mount target `/apex/com.android.tethering/bin/netbpfload` is unchanged (46 `netd_shared` BPF entries, as before).
- **Security patch level vs. the guest's keys.** The first r8 never finished booting (the 240 s debug watchdog sent it back to Android 10). Kernel log: `vold: keystore2 Keystore createOperation returned service specific error: -62` (`KEY_REQUIRES_UPGRADE`), `decryptWithKeystoreKey failed`, `enablefilecrypto_failed`, then `Required key not available` on `/data/vendor/*`. The guest's file-encryption keys were made at patch level 2026-11-01. 4.3 says 2026-12-01, and on keymaster@3.0 the key upgrade doesn't happen. adb doesn't come up during that hang and `dbg_logcat` never starts (logd needs `/data`), so only `/sys/fs/pstore/console-ramoops-0` from Android 10 shows it.
  - Fix: `tools/linux/gsi-fixes.d/60-pin-security-patch` rewrites `ro.build.version.security_patch` when `GSI_PIN_SECURITY_PATCH=YYYY-MM-DD` is set (in `gsi-update.conf`: `2026-11-01`). Only the label changes; the image contains the December patches.
  - **Trap:** `/system/product/etc/build.prop` sets the same property and is loaded after `/system/build.prop`, so it wins. r8b pinned only `/system/build.prop` and failed in exactly the same way. r8c pins both and boots.
  - Ruled out on the way: the 4.2 rebuild's (2026-11-27) move of the "securize" device-identity props to `early-fs` (`touch /metadata/securize_disable` changed nothing).
  - Alternative to pinning: fresh guest data (keys are made at the new level), at the cost of setting the guest up again. Pinning has to be kept for every later update, or the data wiped once.
- **Result r8c:** one-shot boot 191 s (first boot after the image change: odrefresh/dexopt), sticky boot 61 s, all health checks OK, guest data and settings kept. Touch → light 0.44–0.52 s (r7: 0.44–0.50). Firefox on bt.no 42–48 fps, 1.7–5.1 % of frames > 34 ms (r7: 42–46 fps, 5–8 %). Settings scroll 12–18 % janky frames (r7: 3.3–5.7 %), the same with Settings compiled `speed`. The clock floors were active and the refresh rate is a fixed 60 Hz. Part of that was Firefox still playing a video in the background (Gecko GPU process ~54 % CPU); with it paused and after `cmd package bg-dexopt-job`, Settings scroll is 10–14 % janky, p90 29–36 ms: still worse than r7's 3–6 %. Firefox, video and wake are unchanged, so it is probably the 4.3 Settings app; an A/B on r7 under the same conditions would settle it.
- **Video on r8c (Firefox, 2026-12-14):** both bt.no and YouTube get H.264 and use the hardware decoder (`OMX.rk.video_decoder.avc`). YouTube in Fennec picks H.264 by itself here; no VP9/AV1 software decoding. bt.no story videos in the page, 7.7 min: 29–30 fps in every 30 s block, 9.6 % of intervals > 50 ms, about 9 hitches > 100 ms per minute. CPU: Gecko content process 108 %, Gecko GPU process 87 %, media 54 %, SurfaceFlinger 49 %; SoC 59–62 °C, all clocks at their floors/maximum, GPU load median 48 %. YouTube fullscreen, 76 s: 30 fps median, 7.6 % > 50 ms, only 2 intervals > 100 ms, content process 44 %, GPU load median 25 %. So the hitches on bt.no come from the page (scripts/layout), not from the decoder, the GPU or heat. Fullscreen playback is the easy win.
- Rollback to r7 (`install <r7 img>`) worked between the attempts, with data kept. The installer's "slot holds …, which matches no recorded image" warning is expected after any boot: a booted slot no longer matches the image's sha256 (the ext4 superblock changes).

- **Firefox: small square glitches on playing videos (2026-11-24, open, accepted as minor):** on bt.no story videos, small square patches showing an older video frame appear, most visibly around the translucent like/comment buttons (CSS `backdrop-filter` blur over the video). The video itself presents at ~30 fps (SF `--latency` median 33 ms). Tried, all via the GeckoView config, all reverted:
  - `layout.css.backdrop-filter.enabled: false`: **worse**, stale patches over the whole video instead of only around the buttons.
  - `gfx.webrender.software: true`: clean frames, but 9 fps and the Gecko GPU process at 120 % CPU. Unusable for video.
  - `media.hardware-video-decoding.enabled: false`: ignored on Android; it still uses `OMX.rk.video_decoder.avc`.
  - `media.android-media-codec.enabled: false`: H.264 video doesn't play at all.

  Suspects: the Rockchip OMX decoder's buffer handling (`setPortMode on output to DynamicANWBuffer failed`, `setting nBufferCountActual to 24 failed`) or WebRender sampling the video's SurfaceTexture on the Mali. A system-wide test with the hardware AVC decoder removed (`MIRROR_HW_DECODERS=`) would tell the two apart, at the cost of software decoding for WebView too.
- **Doze timeout (image r7):** after `persist.debug.mirror.doze_timeout` s asleep (default 1800) `gpu_tune.sh` calls `cmd power suppress-ambient-display mirror true` (works as shell), which powers the display off while Android stays Dozing; lifted again on wake. Fast wake while in use, full off (and slow wake) after 30 min alone. See display.md "Fast touch-to-wake".
- **Idle cost (SoC temperature after 15 min, no power meter):** screen on + floors 41.2 °C, screen on without floors 38.0 °C, doze (blanked) 38.2 °C, full sleep 35.5 °C. The floors cost ~3 °C (the GPU at 800 MHz/always_on; DMC is at 856 MHz with the display on anyway); doze costs ~2.7 °C over full sleep, the price of the 0.5 s wake.
