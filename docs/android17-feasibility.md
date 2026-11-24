# Android 17 on the mirror: status and feasibility study

## Status (2026-11-22): Android 17 boots and works

**Doze-off's Infinity-X 4.2 A17 Treble GSI (VANILLA, 20261120) runs on the mirror as a DSU guest** (first `boot_completed` after 166 s, no app crashes). User-tested: Wi-Fi, touch, sound, YouTube, a constant 60 Hz, Open Camera. It took three things beyond the Android 16 recipe:

1. an (almost) empty `/metadata`: it is only 11 MB, and Android 15+ keeps its aconfig flag storage there;
2. `tools/linux/gsi-a17-bpf-fix.sh`: a 5-instruction patch of NetBpfLoad (`tools/linux/patch-netbpfload-a17.py`: continue without BTF, no same-device check, accept non-JIT programs), bind-mounted from `/system`, plus `persist.sys.phh.traffic_indicator_fallback=true`;
3. `gsi_tool wipe-data` after the failed attempts (stale FBE keys in the DSU userdata).

Risk 5 below (BPF on a no-JIT 4.19), rated *low* in the study, was the real wall; risks 1 (DSU), 3 (Mali) and the 29.0 SELinux mapping were fine. **Google's own Android 16/17 GSIs remain a dead end** on this vendor and kernel. Recipe: [linux-notes.md, How to reproduce](linux-notes.md#how-to-reproduce-android-16-and-17); what went wrong on the way: [linux-notes.md, Android 17](linux-notes.md#android-17-infinity-x-42-a17-gsi--what-it-took-2026-11-21); open issues (WebView H.264, Bluetooth on the first image, 1080p recording): [linux-notes.md, known issues](linux-notes.md#android-17-known-issues-2026-11-22).

---

## The original study (2026-11-21, historical)

*Written before anything had been booted (desk study plus offline image analysis; no adb/fastboot/rkdeveloptool). Kept as written; where it disagrees with the status above, the status wins.* Labels used below: **[fact]** = read from an image, a source file or a project page (source given); **[inference]** = our reading of the evidence, not tested.

### Verdict at the time: **GO-with-effort** (cheap first attempt, unknown tail)

A community Android 17 Treble GSI now exists that, **on paper, clears every wall that stopped Google's Android 17 GSI** on this vendor (Android 10, VNDK 29, FCM level 4) and kernel (4.19.111, no BPF JIT, no userfaultfd, no EROFS, no fs-verity, no binderfs): **Doze-off's Project Infinity-X 4.2 "A17 QPR0" Treble GSI, 2026-11-20**. It comes from the same builder as the LineageOS 23.2 image that already runs on the mirror, it is ext4 with ext4 APEX payloads, and it ships `mapping/29.0.cil`, the VNDK v29 apex and patched BPF/init/HAL code. Its SELinux policy **compiles offline against our vendor's 29.0 policy**.

