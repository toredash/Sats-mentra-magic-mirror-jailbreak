# SATS mirror: display, wake, presence, boot and thermal analysis (2026-11-24)

Android 17 (Infinity-X 4.2, sticky DSU guest), native 1080p, RK3399 / Mali-T860 / LT9211 MIPI→LVDS bridge.
All numbers measured on the mirror today unless marked. Image measured: `a17/infx-4.2-20261120-r6.img`; r7 (installed later the same day) adds the items under "Later the same day" at the end.

## Short answers

| Question | Answer |
|---|---|
| Is "Boosted" good or bad? | It is a colour setting with a side effect: on this display HAL any colour matrix makes the **GPU draw every frame** (CLIENT composition). That avoids the **icon flicker** the overlay path showed in Firefox, but it is slower. With the screen-on clock floors (GPU 800 MHz, memory 856 MHz, CPU boost) Settings scrolls as smoothly as with overlays (~4 % janky frames). In Firefox, overlays still win (~50 fps vs ~43 fps) because Gecko is GPU-bound either way. Not a contradiction: **Boosted + floors** = no flicker and smooth UI. |
| Touch → screen in < 3 s? | **Yes: 0.44–0.50 s** (was 3.4–3.5 s), by keeping the display powered while asleep (doze) and switching only the backlight off. |
| Presence detector faster? | Wake itself ~0.1 s now (was ~3 s). Detection ~1.4 s → **~0.9 s** with fps 5 at the same CPU cost. |
| Boot faster? | Reboot → ready **57.7–60.4 s → 50.2–54.2 s** (boot animation fix). |
| Services to disable? | Three useless persistent apps stripped. RAM is not a bottleneck (2.4 GB free, swap unused). The largest idle CPU users are the presence camera pipeline and **Firefox with a news page left open**. |
| High temperature at high clocks over time? | No. 30 min of continuous Firefox scrolling at full clocks: **50–58 °C**, levels off, no throttling. All 6 CPU cores at 100 % for 10 min: 69.4 °C, still under the first trip point (70 °C), no throttling. |

## 1. Composition and scrolling

The vendor display HAL is HWC 1.4 behind `HWC2On1Adapter`. It can put up to 4 layers on the VOP's hardware planes ("overlays", DEVICE) but cannot apply a colour matrix, so any colour transform (Boosted saturation, night light, colour correction) forces everything through the GPU (CLIENT).

**Settings scroll, 1080p, `dumpsys gfxinfo`, 3 runs each (janky frames / p90):**

| Composition | Clocks while screen on | Janky | p90 |
|---|---|---|---|
| GPU (Boosted) | stock (GPU 200 MHz floor) | 18–27 % | 29 ms |
| GPU (Boosted) | GPU ≥ 400 MHz + always_on | 9.5–16.5 % | 23–28 ms |
| GPU (Boosted) | GPU ≥ 800 MHz | 4.9–9.8 % | 19–27 ms |
| GPU (Boosted) | memory ≥ 856 MHz | 5.8–16.9 % | 19–25 ms |
| **GPU (Boosted)** | **GPU 800 + memory 856 + CPU boost (installed)** | **3.3–5.7 %** | **16–18 ms** |
| Overlays (Natural) | stock | 6.2–8.1 % | 22–24 ms |
| Overlays (Natural) | GPU 400 + always_on | 4.9 % (mean) | 18 ms |

**Firefox (Fennec) on bt.no, 16 flings, Gecko surface frame pacing from SurfaceFlinger, 3 runs each:**

| Composition | Floors | fps | frames > 34 ms |
|---|---|---|---|
| GPU (Boosted) | on | 42–46 | 5.0–7.8 % |
| GPU (Boosted) | off | 41–43 | 6.3–9.5 % |
| Overlays (Natural) | on | 48–51 | 4.4 % |
| Overlays (Natural) | off | 50–51 | 3.8–4.4 % |

