# Can we build our own, newer kernel? (feasibility study)

> **Status 2026-11-22: parts of this study are overtaken by events.** Android 16 (LineageOS 23.2) and Android 17 (Infinity-X 4.2) **community Treble GSIs boot and work on the stock 4.19 kernel and Android 10 vendor** as DSU guests ([linux-notes.md](linux-notes.md#how-to-reproduce-android-16-and-17), [android17-feasibility.md](android17-feasibility.md)). They ship the old SELinux mapping and VNDK v29 and patch the BPF loader. The statements below that Android 16+ needs kernel 5.4, that Android 15 is the ceiling and that Android 16/17 need our own vendor apply to **Google's official GSIs**, which remain a dead end. A newer kernel is still the way to drop the BPF hacks and the other 4.19 workarounds; the hardware facts (sections 1, 3b–3g) are unaffected.

Status: desk study only. Nothing in this document has been flashed or booted. It is based on the stock kernel config, the stock dmesg, a pstore log from a failed Android 17 GSI boot, offline parsing of the eMMC backup (boot image, DTB, DTBO, U-Boot), the stock `vendor` image, and public sources (listed at the end). Statements marked **(inference)** are our reading of the evidence, not something we have tested.

Question: can we replace the stock 4.19 kernel with a newer one (at least 5.4, ideally 5.10/5.15/6.1), so that Android 16/17 GSIs could run?

Short answer (written for Google's official GSIs; see the status note above): **a newer kernel is possible, but it is not enough by itself.** Google's Android 16+ GSIs need kernel 5.4 or newer. They also appear to have dropped support for an Android 10 (VNDK 29) vendor, which is what this mirror has. So Android 16/17 realistically means building our own AOSP device, kernel *and* vendor, not just swapping the kernel. See [Blockers (ranked)](#blockers-ranked).

---

## 1. What the board is

| Item | Finding | Source |
|---|---|---|
| DT `compatible` | `rockchip,android`, `rockchip,rk3399-excavator-edp-avb`, `rockchip,rk3399` | `/proc/device-tree`, DTB in `boot` |
| DT `model` | `Rockchip RK3399 Excavator Board lvds avb (Android)` | same |
| Reference design | Rockchip's own `rk3399-sapphire-excavator-edp-avb.dts` has **exactly the same `compatible` list**, with the model `... Excavator Board edp avb (Android)`. The ODM kept Rockchip's EVB device tree ("Sapphire" core board + "Excavator" carrier), changed `edp` to `lvds` in the model string, and added its own nodes (LT9211, sensors, codecs). | rockchip-linux/kernel `develop-6.1`, `arch/arm64/boot/dts/rockchip/rk3399-sapphire-excavator-edp-avb.dts` |
| Kernel build | `4.19.111 (glorystar1@SERVER-SW) (gcc 6.3.1 Linaro 2017.05) #258 SMP PREEMPT Mon Nov 1 2021` | dmesg |
| U-Boot | `U-Boot 2017.09-dirty #glorystar1 (Nov 01 2021)`, Rockchip `next-dev` fork | strings in `uboot` partition |
| Android build | `rockchip/rk3399_Android10/...:10/QD4A.200805.003/...`, `ro.rksdk.version=RK30_ANDROID10-SDK-v1.00.00`, `ro.board.platform=rk3399`, `ro.product.board=rk30sdk`, VNDK 29 | `vendor/build.prop` |
| RAM | 4 GiB | dmesg (`Memory: 3911156K/4030464K`) |

**ODM:** the build user `glorystar1` / build host `SERVER-SW` matches the build tag (`glorystar1110...`). We found **no public trace** of a "Glorystar" RK3399 board, product line or source release. Searches for other smart or fitness mirrors on RK3399, and for RK3399 boards with an LT9211 driving a 1080p portrait panel, found only generic RK3399 signage players and industrial boards (Geniatech, Rikomagic, Advantech, Arbor). None of them is clearly this board. **(inference)** It is a typical Shenzhen-style "Rockchip SDK + EVB DT + a few drivers" design, so the stock DT is the only reliable hardware description we have. It is recorded in section 4.

### Peripherals (from stock DT + dmesg)

| Function | Part | Bus / pins (from DT) | Stock driver (4.19 BSP) |
|---|---|---|---|
| PMIC | RK808 | i2c0 @0x1b | `rk808` (MFD, regulators, clk, RTC) |
| CPU/GPU buck | SYR827, SYR828 (FAN53555 compatible) | i2c0 @0x40/0x41 | `fan53555` |
| RTC | HYM8563 | i2c0 @0x51 | `rtc-hym8563` |
| Audio codec | ES8323 (active, `simple-audio-card` on i2s0) | i2c1 @0x10 | BSP `es8323` |
| Audio codec | RT5651 (in DT, **probe fails on stock** `-22`) | i2c1 @0x1a | `rt5651` |
| Flash LED | SGM3784 (`gsm3784` in the i2c name list; it is a camera flash/torch driver, not a modem) | i2c1 @0x30 | BSP `sgm3784` |
| USB-C | FUSB302 | i2c4 @0x22 | BSP `fusb30x` |
| DSI→LVDS | Lontium LT9211, chip ID `18 01 e4` | i2c4 @0x2d | BSP vendor driver (`CONFIG_LT9211`) |
| IMU | MPU6500 | i2c4 @0x68 | Rockchip `sensors` framework (`mpu6500_acc/gyro`) |
| GPU | Mali-T860 MP4 (`arm,malit860`, Midgard) | ff9a0000 | ARM `midgard` kbase **r18p0-01rel0** built-in |
| Wi-Fi/BT | Broadcom **BCM4359 rev 9 (C0)** on SDIO (`02d0:4359`), AMPAK **AP6398S** module (DT still says `ap6354`) | sdio0 + uart0 | `bcmdhd` 1.579.77.41.22 (module) |
| Ethernet | RK3399 GMAC, external RGMII PHY | | `stmmac` / `dwmac-rk` |
| Touch | eGalax USB HID (`0eef:c002`) | USB | `hid-multitouch` (generic) |
| Camera | USB UVC `0bda:5018` | USB | `uvcvideo` (generic) |
| PCIe | present in DT, **link training fails** (nothing fitted) | | |

Wi-Fi files the stock driver loads: `fw_bcm4359c0_ag.bin`, `nvram_ap6398s.txt`, `clm_bcm4359c0_ag.blob` (all in `/vendor/etc/firmware`). BT patch: `BCM4359C0.hcd`.

`/vendor/lib/modules` contains `bcmdhd.ko` (vermagic 4.19.111), Realtek Wi-Fi modules, and a stale `mali_kbase.ko` built for **4.4.167** that is not used (the running Midgard driver is built into the kernel).

## 2. Kernel source options for RK3399

### 2a. Rockchip BSP kernels newer than 4.19

`github.com/rockchip-linux/kernel` today has the branches `develop-5.10` (5.10.252), `develop-6.1` (6.1.172, default) and `develop-6.12` (6.12.69). We checked the trees through the GitHub API:

- **RK3399 is still in all of them**, including `rk3399-android.dtsi` and our reference DT `rk3399-sapphire-excavator-edp-avb.dts` (5.10 and 6.1 checked).
- **`drivers/gpu/arm/midgard` is still there with `MALI_RELEASE_NAME ?= "r18p0-01rel0"` and the `platform/rk` glue** in 5.10, 6.1 and 6.12. That is the **same DDK release as the userspace blob on our vendor** (`libGLES_mali.so` = `v1.r18p0-01rel0`). The stock kernel's driver also reports `r18p0-01rel0 (UK version 10.6)`.
- `sound/soc/codecs/es8323.c` and `rt5651.c` are present.
- `drivers/net/wireless/rockchip_wlan/rkwifi` (bcmdhd) is present.
- `drivers/gpu/drm/bridge/lontium-lt9211.c` is present. It is the **upstream driver** (Marek Vasut, 2022), not the ODM driver.
- But `arch/arm64/configs` in `develop-6.1` has **no RK3399 config fragment**. The fragments are for RK3562/3566/3568/3576/3588/RV1126B. Rockchip's public Android SDKs on 5.10/6.1 target RK356x/RK3588. RK3399 Android 12 BSPs from board vendors (e.g. Advantech) still use **4.19** (4.19.232). We found **no official Rockchip RK3399 Android SDK on 5.10 or later**. **(inference)** RK3399 builds in the newer branches, but nobody tests it as an Android target.

### 2b. Mainline Linux

RK3399 is one of the best-supported Rockchip SoCs upstream (Chromebooks Gru/Kevin/Scarlet, Pinebook Pro, PinePhone Pro, RockPro64, Rock Pi 4, NanoPi M4/T4, Orange Pi 4, etc.). Relevant drivers:

| Our part | Mainline | Note |
|---|---|---|
| RK3399 VOP, DW-MIPI-DSI, HDMI, eDP | yes | `rockchipdrm`, `dw-mipi-dsi-rockchip` |
| Mali-T860 | **panfrost** (kernel) + Mesa Panfrost (userspace) | GLES only. No Vulkan for Midgard **(our understanding: PanVK targets Bifrost/Valhall)** |
| LT9211 | `drivers/gpu/drm/bridge/lontium-lt9211.c`, **since v5.19** (absent in v5.18, present in v5.19) | Only single-link DSI → single-link LVDS was tested upstream. Dual-link register setup is present but untested (patch cover letter). Chip ID check compares only the first two bytes (`18 01`), so our `e4` revision passes |
| RK808, FAN53555, HYM8563 | yes | |
| FUSB302 | yes (`tcpm/fusb302`) | Different DT binding from the BSP `fusb30x` |
| MPU6500 | yes (`iio/imu/inv_mpu6050`) | IIO, so Android would need an IIO sensors HAL |
| ES8323 | **no `everest,es8323` compatible** | Mainline `es8328` (`everest,es8328/es8388`) is the closest. Whether ES8323 works with it is **unverified** |
| RT5651 | yes | Fails to probe on stock anyway |
| BCM4359 SDIO | **brcmfmac** knows chip 4359 (`brcmfmac4359-sdio`) | Needs the AP6398S firmware + nvram renamed. **(inference)** The bcmdhd firmware from the vendor is the same FullMAC firmware and usually works with brcmfmac. CLM blob as well |
| BT (BCM4359C0 on UART0) | `hci_bcm` via serdev | Needs `BCM4359C0.hcd` |
| Video decode | `hantro` (VPU), `rkvdec` (H.264/VP9/HEVC on newer kernels), V4L2 stateless | The BSP uses Rockchip `mpp_service` + MPP userspace instead. Android needs a V4L2-stateless Codec2 HAL or software decoding |

### 2c. Android Common Kernels / GKI

`android12-5.10`, `android13-5.10/5.15`, `android14-5.15/6.1`, `android15-6.6`, `android16-6.12`. GKI is a generic arm64 kernel. Board support would have to come as **vendor modules**: Rockchip's BSP drivers (midgard, rkwifi, es8323, mpp, ...) or mainline drivers built out of tree. Rockchip's `develop-*` trees are designed to be GKI-compatible for their newer SoCs. **(inference)** For RK3399 this adds module-ABI work without making anything easier than building a non-GKI kernel from `develop-6.1`, or mainline + Android patches the way GloDroid does it. GKI compliance is only *required* for devices launching with Android 12+. For a hobby port it is optional.

## 3. The compatibility walls

### 3a. The vendor partition (Android 10, VNDK 29) and Android 16+

*This section is about Google's official GSIs. Community Treble GSIs (TrebleDroid/Doze-off patches) restore VNDK v29 and `29.0.cil` and patch the loader, and Android 16/17 run on this kernel with them (status note at the top).*

This is the most important finding. It is about the **vendor**, not only the kernel:

- **netbpfload kernel floor** (`packages/modules/Connectivity/bpf/loader/NetBpfLoad.cpp`, `main`). It fails hard if the kernel is too old: Android S/T need 4.9, U needs 4.14, **V (15) needs 4.19**, and **25Q2 (Android 16) needs 5.4**. 25Q2 also requires a 64-bit kernel. Non-LTS kernels or LTS kernels below a minimum sublevel (4.19.236, 5.4.186, 5.10.199, 5.15.136, 6.1.57) give only a warning. Our 4.19.111 is therefore **OK for Android 15** (warning only) and **fatal for Android 16+**.
- **VNDK v29 is gone in Android 16.** The AOSP project `platform/prebuilts/vndk/v29` has `android13-release`, `android14-release` and `android15-release` branches, but **no `android16-release`** (HTTP 404). `prebuilts/vndk/v30` has one. **(inference)** Android 16+ GSIs no longer carry the VNDK 29 libraries that the Android 10 vendor HALs (gralloc, hwcomposer, audio, camera, Mali blob) link against. A newer kernel under an Android 16 GSI would still leave the stock vendor HALs without their libraries.
- The SELinux compat mapping `29.0` is still in `system/sepolicy/private/compat` on `android16-release` and `main`, so the SELinux side is not what breaks.
- **What the Android 17 attempt actually shows.** The pstore console of the failed Google A17 boot ([linux-notes.md](linux-notes.md#dsu-test-of-the-official-android-17-gsi-dp11261030003-fails-in-first-stage-init)) shows first-stage init creating `system_gsi`, then "Compiling SELinux policy" (`secilc`, the precompiled vendor policy hash does not match the GSI). The device then **reboots to `bootloader` at 5.77 s, before second-stage init**. The pstore does not print why init gave up (later analysis: no `29.0.cil` in Google's A17 GSI, so `secilc` fails). Either way, it died **before** netbpfload could run, so this log does not prove the BPF loader is the (only) blocker for Android 17 on this device.

Conclusion **(inference)**: with Google's GSIs on the stock vendor, Android 15 is probably the ceiling, and a newer kernel can't raise it unless the vendor is replaced too. *(Community GSIs got past this ceiling on the stock kernel; see the status note.)*

### 3b. GPU: Mali r18p0 blob vs. a new kernel

- The vendor's `libGLES_mali.so` is **r18p0-01rel0** (Midgard). It talks to the kernel through the kbase UK ABI 10.6. ARM's kbase ABI is tied to the DDK release, so a newer kbase release would break it.
- Good news: **Rockchip's 5.10, 6.1 and 6.12 BSP branches still ship midgard r18p0** with the RK platform glue. **(inference)** A `develop-6.1` kernel could keep the existing Mali userspace working on the existing vendor. That makes "new BSP kernel + stock vendor + Android ≤15 GSI" a realistic experiment. It does not help Android 16 because of 3a.
- Mainline route: **panfrost + Mesa** replaces the blob. That means replacing the Rockchip `gralloc.rk30board` / `hwcomposer.rk30board` (HIDL composer 2.1, Rockchip gralloc0) with **drm_hwcomposer + minigbm or gbm_gralloc + Mesa**. That stack is used by GloDroid, Android-RPi, AOSP `device/generic/*` and the Linaro/Collabora mainline-Android work. It works on stock AOSP, but the result is a **full device build**, not a GSI-on-stock-vendor setup.

### 3c. Bootloader and boot image

- U-Boot is Rockchip 2017.09 `next-dev`. The boot image is **Android boot header v2** (page 2048; kernel 26,216,456 bytes uncompressed arm64 `Image`; ramdisk 803,483 bytes; `second` = a 228,352-byte Rockchip **RSCE** resource with `rk-kernel.dtb`, `logo.bmp`, `logo_kernel.bmp`; plus a v2 `dtb` section of 110,422 bytes, byte-identical to the RSCE DTB). The `dtb` partition is empty (all zero). The `dtbo` partition has one overlay that adds `androidboot.boot_devices=fe330000.sdhci` and the reboot-mode magic values.
- U-Boot builds most of the command line itself (`androidboot.*`, `storagemedia`, serial number, `earlycon`) and applies DTBO. vbmeta has verification disabled (flags=2), and the device boots "orange". **(inference)** A self-built header-v2 boot image with a new `Image` + our DTB in RSCE/v2-dtb should be accepted. Rockchip uses the same U-Boot generation to boot 5.10 kernels on RK356x. Boot header **v3/v4 + `vendor_boot`** (GKI style) support in this specific 2021 build is **unverified**, so stay on v2.
- The `boot` partition is **32 MiB**. The stock uncompressed Image is already 26 MiB (28.5 MiB `image_size`). A fat 6.x kernel may need `Image.gz`/`Image.lz4` (U-Boot support for that is unverified), fewer built-ins, or a GPT change (possible; we have a verified full backup).
- Console: the BSP uses the FIQ debugger (`ttyFIQ0`) on UART2 (`0xff1a0000`, 1500000 baud). Mainline uses `ttyS2` at the same address.
- BL31/TEE: stock `trust` (Rockchip BL31, OP-TEE v1 "armv7sec"). The kernel warns `ARM_SMCCC_ARCH_WORKAROUND_1 missing from firmware` (old BL31). Mainline RK3399 works with Rockchip's rkbin BL31. Mainline TF-A also supports RK3399 if needed. Keymaster/gatekeeper on stock use Rockchip TEE TAs, which a new vendor would have to replace with software implementations.
- Recovery: maskrom + the verified full eMMC backup make all of this reversible.

### 3d. Display bring-up data (needed for any port)

From the stock DTB (`boot` image) and the stock driver's log:

- **DSI host:** `dsi@ff960000` (DSI0), fed by **VOP-big** (`vopb`), `dsi,lanes = 4`, `dsi,format = 0` (RGB888), `dsi,flags = 0xa03` = `MODE_VIDEO | VIDEO_BURST | MODE_EOT_PACKET | MODE_LPM` (4.19 flag numbering). Final DSI link: **992 Mbit/s × 4 lanes**.
- **"Panel"** (`simple-panel-dsi` under DSI0, native mode `timing1`). This is really the LT9211 input timing, and it is **CEA-861 1080p60**:

  | clock | hactive | hfp | hsync | hbp | vactive | vfp | vsync | vbp | polarities |
  |---|---|---|---|---|---|---|---|---|---|
  | 148.5 MHz | 1920 | 88 | 44 | 148 | 1080 | 4 | 5 | 36 | all 0 in DT; LT9211 reports `sync_polarity = 15` |

  (An unused `timing0` is 1280x800 @ 72 MHz, left over from an EVB panel.) The LCD is physically used in portrait (1080x1920). The link carries a **landscape 1920x1080** frame, and rotation happens in the Android display stack.
- **LT9211** at i2c4 (`i2c@ff3d0000`) addr `0x2d`, ODM binding: `reset_gpio = GPIO4_D2` (gpio 154), `enable_gpio = GPIO2_B1` (gpio 73), `panel_gpio = GPIO1_D0`, `out_ports = 3`, `backlight = <&backlight>`. Driver log: `OUTPUT_LVDS`, `pa_lpn = 0x55`, `fmt = 0xa`, PCR locks at 148.5 MHz. **(inference)** `out_ports = 3` = LVDS port A + B, i.e. **dual-link LVDS**, which a 148.5 MHz pixel clock needs anyway. That is exactly the mode the mainline driver has *not* tested.
- **Unknown and needed:** LVDS data mapping (VESA vs JEIDA, 24 vs 18 bpp) and even/odd port order. The ODM driver hard-codes them. They can be read from the running stock system (LT9211 registers `0x8559` bit 7 = JEIDA, `0x823b` bit 7 = dual-port, `0x8646` = even/odd swap, `0x855c`) with `i2cget -f -y 4 0x2d` after selecting the register page. This was **not done** here (no device access).
- **Backlight:** `pwm-backlight` on PWM0 (`pwm@ff420000`), period 200,000 ns (5 kHz), `enable-gpios = GPIO1_B5`, 256-step table with a floor of 30, default level 200.
- Other GPIOs: headset detect `GPIO4_D4` (active low), speaker amplifier enable `GPIO1_C7` (`spk-con-gpio` on the codec nodes), Wi-Fi host-wake `GPIO0_A3`, BT reset `GPIO0_B1`, BT wake `GPIO2_D2`, BT host-wake `GPIO0_A4`, FUSB302 `int-n = GPIO1_A2`.

### 3e. Wi-Fi/BT firmware

Firmware is on the vendor partition (`fw_bcm4359c0_ag*.bin`, `nvram_ap6398s.txt`, `clm_bcm4359c0_ag.blob`, `BCM4359C0.hcd`). With a BSP kernel, `rkwifi/bcmdhd` loads them as today. With brcmfmac they must be renamed (`brcmfmac4359-sdio.bin/.txt/.clm_blob`). These are redistributable-in-practice vendor blobs, but they are **not** to be committed here. Take them from the device.

### 3f. Camera and touch

USB UVC (`uvcvideo`) and USB HID (`hid-multitouch`) are generic in every kernel. On a self-built AOSP the camera goes through the AOSP **External Camera HAL**, which needs no Rockchip blob.

### 3g. Audio

ES8323 on I2S0 via `simple-audio-card` (stock routing warnings show the DAPM routes are wrong even on stock). BSP 5.10/6.1 has the same `es8323` driver. Mainline would need `es8328` to accept the ES8323 (unverified) or a port of the BSP driver. A self-built AOSP can use the generic tinyalsa audio HAL.

## 4. Similar projects and communities

- **GloDroid** (`github.com/GloDroid`, community ports in `github.com/GloDroidCommunity`). AOSP on mainline kernels with Mesa, drm_hwcomposer, gbm_gralloc/minigbm and the mainline U-Boot fork. It is the closest template. Status as of this writing:
  - `pine64-pinephonepro` (RK3399S): **Android 13**, last updated Aug 2023.
  - `rockchip-series` (contains an `opi4` = Orange Pi 4 / RK3399 target, `rockchip_defconfig`): **Android 13**, last updated May 2023.
  - `raspberry-pi`: **Android 15**, updated May 2026.

  So the RK3399 targets have been dormant for about three years. Rebasing them to Android 15/16 is work. GloDroid's 2021 Linaro Connect talk describes the stack (megi's kernel integration branch + Android common kernel patches).
- **Rockchip mainline**: the `linux-rockchip` mailing list, IRC `#linux-rockchip` (OFTC). Collabora's Panfrost work on Rock Pi 4 (RK3399).
- **Armbian, LibreELEC, postmarketOS (PinePhone Pro, Pinebook Pro)**: maintain mainline RK3399 kernels and DT patches, useful for a Linux-first hardware check.
- **TrebleDroid** (phhusson): GSIs and patches for old vendors. The best place to ask whether Android 16+ GSIs can still be made to work on VNDK 29 vendors.
- No public project for this mirror or for "Glorystar" RK3399 boards was found. An LT9211 + Android 14 example exists only for RK3588 (Forlinx).

## 5. Paths, effort and risk

| Path | What it gets us | Effort **(estimate)** | Main risks |
|---|---|---|---|
| **A. Stay on the stock kernel, try an Android 14/15 GSI** | Android 15 at most with Google's GSIs; **done differently: community Android 16/17 GSIs boot on the stock kernel** (status note) | Days (same method as the Android 13 port) | VNDK/HAL quirks on 15; netbpfload only warns on 4.19.111 |
| **B. Rockchip `develop-6.1` (or 5.10) kernel + stock vendor + GSI ≤15** | Newer kernel, same blobs (midgard r18p0 matches); a hardware-validation step towards C | 2–6 weeks part-time | No RK3399 Android config upstream; ODM drivers (LT9211 dual-link, sensors, fusb30x) to port; boot size; vendor `init.rc`/`ueventd` assumptions about 4.19 |
| **C. Full AOSP 15/16 device build, GloDroid style** (mainline or BSP kernel, panfrost + Mesa, drm_hwcomposer, minigbm, generic AOSP HALs) | Android 16/17 is possible; no dependency on Android 10 blobs; updatable | 2–4+ months part-time, AOSP build host (~300+ GB disk, 32–64 GB RAM) | GLES-only GPU (no Vulkan on Midgard); video decode via V4L2 stateless; audio/sensors HALs; keeping up with AOSP |
| D. Android 16 GSI on stock vendor + new kernel + backported VNDK 29 libs | Theoretically Android 16 without a full build | Unknown | VNDK 29 removed upstream; fragile, unsupported |

**Recommendation (inference):** do A first (cheap; it also answers whether Android 15 runs). Then do B as a gate: boot a `develop-6.1` kernel with a DT based on `rk3399-sapphire-excavator-edp-avb.dts` + the data in 3d, and confirm display, GPU, Wi-Fi and audio on the known-good Android 13 setup. Before any port, read the LT9211 LVDS registers on the stock system. Only if Android 16+ is really wanted, go to C, starting from GloDroid's RK3399 (`opi4` / PinePhone Pro) trees and the mainline kernel. B's DT work carries over.

## Blockers (ranked)

1. **Vendor API 29 (Android 10 vendor) is not supported by Google's Android 16+ GSIs** (VNDK v29 prebuilts gone in `android16-release`). A new kernel alone does not get Google's Android 16/17 GSIs running; that needs our own vendor, i.e. a full device build (path C). Community Treble GSIs avoid this (status note).
2. **GPU userspace.** The Mali r18p0 blob only works with a midgard r18p0 kernel driver (available in Rockchip 5.10/6.1/6.12) and with Android-10-era HALs. Leaving it means panfrost + Mesa + drm_hwcomposer + minigbm: GLES only, no Vulkan.
3. **Display path.** LT9211 in (very likely) dual-link LVDS mode at 148.5 MHz. The mainline driver has not been tested in that mode. LVDS data mapping and port order are unknown and must be read from the running stock system. Without a working panel there is no usable device, and HDMI is the only fallback.
4. **No maintained RK3399 Android kernel base on 5.10+.** Rockchip's Android SDKs on 5.10/6.1 do not target RK3399, and GloDroid's RK3399 ports have been dormant since 2023 (Android 13). Someone has to own the config and the rebase.
5. **Boot constraints.** U-Boot 2017.09: header v2 only (v3/v4 unverified), RSCE/DTBO handling, 32 MiB `boot` partition vs a 26 MiB stock Image. Old BL31. TEE-backed keymaster/gatekeeper.
6. **Wi-Fi/BT driver choice.** bcmdhd (BSP) vs brcmfmac (mainline) for BCM4359/AP6398S. Firmware must come from the device.
7. **Smaller items:** ES8323 has no mainline compatible; MPU6500 and FUSB302 use different frameworks/bindings in mainline; video decode moves from Rockchip MPP to V4L2 stateless (and the BSP `rkvdec` VP9 IOMMU panic is already known on stock).

## Sources

Local (in this project, not published: no serials, no blobs):
- Stock `/proc/config.gz`, `dmesg`, `/proc/cmdline`, i2c/SDIO/USB listings from the device; pstore console of the Google Android 17 GSI attempt.
- Offline parsing of the eMMC backup: `boot` (header v2, RSCE, DTB decompiled with a small Python FDT parser), `dtbo`, `dtb` (empty), `uboot` strings; `vendor` image via `debugfs` (`build.prop`, `/lib/modules`, `/etc/firmware`, `libGLES_mali.so` version string).

Public:
- Rockchip BSP kernel: <https://github.com/rockchip-linux/kernel> (branches `develop-5.10`, `develop-6.1`, `develop-6.12`; `drivers/gpu/arm/midgard/Kbuild`, `arch/arm64/boot/dts/rockchip/rk3399-sapphire-excavator-edp-avb.dts`, `drivers/gpu/drm/bridge/lontium-lt9211.c`, `sound/soc/codecs/`, `drivers/net/wireless/rockchip_wlan/`)
- Mainline LT9211 driver: <https://github.com/torvalds/linux/blob/master/drivers/gpu/drm/bridge/lontium-lt9211.c>; original patch series: <https://lore.kernel.org/dri-devel/20220419143958.94873-2-marex@denx.de/T/>
- Mainline ES8328 and brcmfmac: `sound/soc/codecs/es8328-i2c.c`, `drivers/net/wireless/broadcom/brcm80211/brcmfmac/sdio.c` (torvalds/linux master)
- NetBpfLoad kernel checks: <https://android.googlesource.com/platform/packages/modules/Connectivity/+/refs/heads/main/bpf/loader/NetBpfLoad.cpp>
- VNDK prebuilts: <https://android.googlesource.com/platform/prebuilts/vndk/v29/> (branches), <https://android.googlesource.com/platform/prebuilts/vndk/v30/>
- SELinux compat mappings: <https://android.googlesource.com/platform/system/sepolicy/+/refs/heads/android16-release/private/compat/>; <https://source.android.com/docs/security/features/selinux/compatibility>
- GloDroid: <https://github.com/GloDroid/glodroid_manifest>, <https://github.com/GloDroidCommunity> (`pine64-pinephonepro`, `rockchip-series`, `raspberry-pi`); Linaro Connect LVC21-319 talk: <https://static.linaro.org/connect/lvc21/presentations/lvc21-319.pdf>
- drm_hwcomposer: <https://android.googlesource.com/platform/external/drm_hwcomposer/>
- Panfrost on RK3399 (Collabora, Rock Pi 4): <https://www.collabora.com/news-and-blog/blog/2019/08/06/rockpi-panfrost-wayland/>
- RK3399 Android 12 BSP on kernel 4.19 (Advantech): <https://docs.aim-linux.advantech.com/docs/bsp/rockchip/Android/Android12/RK3399/>
- LT9211 on RK3588 + Android 14 (Forlinx): <https://www.forlinx.net/article_view_802.html>