The first attempt costs about **half a day** (same scripts and DSU route as Android 16). What is not known is the tail: Android 17 also uses kernel features that 4.19 lacks (clone3, epoll_pwait2, binder freeze, new capabilities), and nobody has booted this image on an Android 10 vendor yet. Expect 1–5 DSU iterations. If the image fails on something we can't fix in the image itself, the fallback is binary patching (weeks) or building our own GSI (needs a build host we don't have). See [Attempt plan](#attempt-plan).

## 1. Android 17 GSIs that exist (as of 2026-11-21)

| Image | Date | FS | TrebleDroid/legacy patches | 29.0.cil | VNDK v29 | Matrix 4 | Verdict for us |
|---|---|---|---|---|---|---|---|
| Google `aosp_arm64` `DP11.261030.003` (already tested) | 2026-10 | ext4 | none | **no** (31.0+) | **no** (v31–v34) | no (7+) | Dead: init→fastboot. Signed tethering `.capex` netbpfload needs ≥5.x |
| **Doze-off Infinity-X 4.2 VANILLA/GAPPS** ([release](https://github.com/Doze-off/ProjectInfinity-X_gsi/releases/tag/2026-11-20)) | 2026-11-20 | **ext4**, all 44 APEX payloads ext4 | **yes**: TrebleDroid + Doze-off `patches-17` (incl. "RestlessOS" legacy-kernel set) | **yes** (28.0–34.0, 2024xx) | **yes** (v28–v34) | no (6, 7, 8, 2024xx) | **Best candidate**. Downloaded and inspected (section 4) |
| 0xra0 "ProjectInfinity-X 4.2 Android 17" (unofficial, [repo](https://github.com/0xra0/ProjectInfinity-X-GSI)) | 2026-11-13 | ext4 ("raw ext4", README) | TrebleDroid base + "available VNDK snapshots" | not checked | not checked | not checked | Second choice. "Build-verified, physical-device testing unconfirmed" |
| AndyYan `lineage-24.0-20261107-UNOFFICIAL-gsi_arm64` ([SourceForge](https://sourceforge.net/projects/andyyan-gsi/files/lineage-pure-userdebug/)) | 2026-11-07 | not checked | **no** ("pure", README: no TrebleDroid patches, for dumping/research) | expected no | expected no | – | No |
| LineageOS 24 Treble (Doze-off/MisterZtr) | – | – | – | – | – | – | **Not released.** MisterZtr is still at 23.2 (2026-05-24). Doze-off's A17 work so far is the Infinity-X build |
| crDroid / EvolutionX / Axion / WitAqua / Lunaris Treble (Doze-off) | latest 2026-09/10 | ext4 | yes | yes | yes | – | Still Android 16 QPR2. An EvoX A17 Treble attempt ([EzequielDevTeam](https://github.com/EzequielDevTeam/EvoX_A17_treble)) has no release |
| Device-specific A17 ports: [TB-X606V](https://github.com/manvindar/tb-x606v-android17) (Google GSI + binary patches, 4.9 kernel), [HiBreak Pro](https://github.com/bottlebrushes/hibreak-pro-a17) (EvoX `cnb`, 4.19 kernel, VNDK 31), [ROG 5](https://github.com/sibinsilva/android17-gsi-releases) | 2026-10/11 | ext4 | device-specific | – | – | – | Not usable directly, but **valuable evidence** (section 3) |

TrebleDroid itself ([treble_experimentations](https://github.com/TrebleDroid/treble_experimentations/releases)) stopped at Android 16 (`ci-20250617`). Its patches now live on in Doze-off's [`patches`](https://github.com/Doze-off/patches) repo (branch `patches-17`).

## 2. Does Android 17 still support a level-4 (Android 10) vendor?

**Upstream: no.** **With the Doze-off patch set: yes, restored piece by piece.**

| Item | Upstream Android 17 | Evidence | Doze-off A17 GSI |
|---|---|---|---|
| SELinux compat mapping 29.0 | removed (Google A17 GSI has 31.0+) | [fact] pstore console of the failed Google A17 boot ([linux-notes.md](linux-notes.md#dsu-test-of-the-official-android-17-gsi-dp11261030003-fails-in-first-stage-init)); TrebleDroid patch `Revert-removal-of-28.0-30.0-SEPolicy-compat-support` | `mapping/29.0.cil` + `29.0.compat.cil` in system, system_ext, product [fact] |
| VNDK v29 apex | gone since A16 (no `prebuilts/vndk/v29` `android16-release`) | [fact] kernel-feasibility.md; Google A17 has v31–v34 | `com.android.vndk.v29.apex` present, ext4; `/system/lib{,64}/vndk{,-sp}-29` links present [fact] |
| Framework compatibility matrix level 4 | not shipped (Google A17: 7+) | [fact] image listing | not shipped (6+). LOS23 also has no matrix 4 and boots, so **not fatal**. The "internal problem with your device" dialog (`Build.isBuildConsistent`) is suppressed by TrebleDroid `0001-Disable-vendor-mismatch-warning` [fact: patch] |
| Audio HIDL 5.0 client (our vendor: `audio@5.0`) | removed (`libaudiohal@5.0.so` missing in Google A17) | [fact] image; TB-X606V had to transplant A16's audio stack | `libaudiohal@5.0.so` + `android.hardware.audio@5.0.so` present (TrebleDroid revert `Remove framework support for audio HIDL HAL V5`) [fact] |
| Lights HIDL 2.0 (our vendor: `light@2.0`) | LightsService is AIDL-only | [fact] Doze-off patch 0042 commit message; Google A17 lacks `android.hardware.light@2.0.so` | `light@2.0` client restored in `libandroid_servers.so` (strings) [fact] |
| Gralloc mapper 2.x (our vendor: `mapper@2.1`, allocator 2.0) | `require_gralloc4_or_newer` flag removes the 2/3 fallback ("gralloc-mapper is missing" → SurfaceFlinger abort) | [fact] Doze-off patch `disable-require_gralloc4_or_newer-for-the-gsi`; TB-X606V `patch_libui.py` | `libui.so` has Gralloc2/3 code and links `mapper@2.0/2.1/3.0` [fact]; whether the flag is really off at runtime is **[inference]**, check logcat |
| `/vendor/ueventd.rc` (our vendor keeps all device permissions there) | ignored in A17 (branch for `first_api_level < 31` dropped) | [fact] Doze-off `rom/…/0002-ueventd-restore-legacy-config-paths-for-pre-S-vendors`; TB-X606V | Restored: `init` contains `/vendor/ueventd`, `/odm/ueventd.rc`, `/ueventd.` [fact] |
| Keymaster 3.0, gatekeeper 1.0, composer 2.1, sensors 1.0, health 2.0, power 1.0, OMX 1.0, DRM 1.0 | still present in Google A17 too | [fact] `/system/lib64` listing of both images; keystore2 still has `km_compat` | present [fact] |
| `memtrack@1.0` | gone in both A17 images (A16 LOS23 had it) | [fact] | harmless [inference] (memtrack only feeds `dumpsys meminfo`) |
| VINTF checks for target-level 4 | not fatal at boot: libvintf uses matrices ≥ the device level. Fails only the OTA/`isBuildConsistent` check | [inference] from LOS23 booting without matrix 4/5 and TB-X606V booting the Google image with a level-4-era vendor | – |
| Linker namespaces for a v29 vendor (`libvndksupport`, linkerconfig) | VNDK deprecated (A15+) but linkerconfig still handles versioned vendors | [fact] same layout as LOS23 (`libvndksupport.so` identical size, same vndk symlinks); Doze-off `linkerconfig: Disable vndklite handling` | OK [inference] |

**Does LOS23 already rely on things Android 17 removed?** Yes [fact, by comparing images]: 29.0.cil, VNDK v29, `libaudiohal@5.0`, `light@2.0`, mapper 2.1, legacy `/vendor/ueventd.rc`, and the BPF loader relaxations. Every one of them is present again in the Doze-off A17 image.

## 3. Kernel requirements new in Android 17, and the workarounds

Our kernel config ([fact], the stock `/proc/config.gz` from the device): `BPF_SYSCALL`, `CGROUP_BPF`, `BPF_EVENTS`, `NET_CLS_BPF`, `XT_MATCH_BPF`, `PSI`, `MEMCG`, `BLK_CGROUP`, `CGROUP_FREEZER`, `SDCARD_FS`, `FUSE_FS`, `FS_ENCRYPTION`, `DM_VERITY`, `MEMFD_CREATE`, `SECCOMP_FILTER` are set. `BPF_JIT`, `USERFAULTFD`, `EROFS_FS`, `ANDROID_BINDERFS`, `FS_VERITY`, `INCREMENTAL_FS`, `UCLAMP_TASK` are not.

| Requirement | Where | Status on 4.19.111 | Handled in Doze-off A17? | Risk |
|---|---|---|---|---|
| **netbpfload kernel floor**: U 4.14, V 4.19, 25Q2 5.4, 25Q4 5.10, 26Q4 5.15 | `NetBpfLoad.cpp` (strings in the image) | fails 25Q2+ | **partly** (see Status: the image's loader still failed on 4.19 and had to be patched): tethering is a source-built `.apex` (not Google's signed `.capex`); netbpfload logs `[GSI] …` and only warns (patch `connectivity-tolerate-BPF-less-legacy-kernels` turns the `ALOGE` gates into `ALOGW`). JIT-write failure is non-fatal (`[GSI] Failed to write bpf_jit_enable, kernel may lack CONFIG_BPF_JIT`). `reboot_on_failure` is gone from `netbpfload.rc` [fact] | Rated low; **in practice the main blocker** (Status) |
| BPF "universal legacy-kernel fallback" | Doze-off `personal/…bpf…toggle` | – | `persist.sys.phh.traffic_indicator_fallback`; `"false"` makes the loaders pretend to be 5.10.239. Release note: if Wi-Fi has no internet, toggle it in Treble app → Misc [fact] | Medium: test both settings |
| EROFS | APEX payloads / system | no EROFS | system ext4; **all 44 APEX payloads ext4**; `com.android.virt` removed [fact] | none |
| fs-verity | PackageManager (APK `.idsig`, v4 signatures, system-app updates) | none | patch `skip-fs-verity-on-kernels-that-don-t-support-it` (`/sys/fs/verity` check) [fact: patch] | Low |
| FUSE-BPF | vold / MediaProvider | none (plain FUSE + sdcardfs) | patches `Disable-FUSE-BPF…`, `vold-use-sdcardfs-as-fallback…` [fact: patch] | Low |
| userfaultfd (CMC GC) | ART | none | Not needed: ART `main` still falls back to Concurrent Copying when `KernelSupportsUffd()` fails (`gUseReadBarrier = !gUseUserfaultfd`, `runtime/gc/collector/mark_compact.cc`) [fact]. TB-X606V runs A17 ART on 4.9 [fact] | none |
| `epoll_pwait2` (5.11) | BLASTBufferQueue → SurfaceFlinger busy-loop/crash | missing | bionic patch `epoll_pwait2-fall-back-to-epoll_pwait-on-kernels-5.11` [fact: patch] | Low |
| `MADV_WIPEONFORK` (4.14) | bionic arc4random | present (4.19) | also patched | none |
| cgroups: blkio, `memory_recursiveprot`, `cpuset_v2_mode` | libprocessgroup/init | blkio ✓, cpuset_v2_mode ✓ (4.14+), recursiveprot ✗ (5.7, A16 already retries) | patch `init-libprocessgroup-tolerate-legacy-vendor-kernels` [fact: patch] | Low |
| SELinux policy features (xperms, new policycaps) | init policy compile | policy version 31 max | init has a "to 29 for legacy kernel (no xperms support)" path [fact: string]. Our offline compile (below) works at version 31 | Low |
| lmkd: PSI or memcg | lmkd | PSI ✓, memcg ✓ | also patched to stay up without monitors | none |
| **clone3** (5.3) | `zygote_next` (Rust native-app zygote, species `android-native-app`; used for Chrome's renderer on A17 per TB-X606V) | **missing** | **not patched** (no clone3 fallback in Doze-off patches). `zygote_next` is `disabled` and only started on demand [fact: `zygote_next.rc`] | **Medium**: Chrome-based renderers may fail. Normal apps and the zygote are not affected. TB-X606V fixed it with a libc stub that emulates clone3 with clone |
| Capabilities 38–40 (`PR_CAPBSET_READ` EINVAL) | `zygote_next` child | missing (4.19 ends at 37) | patch `zygote: don't abort the native app zygote child…` uses `unwrap_or(false)` [fact: patch] | Low |
| Binder frozen-state callbacks (`addFrozenStateChangeCallback`) | libbinder/system_server | **unknown**: no `binder_ioctl_freeze` symbol in the stock kernel image [inference: probably absent] | not patched | Medium: TB-X606V (4.9) saw camera/sensor/audio services fail with −38 at `BOOT_COMPLETED` and patched libbinder. LOS23 (A16) on our kernel shows nothing similar |
| `gettid` in vendor seccomp policy | A17 libc/libhidl call `gettid` (TB-X606V) | – | not patched. Our `/vendor/etc/seccomp_policy/mediacodec.policy` has **no `gettid`** [fact] | Medium-low: may SIGSYS `vendor.media.omx` (hardware H.264 encoder). Fix: bind-mount a policy copy with `gettid: 1` |
| binderfs, io_uring, pidfd, memfd_secret, fs-verity for APEX | – | binderfs ✗, others ✗/n.a. | no A17 component on the boot path was found that *requires* them (LOS23/TB-X606V/HiBreak boot without them) [inference] | Low |
| DSU metadata layout (`/metadata/gsi/dsu/active`, `lp_names`) | libfstab (A11+) | Android 10 gsid writes the old layout | `init` reads `/metadata/gsi/dsu/active` and `lp_names` [fact: strings]. Same manual fix as Android 16 | Known fix |

**Evidence that this patch family works on 4.19:** HiBreak Pro runs A17 (EvolutionX `cnb`) on a stock **4.19** kernel (VNDK 31 vendor) with the same "restless-legacy" patches (`epoll_pwait2`, fs-verity, FUSE-BPF, bpfloader gates, ueventd, zygote, genfs_202404) plus `apex-to-ext4.sh` for EROFS APEXes ([repo](https://github.com/bottlebrushes/hibreak-pro-a17)). TB-X606V shows the full list of walls an Android 9/10-era vendor hits with an *unpatched* A17 image (on 4.9): 29.0 mapping, ueventd, mapper, audio 5.0, lights, power HAL NPE, BPF maps, clone3, capbset, binder freeze, gettid seccomp, lmkd, timeouts ([ANALYSIS.md](https://github.com/manvindar/tb-x606v-android17/blob/HEAD/docs/ANALYSIS.md)). Most of them are handled at source level in the Doze-off image.

### Workaround costs if a different (EROFS or unpatched) image had to be used

- **EROFS → ext4 conversion on the host, rootless:** `fsck.erofs --extract` (erofs-utils, in podman) + `mke2fs -t ext4 -O ^metadata_csum,^64bit,^flex_bg,^orphan_file -d` + relabel. `mke2fs -d` copies xattrs from the source tree, but a rootless extract can't keep `security.selinux`/`security.capability`/uid/gid on an SELinux host. So you would have to re-apply labels with `e2fsdroid -S file_contexts -C fs_config` (AOSP host tool) or a debugfs `ea_set`/`sif` script driven by the image's own `plat_file_contexts`. Also, every EROFS **APEX** payload must be repacked and re-signed (HiBreak's `apex-to-ext4.sh`, with a test key bundled as `apex_pubkey`, zip page-aligned). **About 2–4 days**, error-prone. **Not needed** for the Doze-off image.
- **Grafting 29.0.cil + VNDK v29 + matrix 4 from LOS23 into an unpatched image:** gets past SELinux but not audio 5.0, lights, mapper, ueventd, BPF, epoll_pwait2. That is the TB-X606V route: **weeks** of binary patching. **Not recommended.**

## 4. Offline inspection of the best candidate

Image: `Infinity-X-4.2-GSI_treble_arm64-ab-VANILLA-Official-20261120.img.xz` (1,091,054,092 bytes, sha256 `6320a85f…6dc4`), unpacked 3,449,118,720 bytes (sha256 `44e63376…cebc`). Keep the original read-only next to a `SHA256SUMS` file.

[fact] Findings (debugfs, unless noted):
- ext4, features `ext_attr dir_index filetype extent sparse_super large_file huge_file uninit_bg dir_nlink extra_isize shared_blocks`. That is the same 4.19-safe set as the LOS23 and Google images, so `gsi-prep.sh`'s grow + `unshare_blocks` path applies unchanged. 828,762 blocks, **only 8,237 free blocks and 115 free inodes**, so it must be grown (gsi-prep does that).
- `ro.system.build.version.release=17`, SDK 37, build `CP2A.260605.016`, security patch **2026-11-01**, `ro.build.type=user` (no adb root, as with LOS23), `ro.hwui.use_vulkan=0`.
- `system/etc/selinux/mapping/`: 28.0–34.0 (+ `.compat.cil`), 202404, 202504, 202604. Also `plat_sepolicy_genfs_202404/202504/202604/202704.cil`.
- `system_ext/apex`: `com.android.vndk.v28…v34.apex` (VNDK total 464 MiB; v29 alone 99 MiB).
- `/system/etc/vintf`: matrices 6, 7, 8, 202404, 202504, 202604.
- 44 APEXes, **every payload ext4** (checked the payload superblock magic in each zip). No `com.android.virt`. Tethering is a plain `.apex` with a `[GSI]`-patched `netbpfload`.
- `netbpfload.rc`: `service bpfloader /system/bin/false … updatable` **without** `reboot_on_failure`.
- `/system/bin`: `rw-system.sh`, `phh-on-boot.sh`, `phh-on-data.sh`, `phh-prop-handler.sh` etc., so the phh vendor-compat scripts are present. 32-bit userspace is present (`app_process32`, 473 libs in `/system/lib`): our vendor's 32-bit HALs (camera, OMX) can load.
- HIDL client libs present for every HAL in our vendor manifest (`audio@5.0`, `composer@2.1`, `mapper@2.0/2.1`, `allocator@2.0`, `light@2.0`, `power@1.0`, `keymaster@3.0`, `gatekeeper@1.0`, `sensors@1.0`, `health@2.0`, `omx@1.0`, `drm@1.0`).
- The things `gsi-prep.sh` / `gsi-mirror-extras.sh` edit exist in the same form: `ro.secure=1/ro.adb.secure=1/ro.debuggable=0`, the USB-audio policy anchors, `ro.surface_flinger.supports_background_blur=1` in product `build.prop`. SurfaceFlinger still reads `service.sf.prime_shader_cache` and still has SkiaGL.

**Offline SELinux compile** [fact]: `secilc` (libsepol 3.8, Fedora 42 container) compiled `plat_sepolicy.cil + mapping/29.0.cil + 29.0.compat.cil + system_ext (+29.0) + product (+29.0) + vendor plat_pub_versioned.cil + vendor_sepolicy.cil + plat_sepolicy_genfs_202404.cil` with `-m -M true -G -N -c 31` into a 925 KB policy: **COMPILE_OK**. The only change was dropping two policycaps (`netlink_xperm`, `functionfs_seclabel`) that host libsepol 3.8 doesn't know; Android's own secilc does. This is the step that killed Google's A17 GSI.

## 5. Ranked blockers / risks for the Doze-off A17 image on this mirror

1. **Unknown early-boot behaviour of the A17 `init` on an Android 10 DSU host** [inference, medium]. Doze-off's A16 Infinity-X notes say "some of my patches broke the DSU function on some old devices" (they shipped a replacement `init`). The A17 release ships no such file, and patch `0004-init-keep-the-first-stage-in-system-init` changes first-stage code. Our first stage runs from the Android 10 ramdisk, so the change *should* not matter. If it does, pstore shows it, and there is no ready replacement.
2. **Kernel gaps not patched in the image** [fact for clone3; inference for binder freeze]: `clone3` (Chrome-style native app zygote) and possibly binder freeze notifications. Either can crash services after boot rather than stop the boot. Fix = small libc/libbinder binary patches (TB-X606V did both) bind-mounted from `/system/etc/mirror`, **1–3 days each** if they bite.
3. **Mali-T860 r18p0 + A17 graphics stack** [inference, medium]: the mapper-2.x fallback (flag), FP16 shader-cache priming (we already disable it), RenderEngine/HWUI backends. The Android 16 fixes carry over; anything new is unknown.
4. **Vendor seccomp `gettid`** [inference, low-medium]: the hardware encoder could die (SIGSYS). Fix is a bind-mounted policy.
5. **BPF on a no-JIT 4.19 with A17 programs** [inference, low; **turned out to be the real wall**, fixed by `gsi-a17-bpf-fix.sh`]: worked for A16; A17 adds maps (ringbuf, lpm_trie). The patches `libeventpolling-degrade-gracefully…` and `bpfnetmaps-keep-system_server-up…` exist for that. Watch Wi-Fi internet (the toggle).
6. **Size** [fact]: 3.29 GiB used. DSU is fine. A permanent install in `super` (~2580 MiB room) would need the VNDK trim (−365 MiB: drop v28, v30–v34) **plus** ~300 MiB more trimming. That is a later problem.
7. **Fresh, little-tested build** [fact]: "Fist build release on android 17" (release notes, 2026-11-20). Expect follow-up releases. Re-check before investing heavily.

Out of scope (kernel track): none of the above *requires* a new kernel. A kernel ≥5.10 would remove items 2 and 5 and the BPF hacks. But kernel-feasibility.md still applies: a newer kernel does not fix the vendor side, and Doze-off's A17 already restores the vendor side.

## Attempt plan

All builds on the host under `$WORK/a17/` (needs ~15 GB free). Never write flash; DSU only. *The steps as actually run are in [linux-notes.md, How to reproduce](linux-notes.md#how-to-reproduce-android-16-and-17); Steps 1–2 below are updated to match.*

### Step 0: decide image (done) and re-check for a newer Doze-off release (10 min)
Use the newest `Infinity-X-*-GSI_treble_arm64-ab-VANILLA-*.img.xz` from Doze-off. Verify sha256, keep the original read-only.

### Step 1: build the test image (1–2 h)
```sh
EXTRA_PROPS='debug.renderengine.backend=skiaglthreaded\nservice.sf.prime_shader_cache=0\ndebug.hwui.renderer=skiagl' \
  $REPO/tools/linux/gsi-prep.sh $WORK/a17/system.img $WORK/vendor_sepolicy.cil $WORK/a17/infx42_mod.img 4096M
$REPO/tools/linux/gsi-mirror-extras.sh $WORK/a17/infx42_mod.img $WORK/vendor.img $REPO
$REPO/tools/linux/gsi-a17-bpf-fix.sh $WORK/a17/infx42_mod.img $REPO      # added after the first attempts: NetBpfLoad patch
```
Notes from the plan:
- **Do not run `gsi-add-legacy-vndk.sh`**: v29 is already there and the script aborts on "already exists". Not needed: the image boots without `compatibility_matrix.4.xml`.
- Planned but not implemented (the boots so far did not need it): a vendor `mediacodec.policy` copy with `gettid: 1`, bind-mounted over `/vendor/etc/seccomp_policy/mediacodec.policy`; `ro.hw_timeout_multiplier=3`.
- Check after build: `e2fsck -fn`, 1820-ish `typepermissive` lines, labels on the added files (the scripts print them).

### Step 2: DSU install (≈30 min, as for Android 16)
Empty `/metadata` first (`/metadata/dbg*`, `/metadata/aconfig/*`), then install with the DSU app and add the DSU metadata files: [linux-notes.md recipe steps 5–9](linux-notes.md#how-to-reproduce-android-16-and-17) (`KEY_SYSTEM_SIZE` = image size, re-installs with `dd` over `system_gsi.img.0000`, `gsi_tool wipe-data` if apps crash with `SQLITE_CANTOPEN`). Run `gsi_tool wipe` before switching back to LOS23 testing.

### Step 3: read the result (the 240 s watchdog brings it back to Android 10 every time)

| What you see | Where it died | Where to look |
|---|---|---|
| Logo, then U-Boot fastboot (`18d1:d00d`) | first-stage init / SELinux compile / init fatal | `/sys/fs/pstore/console-ramoops-0` on the next stock boot (secilc errors, `reboot: … bootloader`). `/metadata/dbg` will be empty |
| Reboot to stock within seconds, `/metadata/dbg/boot.txt` exists | second-stage init: cgroups, apexd, property areas | `dmesg.txt` (`init:` lines, `apexd`), pstore |
| Reboot at ~1–2 min, no WATCHDOG line | `bpfloader`/`netd1shot` (would be `reboot,netbpfload-missing`) | `logcat.txt`: `NetBpfLoad`, `bpfloader`; `props.txt`: `bpf.progs_loaded` |
| `WATCHDOG` line, boot animation visible | SurfaceFlinger/system_server crash loop | `logcat -b crash` in `logcat.txt`: "gralloc-mapper is missing", `BLASTBufferQueue` errors (epoll), `LightsService`, `HintManagerService`, `BpfNetMaps`, `-38` from camera/sensor/audio (binder freeze), `audioserver`/`libaudiohal` |
| `/data` not mounted | DSU metadata | `ReadFstabFromFile … DSU` in dmesg; redo the metadata step |
| Boots, but app X misbehaves | runtime gaps | `vendor.media.omx` SIGSYS → seccomp; Chrome "Error connecting to app zygote"/`clone3 ENOSYS` → zygote_next; no internet on Wi-Fi → Treble app BPF toggle |

### Step 4: iterate (1–5 days, inference)
Fix in the image only (bind mounts from `/system/etc/mirror`, `build.prop`, init `.rc`), same discipline as Android 16. If the blocker is in code (clone3, binder freeze), port the specific TB-X606V binary patch idea to our libc/libbinder, or ask in the Doze-off Telegram group (they ship fixes quickly; their patch set already names devices with 4.9/4.14/4.19 kernels).

### Step 5: acceptance = the Android 16 feature table in linux-notes.md
Touch, Wi-Fi, BT, audio out, USB-webcam mic, Open Camera stills/video, YouTube via software decode with no rkvdec faults, tw_daemon wake, sensors, Home Assistant/Fully. Only then consider `super` (needs trimming; user go-ahead).

### Fallbacks (if Step 3 shows a wall that can't be fixed in the image)
- **B1:** try the 0xra0 unofficial Infinity-X A17 build or the next Doze-off release (hours).
- **B2:** build our own A17 GSI from LineageOS 24 / Infinity-X + Doze-off `patches-17` + our fixes. Needs a build host: ~400–500 GB free disk and 32–64 GB RAM, i.e. probably a separate build machine (cloud runner, as HiBreak does). **1–3 weeks** (inference).
- **B3:** TB-X606V-style binary patching of Google's A17 GSI. **Weeks; not recommended.**

### Effort summary (inference)
| Phase | Effort |
|---|---|
| Build + first DSU boot | 0.5 day |
| Typical fix iterations | 1–5 days |
| Worst case inside the image (libc/libbinder binary patches) | +1–2 weeks |
| Own GSI build (B2) | 1–3 weeks + build host |

## Sources

From the device and the eMMC backup (not published): stock `/proc/config.gz`; pstore console of the failed Google A17 boot; `vendor.img` (`/etc/vintf/manifest.xml`: target-level 4, HAL list; `/etc/seccomp_policy/mediacodec.policy`; `/ueventd.rc`); the stock `boot` image (kernel strings). Images inspected: Google's A17 GSI (DP11), LineageOS 23.2, and the downloaded Infinity-X image and Doze-off patches.

Public:
- Doze-off Infinity-X A17 GSI release 2026-11-20: <https://github.com/Doze-off/ProjectInfinity-X_gsi/releases/tag/2026-11-20>
- Doze-off patch sets (branch `patches-17`): <https://github.com/Doze-off/patches/tree/patches-17> (key files: `personal-restless/platform_bionic/0002-epoll_pwait2…`, `…/platform_system_core/0002-init-libprocessgroup-tolerate-legacy-vendor-kernels.patch`, `…/0004-init-keep-the-first-stage…`, `…/platform_build_release/0004-disable-require_gralloc4_or_newer…`, `…/platform_frameworks_base/0011-skip-fs-verity…`, `…/0042-LightsService-restore-the-hidl-light-hal-fallback.patch`, `…/platform_packages_modules_Connectivity/0001-connectivity-tolerate-BPF-less-legacy-kernels.patch`, `…/platform_system_zygote/0001…`, `rom/platform_system_core/0002-ueventd-restore-legacy-config-paths…`, `trebledroid/platform_system_sepolicy/0001-Revert-removal-of-28.0-30.0…`, `trebledroid/platform_packages_modules_vndk/0001-Revert-Removing-vndk-apex-v29.patch`, `trebledroid/platform_frameworks_av/0025-Revert-Remove-framework-support-for-audio-HIDL-HAL-V5.patch`, `personal/platform_system_bpf/0001-bpfloader-add-universal-legacy-kernel-BPF-toggle.patch`)
- TrebleDroid releases (last: Android 16, 2025-06-17): <https://github.com/TrebleDroid/treble_experimentations/releases>
- Lenovo TB-X606V Android 17 port, boot analysis on a 4.9 kernel / Android 9–10-era vendor: <https://github.com/manvindar/tb-x606v-android17> (`docs/ANALYSIS.md`, `docs/BETA4-PORT.md`)
- HiBreak Pro A17 (EvoX `cnb`, 4.19 kernel): <https://github.com/bottlebrushes/hibreak-pro-a17> (`source/rom/patches/35-restless-legacy/`, `source/rom/apex-to-ext4.sh`)
- 0xra0 Infinity-X A17: <https://github.com/0xra0/ProjectInfinity-X-GSI>
- AndyYan GSIs: <https://sourceforge.net/projects/andyyan-gsi/files/lineage-pure-userdebug/>
- EvoX A17 Treble attempt: <https://github.com/EzequielDevTeam/EvoX_A17_treble>
- MisterZtr LineageOS GSI: <https://github.com/MisterZtr/LineageOS_gsi/releases>
- ART userfaultfd/CC selection: <https://android.googlesource.com/platform/art/+/refs/heads/main/runtime/gc/collector/mark_compact.cc> (`ShouldUseUserfaultfd`, `KernelSupportsUffd`)
- NetBpfLoad kernel gates: <https://android.googlesource.com/platform/packages/modules/Connectivity/+/refs/heads/main/bpf/loader/NetBpfLoad.cpp>
- Google Android 17 GSI release notes: <https://developer.android.com/about/versions/17/gsi-release-notes>