- The floors help light UI (launcher, Settings, Mentra) where the governors otherwise idle at their lowest steps. They do nothing for Firefox, which already drives the GPU to 800 MHz.
- **Overlay flicker:** with Natural, Firefox icons flickered while scrolling (the Gecko SurfaceView's source crop changes every frame). Nothing is logged. So the image stays on Boosted. Avoid night light and other colour transforms for the same reason, because they force GPU composition.
- The CPU boost (`go_hispeed_load` 99 → 85 %, `min_sample_time` 40 → 80 ms) measured 7 → 4 % janky frames but was not noticeable in use. It is on by default as part of the floors and costs nothing measurable.

## 2. Thermals (worst case)

Logged every 10 s (SoC/GPU temperature, CPU/GPU/memory clocks, thermal cooling states):

| Phase | SoC temp | Clocks | Throttling |
|---|---|---|---|
| Firefox scroll, 0–10 min | 50.6–56.1 °C | A72 1.8 GHz, GPU 800 MHz | none |
| Firefox scroll, 10–20 min | 51.7–57.2 °C | same | none |
| Firefox scroll, 20–30 min | 52.8–57.8 °C | same | none |
| 6 cores at 100 %, 10 min | 56 → 69.4 °C (still rising) | same | none |
| cooldown, 8 min | back to 57 °C | | |

Trip points: 70 °C (power_allocator starts limiting), 85 °C (control target), 115 °C (critical shutdown). Firefox frame rate at the end of 30 min (40–42 fps) was close to the start (43 fps). Real use (short screen-on periods, mostly idle) runs far below this. The board is safe at the new clocks.

## 3. Wake: touch and presence

**Before (full sleep):** touch → backlight **3.37–3.53 s** (5 runs). Breakdown:
- touch daemon (v1): ~0.35 s from the injected tap to Android's "Waking up". This includes ~0.15 s of injection overhead (11 `sendevent` calls).
- Android: ~0.07 s ("Unblocked screen on after ~65 ms").
- **SurfaceFlinger `setPowerMode(ON)`: ~2.9–3.1 s**, spent in the ODM kernel's LT9211 bridge init: fixed ~0.3 s delays, then polling "pcr unstable" every 200 ms until the MIPI clock locks. This is kernel code; it is the same on every Android version.

**Fix (installed): doze keeps the display powered, and only the backlight goes off.**
- `doze_enabled=1`, `doze_always_on=1`. HWC 1.4 has no doze mode, so the panel and bridge simply stay ON while Android is "Dozing".
- Android's lowest doze brightness is backlight 1, which is faintly visible. Infinity-X's `custom_doze_brightness`/`doze_brightness` can't go lower. So `gpu_tune.sh` detects Dozing and asks init to write backlight 0. On wake, Android writes the normal level.

| Wake path | Before | After |
|---|---|---|
| Touch → backlight | 3.37–3.53 s | **0.44–0.50 s** (incl. ~0.15 s injection) |
| Presence app → backlight | ~3 s | **~0.1 s** |

- **tw_daemon v2** (sysfs screen state, `cmd input`, wakes only on a new touch) replaced upstream's v1 and saves ~90 ms per touch.
- **Cost of doze:** SurfaceFlinger + HWC keep composing the invisible AOD frame (~4 % of one core). The panel electronics, LT9211 and VOP stay powered. Idle temperature as a power proxy: see section 6. A wall-plug meter would give the real number.
- **Side issue fixed:** `screen_brightness_mode` had been switched back to automatic (probably by the Mentra launcher). With the fake light sensor that means backlight 1 (almost black) and also broke the first doze test. `mirror_setup.sh` now forces manual brightness at every boot.

## 4. Presence detector

The app analyses up to `fps` frames per second and asks the camera for the smallest AE fps range that reaches that rate. The webcam offers [1,3], [2,5], [5,10], [7,15], [10,20], [12,25], [15,30].

| fps setting | Camera range | Achieved | CPU (app + camera HAL + cameraserver + SF), 60 s | Detection (2 hits) |
|---|---|---|---|---|
| 3 (old default) | [1,3] | 1.8 fps | ~550 ticks = 9 % of one core | ~1.4 s |
| **5 (new)** | [2,5] | 3.3 fps | ~570 ticks = 9.5 % | **~0.9 s** |
| 10 | [5,10] | 10 fps | ~1180 ticks = 20 % | ~0.3 s, darker image (luma 70 → 53) |

- Set live on the mirror (`SET fps 5`, stored in the app's preferences); the source default is now 5 (`Prefs.java`, README). The APK has not been rebuilt.
- With the GPU stream (`stream=2`) the camera HAL memory leak is gone: the HAL held 3 MB after 9 h.
- **Not done (needs a person in front of the mirror):** false-wake rate and real detection distance at fps 5. In a dark room the camera stretches exposure within its range, so the achieved fps drops toward the range minimum (2 fps).

## 5. Boot

Reboot → `boot_completed`, 3 runs each:

| Image | Reboot → adb | Reboot → boot_completed | Boot animation ends (uptime) |
|---|---|---|---|
| r3 | 32.0–33.5 s | 57.7–60.4 s | 45.4–47.5 s |
| **r6** | 29.7–33.6 s | **50.2–54.2 s** | **40.3–41.1 s** |

Timeline (uptime, r3):

| Phase | Time |
|---|---|
| Kernel + first-stage init (DSU mapping) | 0–5 s |
| phh `rw-system.sh` | 3.3 s |
| `vdc cryptfs enablefilecrypto` (FBE key setup, vold ↔ keymaster) | 4.9 s |
| apexd + odsign/odrefresh | ~2.3 s |
| zygote preload (64-bit, then 32-bit) | 4 s + 2 s |
| system_server phases 100 → 600 | ~9 s |
| SystemUI, launcher, wallpaper | ~6 s |
| **Boot animation exit part** (fixed) | **~5 s** |

- **Fixed:** the Infinity-X boot animation looped its middle part with `c` (always play to the end) and then played a 211-frame exit animation *after* boot had completed. It takes ~5 s at 1080x1080 on the Mali. The image now loops with `p` (interruptible) and has no exit part.
- **Tried and reverted: 64-bit-only zygote** (would save ~80 MB RAM and ~2 s). Android 17 did not boot. The system WebView is registered with a 32-bit primary ABI, so the WebView zygote needs the 32-bit zygote, and system_server crashes in a loop. `gsi-update.sh` detected it and fell back to Android 10 after its 240 s watchdog; r6 went back on without data loss. Kept as an opt-in switch (`MIRROR_ZYGOTE64=1`) with this warning.
- **Remaining ideas, not done:**
  - Trace `rw-system.sh` (phh's generic script; it logs with `sh -x` if `/cache/phh-log` exists, which needs root once). Possible saving: 1–2 s.
  - Trim unused VNDK apexes (v28, v30–v34) to speed up apexd activation and save space (probably < 1 s).
  - FBE key setup and zygote preload are inherent.
- Boot happens only after power loss or updates, so the remaining ~50 s matter little.

## 6. Idle power (temperature proxy)

No power meter on the mirror, so this compares the **SoC temperature** after 15 min in each state (average of the last 10 min, run back to back on 2026-11-24, room temperature unchanged). It shows relative cost only; a wall-plug meter is needed for watts.

| Phase (15 min each, nothing touched) | SoC °C | GPU °C | GPU clock | Memory (DMC) clock | Backlight |
|---|---|---|---|---|---|
| A. Screen on, floors on (current default) | **41.2** | 40.1 | 800 MHz (pinned) | 856 MHz | dimmed (14) |
| B. Screen on, floors off (`debug.mirror.gpu.tune 0`, `cpu.boost 0`) | 38.0 | 36.7 | 200 MHz | 856 MHz | dimmed (14) |
| C. Asleep, doze with backlight blanked (current default) | 38.2 | 36.9 | 200 MHz | 856 MHz | 0 |
| D. Asleep, full sleep (doze off) | **35.5** | 33.7 | 200 MHz | 328 MHz | 0 |

- **Floors cost ~3 °C while the screen is on and idle**, almost all from the GPU (800 MHz + `always_on` keeps the Mali powered). The memory floor costs nothing extra: `dmc_ondemand` already sits at 856 MHz whenever the display pipeline is running. Still well below any trip point (70 °C).
- **Doze costs the same as an idle lit screen without floors** (C ≈ B): the display controller and LT9211 bridge stay powered, so DMC stays at 856 MHz. gpu_tune correctly drops the GPU to 200 MHz in doze (backlight ≤ 1 counts as off).
- **Doze vs full sleep: ~2.7 °C**, the price of the 0.5 s wake instead of 3.4 s. On an RK3399 board this is roughly 0.3–0.5 W (estimate, not measured).
- Possible refinements if power matters: lower the screen-on GPU floor to 400–600 MHz with `coarse_demand` (most of the Settings gain came from DMC + GPU ≥ 400 MHz, see section 1), or let presence/touch wake from full sleep at night (a schedule that turns `doze_always_on` off) and keep doze only in opening hours.

## 7. Services, RAM and idle CPU

- **Stripped from the image** (persistent, started at every boot, useless here): `QcRilAm` (Qualcomm RIL helper), `MtkInCallService` (MediaTek), `SecureElement` (no NFC/SE). `com.android.phone` stays (core telephony framework).
- **RAM:** MemAvailable ~2.4 GB after boot, swap unused. The largest movable items are cached processes Android kills on demand (Settings, F-Droid, Aurora). The only big fixed item left is the 32-bit zygote (82 MB, see section 5). RAM is not a bottleneck.
- **CPU while asleep (60 s, ticks; 100 = one core-second):** cameraserver 170, camera HAL 138, SurfaceFlinger 135, presence app 131, HWC 117, `gpu_tune` loop 36, uvcvideo 36. Together ~15 % of one core.
- **Firefox:** a news page left open (bt.no) keeps its tab process at ~11 % CPU in the background, even with the screen asleep. Close the tab or force-stop Firefox when it isn't in use. The same applies to any heavy page in a WebView/kiosk app that stays loaded.

## 8. What is installed now (r6) and how to change it

| Item | Where | Live override / undo |
|---|---|---|
| Boosted colours (GPU composition, no flicker) | first-boot block v5 | `settings put system display_color_mode 0` = Natural (overlays, flicker) |
| Screen-on clock floors | `gpu_tune.sh` | `setprop debug.mirror.gpu.on_min_freq 400000000`, `debug.mirror.dmc.on_min_freq 666000000`, `debug.mirror.cpu.boost 0`, `debug.mirror.gpu.tune 0` (all off) |
| Native 1080p | first-boot block v6 | `wm size 720x1280; wm density 213` |
| Doze + backlight 0 (fast wake) | block v7 + `gpu_tune.sh` + init trigger | `settings put secure doze_always_on 0` (back to 3.4 s wake); `setprop debug.mirror.doze_blank 0` (dim doze backlight) |
| tw_daemon v2 | `tools/linux/mirror/tw_daemon.sh` | — |
| Manual brightness every boot | `mirror_setup.sh` | — |
| Short boot animation, 3 apps stripped | step 13, `gsi-strip-extras.sh` | rebuild without |
| Presence fps 5 | app preference | `am broadcast -p org.sats.mirror.presence -a org.sats.mirror.presence.SET --es key fps --ei value 3` |
| Mentra launcher disabled (no autostart) | user setting | `pm enable com.mentra.launcher` |

Images: r3 (floors, Boosted), r4 (+ doze, tw_daemon v2, brightness), r5 (zygote64, **does not boot**), r6, **r7** (+ doze timeout, Firefox fix). All are in `sats-mirror-work/a17/` with `.sha256`/`.info`.

## 9. Method notes
- Scroll jank: `dumpsys gfxinfo` over 12 Settings swipes (`scroll.sh`). Firefox: `dumpsys SurfaceFlinger --latency` on the Gecko SurfaceView, sampled every second during 16 flings and merged.
- Touch: taps written straight into `/dev/input/event6` (0666) with `sendevent`; times from `/proc/uptime`, `logcat -v monotonic` and polling the backlight sysfs.
- All live tuning is done with `debug.*` properties. adb can set those without root, and init triggers in `zz_mirror.rc` do the root-only sysfs writes.
- Scripts (now in the repo, `tools/linux/bench/`): `settings-scroll.sh`, `ffscroll.sh`, `boot.sh` (host side); `wake.sh`, `pres.sh`, `soaklog.sh` (device side, push to `/data/local/tmp`).

## Later the same day (image r7)

- **Doze timeout:** the always-on display now powers off fully after `persist.debug.mirror.doze_timeout` seconds asleep (default 1800). Fast 0.5 s wakes while the mirror is in use, the old 3.4 s wake after 30 min alone, lower power at night. How-to and on/off commands: [display.md](display.md#fast-touch-to-wake-05-s-instead-of-34-s-how-to).
- **Firefox flicker with video/GIFs fixed:** the cause was WebRender partial present on the Mali, not the display path. The image turns it off at every boot through GeckoView's debug config. A minor square-patch glitch on playing videos remains (open); see linux-notes.md.
- **Power in watts:** still to be measured with a Fibaro wall plug (the temperature numbers in section 6 are only a proxy).

