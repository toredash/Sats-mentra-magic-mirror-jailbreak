# Mirror Presence (webcam motion wake)

Small Android app (`org.sats.mirror.presence`, plain Java, no AndroidX, minSdk 29, targetSdk 35) for the
SATS Mentra Rflex mirror running Android 16 (LineageOS 23.2 GSI). While the screen is off it watches the USB
webcam; when somebody moves in front of the mirror it turns the screen on. If the room is dark it does
nothing (dark = owner asleep).

## Build

Needs only podman on the host:

    tools/presence/build.sh            # -> tools/presence/out/MirrorPresence.apk (~25 KB)

The script runs `javac --release 11` against `android.jar`, `d8`, `aapt2 link`, `zipalign` and `apksigner` in a
throwaway `eclipse-temurin:17-jdk` container. The SDK (build-tools 35.0.0, platform android-35) is
downloaded once and cached in `~/.cache/mirror-android-sdk`. The debug signing key is created on first build
in `~/.android/mirror-presence-debug.jks` (outside git). Keep it, or `adb install -r` of a rebuild fails
with a signature mismatch and you have to uninstall first, which also loses the settings.

## Install (no root needed)

    P=org.sats.mirror.presence
    adb install -r tools/presence/out/MirrorPresence.apk
    adb shell pm grant $P android.permission.CAMERA
    adb shell pm grant $P android.permission.POST_NOTIFICATIONS
    adb shell appops set $P TURN_SCREEN_ON allow        # lets the wakelock turn the screen on (targetSdk >= 34)
    adb shell appops set $P SYSTEM_ALERT_WINDOW allow   # lets the boot receiver bring up the activity
    adb shell am start -n $P/.MainActivity              # starts the foreground service

Without the appops you can grant the same things on the device: Settings > Apps > Mirror Presence >
"Display over other apps", and the camera/notification prompts when the app opens.

## How it works

