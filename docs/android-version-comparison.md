# Which Android for the mirror? Android 10 vs 13 vs 16 vs 17 (measured 2026-11-22)

Same unit, same day, same tests, all at the native 1080x1920. Android 10 is the stock system (kiosk removed). 13/16/17 run as DSU guests on the stock vendor:
- 13: Google GSI `TQ3A.230805.001.A3` with the upstream `a13-mod` changes.
- 16: LineageOS 23.2 Treble GSI (Doze-off `lineage_treble` build 20260603, security patch 2026-05-01).
- 17: Infinity-X 4.2 Treble GSI.

16 and 17 have all fixes from `gsi-prep.sh`, `gsi-mirror-extras.sh` and (17) `gsi-a17-bpf-fix.sh`, including the hardware H.264 decoder. Each test started more than 11 min after boot, once the boot-time debug logging had stopped. One run per version, so differences of a few percent are noise. The Settings app also looks different on each version.

| | Android 10 (stock) | Android 13 (Google GSI) | Android 16 (LineageOS 23.2) | Android 17 (Infinity-X 4.2) |
|---|---|---|---|---|
| System WebView | 86 (2020) | 109 (Jan 2023) | 148 | 156 |
| Free RAM after boot (MemAvailable of 3.9 GB) | 3.1 GB | 2.9 GB | 2.5 GB | 1.8 GB |
| Settings scroll: janky frames / p90 | **4.9 % / 15 ms** | **2.4 % / 29 ms** | 10.8 % / 36 ms | 16.3 % / 34 ms |
| HA-like dashboard page (48 live cards, spinners, charts) in a WebView browser: fps / frames > 33 ms | 29.4 / 34 % | 45.0 / 7.2 % | 47.9 / 5.2 % | **50.0 / 3.6 %** |
| JavaScript benchmark (sort + JSON + loop, lower is better) | 1222 ms | 529 ms | 557 ms | 530 ms |
| H.264 `<video>` in WebView (8 s, 640x360): frames / dropped | 245 / 46 | 238 / 0 | 242 / 0 | 238 / 0 |
| Security patches | none since 2023 | ended March 2026 | 2026-05-01, GSI no longer rebuilt (see below) | current (Infinity-X 4.2, one maintainer) |
| Google services | none | none | none (VANILLA) | none (VANILLA) |

Tools: `tools/linux/bench/bench.sh` (adb) and `tools/linux/bench/dash.html`, served to the mirror with `adb reverse`. The browser was FOSS Browser (`de.baumann.browser`, a thin WebView wrapper), so every column uses that version's own system WebView. Settings scrolling: 12 swipes, measured with `dumpsys gfxinfo`.

> **Update 2026-11-23 (Android 17 tuned):** most of A17's 1080p jank in this table came from its default "Boosted" colour mode, which forces every layer through the GPU on this display HAL. Natural colours (`display_color_mode 0`) cut it to ~5 %, but the overlay path flickered in Firefox, so the image keeps Boosted (GPU composition) and instead raises the GPU (800 MHz) and memory controller (856 MHz) floors and boosts the CPU while the screen is on: A17 at **native 1080p** scrolls Settings with ~4 % janky frames (p90 16–18 ms), against 16.3 % here. 1080p is the default again. A16 was not re-measured; its colour mode during this test wasn't recorded, so its 1080p number may already have been "Natural". Details: linux-notes.md "Colour mode and GPU tuning".

## What the numbers say
- **Native UI (launcher, Settings):** smoothest on 10 and 13. 16 and 17 draw more (Material 3 Expressive, more layers) and are visibly less smooth at 1080p on the Mali-T860. Rendering at 720p (`wm size 720x1280; wm density 213`) roughly halves the jank on 17 (19.6 % → 8.9 %, see linux-notes).
- **Web dashboards (Home Assistant, Fully, WebView apps):** the WebView version matters more than the Android version. Android 10's WebView 86 is half as fast at JavaScript, runs the dashboard at 29 fps with a third of the frames slow, and drops H.264 frames. 13, 16 and 17 are close to each other, with the newest WebView slightly ahead.
- **RAM:** every version leaves enough for a wall panel. 17 uses about 0.7 GB more than 16.
- **WebView updates:** without the Play Store, a GSI's WebView is only updated when the image is rebuilt. Android 13's WebView 109 is frozen and already old. Home Assistant's frontend targets current browsers, so that will become a problem.

