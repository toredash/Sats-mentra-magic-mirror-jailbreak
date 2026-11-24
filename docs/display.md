# The mirror's display, touch and backlight (measured 2026-11-20)

Measured on one SATS Mentra Rflex (RK3399) running LineageOS 23.2 / Android 16 as a DSU guest on the stock Android 10 vendor and kernel 4.19.111. Sources: `dumpsys display`, `/sys/kernel/debug/dri/0/summary`, `/sys/class/drm`, `getevent -lp`, `/sys/class/backlight`, and the stock device tree (see [kernel-feasibility.md](kernel-feasibility.md), section 3d). Anything marked "derived" is calculated, not read.

## Summary

| Property | Value | Source |
|---|---|---|
| What Android sees | 1080 x 1920 portrait, 60 Hz, one mode, no HDR, colour mode 0 (native) | `dumpsys display` |
| What the SoC drives | **1920 x 1080 landscape, 1080p60** (CEA-861 timing), RGB888 | DRM summary, DT |
| Rotation | `installOrientation=1` (90°): the display stack rotates; the panel is mounted in portrait | `dumpsys display` |
| Density | `ro.sf.lcd_density=240` (hdpi). Android reports `xDpi=yDpi=320`; the real pixel density is ~102 ppi (derived) | build.prop, `dumpsys display` |
| Active area | **~264 x 468 mm, ~21.2–21.5" diagonal** (derived from the touch controller's units per mm, below) | derived |
| Signal chain | VOP-big (`ff900000.vop`) → MIPI-DSI0 (4 lanes x 992 Mbit/s, video burst) → **Lontium LT9211** (i2c4 @ `0x2d`) → LVDS (very likely dual-link) → LCD | DRM summary, DT, kernel log |
| Second output | `card0-HDMI-A-1` exists (VOP-lit `ff8f0000`), disconnected. Whether a connector is fitted on the board is unknown | `/sys/class/drm` |
| Scan-out format | `AB24` with **AFBC** on win0 | DRM summary |

## Timing (from the DRM summary of the running system)

```
Display mode: 1920x1080p60   clk[148500] real_clk[148500]   bus_format RGB888_1X24
H: 1920 2008 2052 2200    (hfp 88, hsync 44, hbp 148)
V: 1080 1084 1089 1125    (vfp 4,  vsync 5,  vbp 36)
```
This matches the stock DT `timing1` (`simple-panel-dsi` under DSI0). An unused `timing0` (1280x800 @ 72 MHz) is left over from Rockchip's EVB.

## Touch

| | |
|---|---|
| Controller | **eGalax** "eGalaxTouch P80H84 2358 v00_M05 k4.10.142", USB HID (`/dev/input/event6`) |
| Axes | `ABS_X/ABS_Y` and `ABS_MT_POSITION_X/Y`: 0–16383 |
| Resolution | X 62 units/mm, Y 35 units/mm → active area **264 x 468 mm** (16383/62, 16383/35) |
| Multitouch | `ABS_MT_SLOT` 0–9 (10 contacts), `ABS_MT_TRACKING_ID` |
| Wake from touch | No. Android doesn't wake the panel on touch here; upstream adds a small `tw_daemon` (evdev → `KEYCODE_WAKEUP`). With doze + backlight blanking it takes 0.5 s, see [Fast touch-to-wake](#fast-touch-to-wake-05-s-instead-of-34-s-how-to) |

Other input devices: `gpio-keys`, `adc-keys`, `rk_headset`, `Typec_Headphone`, the webcam's button (`RGB Camera`), and `gsensor`/`gyro` (MPU6500).

## Backlight

| | |
|---|---|
| Driver | `pwm-backlight` on PWM0 (`pwm@ff420000`), 5 kHz (period 200,000 ns), enable GPIO1_B5 |
| Range | `/sys/class/backlight/backlight`: 0–255 (Android `screen_brightness` maps 1:1; 102 when measured) |
| DT brightness table | 256 steps with a floor of 30; default level 200 |

## Sensors that affect the display