* `PresenceService` is a foreground service of type `camera`. It opens the camera only while the screen is
  off (or while the app's own screen is open, "monitor" mode) and closes it when the screen turns on, so other
  camera apps work normally. It holds a partial wakelock only while the camera is open.
* Camera2, smallest output size (320x240 on this webcam) and the lowest AE target fps range that covers the
  configured rate (`[1,3]`). The external camera HAL cannot go below 5 fps at 320x240 ("cannot reach fps 3!
  Will do 5"), so the webcam delivers 5 fps and we analyse ~2 of them per second.
* **Stream format: GPU (PRIVATE), not JPEG or YUV.** The camera renders into a `SurfaceTexture` (the same gralloc path a
  camera preview uses) and `GlLuma` reduces each frame on the GPU (GLES2, 4x4 bilinear taps per block) to the 32x24 grid
  of block-mean luma, read back with `glReadPixels` (3 KB per frame). Reason: the vendor external camera HAL
  (`android.hardware.camera.provider@2.4-external-service`) **leaks ~2.8 KB of native heap per JPEG it encodes**, i.e.
  ~5.5 KB per JPEG (BLOB) frame (main picture + thumbnail), for the life of the HAL process. It is the AOSP Android 10
  `encodeJpegYU12()`, which never calls `jpeg_destroy_compress()`. Streaming JPEG at 320x240 grew the HAL by ~1 MB/min
  (547 MB after 9 h) and the memory never comes back. A PRIVATE stream is never JPEG-encoded by the HAL: measured flat
  (-40 kB over 300 frames, vs +1.66 MB for JPEG) and half the HAL + cameraserver CPU. Measurements: see "Camera HAL
  leak bench" below. The YUV_420_888 CPU path does not leak either, but on this HAL
  the buffers read back as all zeros (presumably the Rockchip MPP/RGA write is not visible through the gralloc CPU
  mapping), so it is useless here. `stream=1` (JPEG, decoded with `BitmapFactory` at `inSampleSize=2`) is kept as a
  fallback and now asks for no thumbnail (`JPEG_THUMBNAIL_SIZE 0x0`), which halves its leak; `stream=0` is YUV for
  other HALs. GPU and JPEG agree on the mean luma within ~2% (124 vs 121 in the same scene), so `darkLuma` carries over.
* Each frame: the Y plane is reduced to a 32x24 grid of block means (768 blocks).
  * **Darkness gate**: mean luma < `darkLuma` (default 30) -> dark, no hits, never wakes.
  * **Motion**: a block is "changed" when `|block - background * gain| > blockDelta` (default 18), where
    `gain` = frame mean / background mean, so auto-exposure drift does not count. `changed >= minBlocks` (default 10) is a hit; `hits` (default 2) consecutive hits wake.
  * **Lighting change**: if more than `maxPct` % (default 60) of blocks change at once, or the mean brightness moves
    by more than 30 % against the background (lamp on/off, AE re-adjusting), it is
    not motion; the background re-converges fast, and hits are ignored for 3 s after the last such frame (added
    2026-11-23: a shadow over a covered lens made the auto-exposure overshoot to luma 252 and back; the frames
    returning to normal differed from the half-adapted background in large blobs and woke the screen).
  * **Background**: running average, `bgPermille`/1000 per frame (default 0.05, ~7 s at 3 fps); changed blocks
    adapt 4x slower so a person is not absorbed at once.
  * **Ignore window**: no hits for `ignoreSec` (default 15 s; 8 s gave edge wakes 8-10 s after screen-off as the picture kept settling) after screen-off (the screen going dark changes the
    picture) and for 3 s after the camera opens (AE settling). `cooldownSec` (default 10 s) between wakes.
* **Wake**: `PowerManager` wakelock `SCREEN_BRIGHT_WAKE_LOCK | ACQUIRE_CAUSES_WAKEUP | ON_AFTER_RELEASE`,
  held 3 s; the normal screen-off timeout runs from there (PowerManagerService logs "Waking up from Dozing
  ... details=MirrorPresence:wake"). AOSP says `ACQUIRE_CAUSES_WAKEUP` needs the `TURN_SCREEN_ON` appop for
  targetSdk >= 34; on this build it woke the screen with the appop at `default` too, but granting it is
  harmless. If the screen is still off 1.5 s later the
  service falls back to `WakeActivity` (`setTurnScreenOn`/`setShowWhenLocked`).
* **Autostart**: Android 15+ forbids starting a `camera` FGS from `BOOT_COMPLETED`, and a camera FGS only gets
  camera access if it was started while the app was in the foreground ("while-in-use"). So `BootReceiver`
  launches `MainActivity` (allowed from the background because of the `SYSTEM_ALERT_WINDOW` appop), which starts
  the service while on top and moves itself to the back after 3 s. Also `MY_PACKAGE_REPLACED` (after an update); if the
  activity already exists (singleTask) the autostart arrives in `onNewIntent` and it moves to the back the same way.

## Settings

Open the app: live values (state, mean luma, changed blocks, hits, fps, wakes) and a slider per setting. While
the app is open the camera runs with the screen on, so you can stand in front and watch `changed` to tune;
nothing is woken in that mode. Stop also sets `enabled=0` (no autostart) until Start is pressed.

| key | default | meaning |
|---|---|---|
| enabled | 1 | 0 = off, no autostart |
| darkLuma | 30 | mean luma (0-255) below which the room counts as dark |
| blockDelta | 18 | luma difference for a block to count as changed |
| minBlocks | 10 | changed blocks (of 768) for a hit |
| maxPct | 60 | more than this % changed = lighting change, not motion |
| hits | 2 | consecutive hits needed to wake |
| ignoreSec | 15 | ignore after screen-off |
| fps | 5 | analysed frames per second (also selects the camera fps range). 2026-11-24: 3 picked the [1,3] range and gave ~1.8 fps; 5 picks [2,5] and gives ~3.3 fps for the same CPU (~9 % of one core for camera + app); 10 gives 10 fps for ~20 % and a darker image |
| bgPermille | 50 | background adaptation per frame |
| minWidth | 320 | smallest camera width to use |
| stream | 2 | 2 = GPU path (PRIVATE stream, no HAL leak), 1 = JPEG decoded in the app (leaks ~2.8 KB/frame in the HAL), 0 = YUV_420_888 (zeros on this HAL) |
| cooldownSec | 10 | minimum time between wakes |

## Debugging over adb

    adb logcat -s MirrorPresence                      # events, every hit (with a 32x24 change mask), stats every 30 s
    adb shell am broadcast -p org.sats.mirror.presence -a org.sats.mirror.presence.DUMP          # live values to logcat
    adb shell am broadcast -p org.sats.mirror.presence -a org.sats.mirror.presence.TEST_WAKE --ei delay 15
    adb shell am broadcast -p org.sats.mirror.presence -a org.sats.mirror.presence.TEST_BOOT     # run the autostart path
    adb shell am broadcast -p org.sats.mirror.presence -a org.sats.mirror.presence.SET --es key minBlocks --ei value 20

## Camera HAL leak bench

`bench/` is a separate throwaway app (`org.sats.mirror.camtest`, no UI) that opens the camera from a foreground service
in a chosen mode (stream N frames, single captures, open/close only, session only; JPEG/YUV/PRIVATE; any size), and
`bench/run.sh` prints the HAL's `RssAnon+VmSwap` before/after a run (`/proc/<pid>/status` of the HAL is readable as shell).
Build with `bench/build.sh`; see the header of `bench/run.sh` for the setup (`cmd media.camera set-uid-state ... active`
lets the background service use the camera; undo with `reset-uid-state`, and uninstall it afterwards).

Already leaked HAL memory can be returned without root and without a reboot: `adb shell setprop ctl.restart
vendor.camera-provider-2-4-ext` (works because the GSI's shell SELinux domain is permissive; init restarts the HAL in
well under a second and the camera is listed again; do it only while no app uses the camera).

Measured with the bench on 2026-11-23 (fresh HAL, 320x240 unless noted, kB of HAL anon+swap):

| run | HAL growth | per frame |
|---|---|---|
| JPEG stream, 300 frames (x2 runs) | +1700, +1656 | ~5.6 KB |
| JPEG stream, no thumbnail, 300 frames | +836 | 2.8 KB |
| JPEG 640x480, 150 frames / 1280x720, 100 frames | +828 / +688 | 5.5 / 6.9 KB |
| JPEG single captures every 2 s, 30 (no thumbnail: 30) | +188 (+64) | 6.3 (2.1) KB |
| YUV_420_888 stream, 300 frames | +28 | ~0 |
| PRIVATE stream, 300 frames | -40 | 0 |
| 20x open/close, no session / 20x session, no frames | +80 / +36 | (2-4 KB per open) |

## Limits

* The webcam does its own auto-exposure. In a dim room it raises gain, so "dark" is judged on the
  AE-adjusted picture: a room has to be quite dark before mean luma drops under `darkLuma`. Check the luma
  in the app with the lights as they are when you sleep and set `darkLuma` above that.
* The webcam sees the room, not only the area in front of the mirror: a pet, curtains in a draught or a TV in
  view can wake it. Raise `minBlocks`/`hits` if needed. There is no region mask.
* If another app holds the camera while the screen is off, the service gets disconnected and retries
  every 30 s.
* Only one camera (the first id) is used.