## Recommendation for a home-information wall panel (+ the SATS app)
**Android 16 (LineageOS 23.2 GSI)**, rendered at 720p if the UI feels sluggish:
- Its WebView (148) is recent enough that dashboards run as well as on 17 and much better than on 10. Caveat found after the test: this GSI build is from June 2026 (patch 2026-05-01) and its builder has moved to Android 17, so it is "working", not "maintained".
- It uses less RAM and has less one-maintainer risk than Infinity-X 17.
- Every app this use case needs supports it for years: Home Assistant (Android 7+), Fully (Android 7+), and SATS (`com.healthfitnessnordic.gxbooking`, Android 10+).

Android 17 works just as well for dashboards. Choose it only if newest-possible matters. Android 13 and stock 10 are not recommended: they get no patches and have frozen, old WebViews.

**Not tested yet:** whether the SATS app logs in and works without Google Play Services. Install it with Aurora Store and check this before deciding. If it needs Google Play Services, the options are microG on a GSI with signature spoofing, or a GApps GSI.

## Android 16 alternatives (checked 2026-11-22)
Full report (private): `reports/android16-alternatives.md`.
- Every open-source Android 16 GSI with the TrebleDroid patches stopped in Sept–Oct 2026 (Doze-off WitAqua 3.2, Infinity-X 3.12, AxionOS 2.9, crDroid; TrebleDroid AOSP and ponces are dead). The newest drop-in candidate is **Doze-off WitAqua 3.2 VANILLA** (LineageOS-based, Sept 2026 patch). Not tested.
- Newer Android 16 builds exist only as closed-source re-packs (e.g. a "LineageOS 23.2-microG" GSI on SourceForge). Not recommended for a device on the home LAN.
- Google's Android 16/17 GSIs (no VNDK 29 / SELinux 29.0 mapping, BPF loader needs kernel 5.4), `ro.config.low_ram` (turns off multi-window/PiP, makes lmkd more aggressive; WebView ignores it above 1 GB RAM) and native RK3399 ports (vendor BSPs stop at Android 11–12, GloDroid RK3399 is on Android 13) are no better here.
- microG: the LOS 23.2 image already has TrebleDroid's restricted microG signature-spoofing patch (`isMicrogSigned` in services.jar), so microG GmsCore + Companion could be tried as user apps. Not tested.
- Long term the maintained Treble line is Android 17: Infinity-X 4.2 works here; RestlessOS 17 and a future LineageOS 24 Treble build are candidates.

**Updated advice:** for a wall panel either works. LineageOS 23.2 (A16) uses less RAM; Infinity-X 4.2 (A17) gets security updates. If security patches matter more than ~0.7 GB RAM, choose A17 (rendered at 720p).

**Update 2026-11-23:** the owner chose **Android 17** (Infinity-X 4.2, stripped, sticky DSU). With the colour-mode fix and GPU tuning it runs at native 1080p smoothly, so the 720p advice above no longer applies.

## Lightweight tuning for a wall panel (tested on Android 16, 2026-11-22)
All reversible, over adb, no root:
- **Animations off:** `settings put global {animator_duration_scale,transition_animation_scale,window_animation_scale} 0`.
- **Disable unused bundled apps** for user 0 (`pm disable-user --user 0 <pkg>`, undo with `pm enable`): seedvault + contacts backup, cell broadcast, Etar, Jelly, Recorder, Twelve, Glimpse, Gallery, Calculator, Health Connect, device diagnostics, print spooler + recommendation, live wallpaper picker, AudioFX, the GoogleCamera "fishfood" stub, Contacts, DocumentsUI (file picker; re-enable if an app needs to pick files). MemAvailable went from 2.32 to 2.60 GB right after (partly from `am kill-all`; the lasting gain is roughly the ~130 MB these apps used when running).
- **Native 1080p, Settings scroll, 2 runs:** 8.3 % / 8.9 % janky (p90 31–32 ms). A 720p run was done with the wrong density (160 instead of 213) and while the screen was being touched, so it is not usable; on A17, 720p at density 213 halved jank.
- Not worth it: `ro.config.low_ram` (see above), lowering the cached-process limit (only slows app switching; lmkd already handles 4 GB).
- Bigger wins for a dashboard: a single WebView app (Home Assistant or a kiosk browser) as the home app, a static dark wallpaper, Ethernet instead of Wi-Fi.