Android lists a hardware **light sensor** and a **magnetometer (compass)**, but **neither exists**. The kernel only finds the MPU6500 on i2c4 @ `0x68` (accelerometer + gyroscope; stock dmesg `sensor_probe:initialized ok` for `mpu6500_acc` and `mpu6500_gyro`). There is no `/dev/lightsensor` or compass device node. The light sensor and compass entries come from Rockchip's generic sensors HAL, which advertises every sensor type whether or not the chip is fitted; with auto-brightness on, Android never receives a lux value (`mLastObservedLux=0`, `mAmbientLuxValid=false`). There is no proximity sensor either, so nothing can wake the mirror when someone walks up to it — only touch (via `tw_daemon`) or a button. In CTS Verifier, light, compass and proximity tests are not applicable. `gsi-mirror-extras.sh` hides the fake light sensor and compass with `<unavailable-feature>` and forces auto-brightness off ([linux-notes.md](linux-notes.md#mirror-specific-tuning-gsi-mirror-extrassh-v2-first-boot-block-2026-11-21)). This section is the reference for the sensor situation; other docs link here.

## Open questions

- LVDS data mapping (VESA/JEIDA, 24/18 bpp) and even/odd port order are hard-coded in the ODM's LT9211 driver. They can be read from LT9211 registers on the running stock system (see kernel-feasibility.md 3d). Only needed for a kernel port.
- The panel model and manufacturer are unknown (no EDID over LVDS; read the label on the panel if the mirror is ever opened).
- Is the HDMI output physically present?

## Wake latency (measured 2026-11-23, Android 17 DSU)

Screen off → on takes **~2.97 s** (4 runs: 2957–2975 ms, `PowerManagerService: Screen on took … ms`). The framework part is fast: "Unblocked screen on after ~65 ms". Almost all of the time is SurfaceFlinger `setPowerMode(ON)` (~2.91 s, `LocalDisplayAdapter: SF.setDisplayPowerMode took …ms`), which blocks in the vendor kernel's LT9211 bridge init: chip ID → timing set (+~0.3 s) → MIPI PCR (+~0.3 s) → `pcr unstable!!!!` polled every ~200 ms (typically 4×) → LVDS output, TX PLL lock → dessc clock (~0.3 s more). The delays are fixed `msleep`s and polling in the ODM driver, so they are the same on every Android version; only a kernel change could shorten them. Measure with:

    adb shell 'input keyevent SLEEP; sleep 4; logcat -c; dmesg -C; input keyevent WAKEUP; sleep 4; logcat -d | grep -E "setDisplayPowerMode took|Screen on took"; dmesg | grep -i lt9211'

A userspace way around it would be to keep the display powered and turn only the backlight off ("fake sleep"), at the cost of keeping the panel bridge and GPU composition running. Confirmed in a test: with doze + always-on display enabled, waking made no `setPowerMode` call at all, but the backlight stays at level 1 (visible) unless a root helper turns it off, and the panel and bridge stay powered (power not measured). **Adopted 2026-11-24** (image r4+): doze stays on and `gpu_tune.sh` writes backlight 0 through an init trigger while Dozing; touch → light 0.44–0.50 s instead of 3.4–3.5 s. See linux-notes.md "Display/responsiveness analysis".

## Fast touch-to-wake: 0.5 s instead of 3.4 s (how-to)

Result (Android 17 DSU, 2026-11-24, image r4+): touch → backlight on in **0.44–0.50 s** (was 3.4–3.5 s), presence-detector wake ~0.1 s. It works on any Android image over the stock vendor because it only uses Android settings, one init trigger and two small shell services. The 3 s comes from the kernel's LT9211 bridge init (previous section), which runs every time the display is powered on. The trick is to **never power the display off**: Android goes to "Dozing" (always-on display) instead of "Asleep", which keeps the VOP, DSI and LT9211 running, and only the backlight goes to 0.

Four parts. `gsi-mirror-extras.sh` installs all of them (steps 4 and 12, first-boot block v7):

1. **Doze + always-on display.** Asleep becomes Dozing and the display stays powered, so a wake makes no `setPowerMode` call:

       adb shell settings put secure doze_enabled 1
       adb shell settings put secure doze_always_on 1

2. **Backlight 0 while dozing.** Android's lowest doze brightness is backlight level 1, which is faintly visible, and `doze_brightness` settings can't go lower. The shell user cannot write sysfs, so an init trigger does it (in `zz_mirror.rc`):

       on property:debug.mirror.bl=0
           write /sys/class/backlight/backlight/brightness 0

   and a shell service (`tools/linux/mirror/gpu_tune.sh`, loop every 1 s) sets the property when the backlight is 1 and `dumpsys power` reports `mWakefulness=Dozing`:

       setprop debug.mirror.bl 0; setprop debug.mirror.bl idle   # "idle" re-arms the trigger

   On wake Android writes the real brightness itself, so nothing has to restore it. `setprop debug.mirror.doze_blank 0` keeps the dim doze backlight instead.