## Keeping Android 16 up to date (checked 2026-11-22, full report: `reports/android16-continue.md`, private)
- Gaps of 3–5 months between builds are normal for these builders (Doze-off released `lineage_treble` once per LineageOS point release). But another 23.2 GSI is unlikely: LineageOS 24 (Android 17) came out on 2026-10-11, there will be no 23.3, and Doze-off's Android 16 patch branch and LineageOS 23.2 fork have stopped moving (Oct / July 2026) while their Android 17 patches are active.
- LineageOS 23.2 itself still gets monthly security merges (2026-11-01). Only the Treble GSI packaging has stopped. Our image is at 2026-05.
- **Self-building is possible:** MisterZtr's public `LineageOS_gsi` + `treble_manifest` recipe (TrebleDroid patches, VNDK 29/30, target `lineage_arm64_bvN4-bp4a-userdebug`, ext4). It needs a ~400 GB disk / 64 GB RAM build host: not this laptop (4 cores, 15 GB RAM), so a rented server or crave.io. About 2–4 days to set up, then 4–8 h a month. Plain (non-TrebleDroid) LineageOS GSIs won't boot on our Android 10 vendor.
- **Cheapest win: a newer WebView without a new GSI.** The image lists only `com.android.webview` as provider, with no signature requirement, so replacing `/system/product/app/webview/webview.apk` with LineageOS's current prebuilt (157 as of 2026-11-13) and re-`dd`-ing the image (keeps /data) should work. Not tested. Note: our GSIs report `ro.debuggable=0`, so we can't rely on the debuggable-only provider shortcuts. Mulch WebView is discontinued, and Cromite's WebView needs a config overlay.
- **Plan:** (a) watch for releases weekly, (c) refresh WebView in our image now, (b) self-build monthly only if Android 16 security patches are a must. Otherwise move to a LineageOS 24 (Android 17) Treble GSI when one exists, which has a longer future.

## Why Android 17 uses more RAM, and how to cut it (offline analysis 2026-11-22, full report: `reports/android17-ram.md`, private)
Not yet measured on the device. Expected effects are estimates from comparing the images.
- **Main suspect:** Infinity-X 4.2 starts seven persistent extras that LineageOS 23.2 doesn't, and the low-memory killer never kills them: `com.android.axion.quicklook`, `org.protonaosp.columbus`, `io.chaldeaprjkt.gamespace`, `com.libremobileos.freeform`, `com.libremobileos.sidebar`, `com.android.imsstack`, `com.android.telephony.imsmedia`. Estimated 200–350 MB.
- **Also:** bigger SystemUI (compiled code 58→76 MB) and Launcher3, Android 17's new daemons, more apps cached at boot (e.g. OmniJaws weather). Kernel 4.19 can't proactively compact cached apps into zram or freeze them, and has no userfaultfd for the newer garbage collector.
- **Cuts, biggest first:** disable or strip the seven extras; disable unused apps (50–150 MB); 720p (50–120 MB, smaller buffers and HWUI cache); a kiosk app as HOME with a static wallpaper (40–100 MB).
- **Image level:** rename the extras' `.apk` to `.apk.off` in `gsi-mirror-extras.sh` (snippet in the report); zram lz4 ~2.9 GB (the kernel has lzo/lz4/deflate, no zstd), which helps only under pressure.
- **Not worth it:** heap, zygote and buffer props, and lowering the cached-app limit. `ro.config.low_ram` only as a last A/B test.
- **Target:** with HA, the calendar page and the SATS app open, ≥ 0.8 GB still available, no kills of visible apps in 24 h, zram under half full. A17 at 720p without the persistent extras very likely gets there. Other A17 GSIs (RestlessOS, unofficial LineageOS 24) are untested on kernel 4.19.
- **Test plan (to do when the device is free):** baseline at 720p, then each step, re-measured with `/proc/meminfo` + `dumpsys meminfo`, then 1 h and 24 h with the real workload. Exact commands are in the report.