3. **Touch → wake.** Android doesn't wake this panel on touch. `tools/linux/mirror/tw_daemon.sh` (v2) reads the eGalax evdev node and sends `KEYCODE_WAKEUP` when the screen is off. It reads the screen state from sysfs instead of running `dumpsys power` for every touch, which saves ~90 ms per touch over upstream v1. It treats backlight 0 as off, so it wakes from blanked doze too. With `doze_blank 0` the dim level 1 looks "on" to tw_daemon, so it does not send a wake (not tested).
4. **Manual brightness.** The "light sensor" doesn't exist (see Sensors), so auto-brightness means backlight 1. `mirror_setup.sh` sets `screen_brightness_mode 0` at every boot, because the Mentra launcher switched it back on once.

Cost: the display pipeline stays on while asleep. After 15 min idle the SoC sits ~2.7 °C warmer than in full sleep (38.2 vs 35.5 °C; memory clock 856 vs 328 MHz). That is roughly 0.3–0.5 W (estimate, no power meter). See [display-performance-analysis.md](display-performance-analysis.md) section 6.

**Doze timeout (fast first, then full off).** Keeping the display powered all night costs power for nothing, so `gpu_tune.sh` powers it off completely after a while asleep: after `persist.debug.mirror.doze_timeout` seconds (default **1800 = 30 min**) it runs `cmd power suppress-ambient-display mirror true`. That works as the shell user, no root needed. Android stays in Dozing, but the doze screen state becomes OFF, SurfaceFlinger sets power mode 0, and the LT9211 is powered down. The next wake goes through the slow path again (3.0–3.4 s). After the wake the suppression is lifted, and the next sleep starts with a fast-wake doze period again. So: in use = 0.5 s wakes; left alone for 30 min = full off; first touch after that = 3.4 s. Tested with a 20 s timeout: logcat `gpu_tune: doze timeout (20 s): display powered off`, then `Screen on took 3070 ms`, then the next wake was fast again. (Changing `doze_always_on` while already dozing has no effect until the next sleep, and `cmd dreams stop-dreaming` needs root. That is why suppression is used.)

Switching it on and off (all over adb, live, no reboot; `persist.*` survives reboots):

| Want | Command |
|---|---|
| Fast wake, display off after 30 min asleep (default) | `adb shell setprop persist.debug.mirror.doze_timeout 1800` |
| Other timeout, e.g. 2 h | `adb shell setprop persist.debug.mirror.doze_timeout 7200` |
| Always fast wake (display never powered off) | `adb shell setprop persist.debug.mirror.doze_timeout 0` |
| Always full off (old behaviour, 3.4 s wake, lowest power) | `adb shell settings put secure doze_always_on 0; adb shell settings put secure doze_enabled 0` |
| Back on | `adb shell settings put secure doze_enabled 1; adb shell settings put secure doze_always_on 1` |
| Keep the faint doze backlight (level 1) instead of black | `adb shell setprop debug.mirror.doze_blank 0` (until reboot) |
| Check the state | `adb shell 'dumpsys power \| grep -m1 mWakefulness=; cat /sys/class/backlight/backlight/brightness; cmd power list-ambient-display-suppression-tokens'` (token `mirror` listed = timed out, display off) |

Measure (tap injected straight into the touch node, timed against the backlight):

    adb push tools/linux/bench/wake.sh /data/local/tmp/ && adb shell sh /data/local/tmp/wake.sh 5

## Colour mode and composition

The display HAL is the vendor's HWC 1.4 behind `HWC2On1Adapter`; it can't apply a colour transform. Any colour matrix other than identity (Android 17's default "Boosted" saturation, night light, colour correction) therefore sends **every layer to GPU composition**, which made 1080p UI janky. With Natural colours (`display_color_mode 0`) the layers use the VOP's overlay planes. Only 2 VOP windows can scale, so at a reduced `wm size` some layers (status/navigation bar) still go through the GPU; at native 1080p all of them are on overlays. Avoid night light for the same reason. See linux-notes.md "Colour mode and GPU tuning".

**But the overlay path flickers (2026-11-24):** with all layers on overlays, Firefox showed flickering icons while scrolling bt.no; with GPU composition (Boosted) the flicker was gone. The image therefore defaults to Boosted (GPU composition) again; see linux-notes.md "Overlay flicker → back to Boosted".