## Android 17 RAM: measured on the device (2026-11-22 evening)
Infinity-X 4.2 (`infx42_hwavc` image), fresh data, no user apps, setup skipped. Each snapshot is 12 min after boot. "Free RAM" is from `dumpsys meminfo` (counts cached processes as free).

| State | MemAvailable | Free RAM | Used RAM | GraphicBuffer total |
|---|---|---|---|---|
| 720p, baseline | 2.28 GB | 2.27 GB | 1.67 GB | 23 MB |
| 720p, 7 persistent extras `pm disable-user`d | 2.56 GB | 2.29 GB | 1.58 GB | 23 MB |
| 720p, + ~40 unused apps disabled | 2.32 GB | 2.31 GB | 1.64 GB | 23 MB |
| 1080p, same apps disabled | 2.39 GB | 2.27 GB | 1.67 GB | 33 MB |
| 720p, same, second run | 2.58 GB | 2.30 GB | 1.57 GB | 23 MB |
| **720p, extras stripped from the image** (`gsi-strip-extras.sh`) | 2.38 GB | 2.44 GB | 1.52 GB | 23 MB |
| same, second run | 2.62 GB | 2.41 GB | 1.46 GB | 23 MB |

What this shows:
- **MemAvailable swings ±0.15 GB between identical boots** (cached processes come and go), so differences below ~0.2 GB are noise. "Free RAM" is steadier.
- **`pm disable-user` does not stop persistent apps.** All seven Infinity-X extras (quicklook, columbus, gamespace, freeform, sidebar, imsstack, imsmedia) still ran after a reboot. They use **~120 MB PSS** in total (14–23 MB each), less than the 200–350 MB estimated offline. They have to be removed from the image: `tools/linux/gsi-strip-extras.sh` (now also step 10 of `gsi-mirror-extras.sh`).
- **720p saves ~30–100 MB** (graphics buffers 33 → 23 MB, plus smaller HWUI caches). Worth it, but not dramatic.
- **The 1.8 GB in the version table was a first boot after a data wipe** (dex compilation and setup still running). On later boots Android 17 has 2.3–2.6 GB available, about the same as the Android 16 first-boot figure. The table above is the fairer A17 number.
- **Stripping works:** with the 16 extras renamed to `.apk.off` (`infx42_strip.img` = `infx42_hwavc` + `gsi-strip-extras.sh`), none of them runs, there were 0 crashes over two boots, and SystemUI, the launcher and Settings work. The "Persistent" group shrank from ~545 MB to 400–465 MB, and Free RAM rose by ~0.13 GB (2.29 → 2.41–2.44 GB), Used RAM fell to 1.46–1.52 GB.
- **Net result:** Android 17 stripped at 720p has about **2.4 GB free with no user apps**, against the "≥ 0.8 GB free with HA + calendar + SATS open" target (those apps take ~0.6–1.0 GB). It should fit. Next: the real-workload test (HA dashboard, calendar page, SATS app; 1 h and 24 h, watching for kills).
- Already in place (checked 2026-11-23): zram uses **lzo** (the kernel default; `comp_algorithm` shows `[lzo] lz4`, corrected 2026-11-23; switching to lz4 is still an open idea, see reports/android17-ram.md) with swappiness 60; HWUI runs **Skia OpenGL** (`debug.hwui.renderer=skiagl`, not the slower Vulkan path on the Mali-T860). Nothing to gain there.
- Not tried yet: a kiosk app as HOME instead of Launcher3 (~40–100 MB).
- **Biggest RAM consumer after a night: the vendor camera HAL leak** (see linux-notes.md, presence detector): ~0.55 GB after 9 h of webcam streaming, growing ~1.5 GB/day and only freed by a reboot. Any always-on camera use must avoid the HAL or be very sparse.
