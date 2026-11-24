# Wall panel: Wi-Fi with the screen off, wake/sleep from Home Assistant, night power, touch-to-wake v2

Design notes from 2026-11-21 for the SATS Mentra Rflex as a Home Assistant (HA) wall panel on LineageOS 23.2 (Android 16) or the Android 17 Treble GSI, over the stock Android 10 vendor and kernel 4.19.111. **Written offline.** Status 2026-11-22: the Wi-Fi part (section 1) is now built into the image by `gsi-mirror-extras.sh` (fabricated overlays + `wifi_keepawake.sh`); sections 2–4 (HA wake/sleep, night schedule, tw_daemon v2) are not integrated and not tested on the device (HA wake postponed). It builds on [optimization-ideas.md](optimization-ideas.md) (B2 Wi-Fi, B4 night schedule, B7 cheaper touch check, B12 adb) and on the Android 13 measurements in [home-assistant-wall-panel.md](home-assistant-wall-panel.md) section 1 and `device/data-local/net_watchdog.sh`.

Tags, as in optimization-ideas.md:

- **[F]** fact: measured on this mirror (doc cited), read in this device's images/logs, or read in source or official docs (link given).
- **[I]** inference: reasoning or an estimate, not measured here.
- **[T]** to test on the device before relying on it.

Files:

| File | What | In the image? |
|---|---|---|
| `tools/linux/mirror/wifi_keepawake.sh` | Wi-Fi keep-awake + rejoin watchdog, port of `net_watchdog.sh` (section 1) | **Yes**: `gsi-mirror-extras.sh` step 8 installs it as the `wifi_keepawake` service |
| `tools/linux/mirror/build-wifi-rro.sh` | Builds a static RRO for the Wi-Fi module in podman (section 1) | No: alternative to the fabricated overlays the image uses; not needed by default |
| `tools/linux/mirror/tw_daemon.sh` | Touch-to-wake v2 (section 4) | **Yes** since 2026-11-24 (A17 image r4+), tested on the device; with doze it gives 0.5 s touch → light, see [display.md](display.md#fast-touch-to-wake-05-s-instead-of-34-s-how-to) |
| `tools/linux/mirror/mirror_ctl.sh` | HTTP control endpoint on toybox `nc -L` with a token (section 2). Handler tested offline | No: manual install |
| `tools/linux/mirror/zz_mirror_power.rc` | Init service blocks for tw_daemon v2, wifi_keepawake and mirror_ctl, to merge into `zz_mirror.rc` | No (the image's `zz_mirror.rc` has its own `wifi_keepawake` block) |
| `tools/linux/mirror/ha-mirror-power.yaml` | HA package: rest_commands, state sensor, presence/night/doorbell automations | HA side, not deployed |

## Summary: what to do

| # | Topic | Recommendation |
|---|---|---|
| 1 | Wi-Fi awake with screen off | **In the image now:** fabricated overlays (`config_wifiSuspendOptimizationsEnabled=false`, `config_wifiSwPnoEnabled=true`, created by the first-boot "v3" block as root) + `wifi_keepawake.sh` (`cmd wifi force-hi-perf-mode enabled` at boot, driver power save off, rejoin). A static RRO is the alternative to the overlays. Verify with `ping -i 0.3` from the HA host with the screen off (target < 30 ms, was 116–299 ms) |
| 2 | Wake/sleep from HA | **Primary: `mirror_ctl` HTTP endpoint** (token + iptables limited to the HA host). **Fallback: Companion `command_screen_on`** (wake only; measured ~2 s). Network adb only for maintenance, with keys and the same firewall, or off |
| 3 | Night | "Off" = Android asleep + backlight 0 (KEYCODE_SLEEP), scheduled from HA, brightness pre-set to 30 so a doorbell wake at night is dim. Do not use suspend-to-RAM or a smart plug: about 1–3 W saved [I] for real risk to the wake path |
| 4 | tw_daemon | Replace with v2: sysfs screen state, listens only while dark, wakes only on a new contact after a 2 s grace, re-resolves the eGalax node, `cmd input` directly, logs to logcat sparingly |

---

## 1. Keep Wi-Fi fully active with the screen off

This is the canonical Wi-Fi section for the GSIs. **What the image does (`gsi-mirror-extras.sh` step 8):** the first-boot "v3" block in `mirror_setup.sh` (runs as root) creates and enables the two fabricated overlays from 1.3, which the Wi-Fi service reads from the second boot on, and the `wifi_keepawake` init service (1.4) covers the first boot and every later lapse. The static RRO (`build-wifi-rro.sh`) is an alternative to the fabricated overlays. Measured effect on the GSIs is still [T] (1.5).

### 1.1 The chip and driver (facts from this unit)

| | | Source |
|---|---|---|
| Module | **AMPAK AP6398S**: Broadcom **BCM4359 rev 9 (C0)**, SDIO 3.0 SDR104. The device tree's `wifi_chip_type = ap6354` is stale; the driver picks the files by chip id | stock dmesg (`chip=0x4359, chiprev=9`, `nvram_ap6398s.txt`, `NVRAM version: AP6398S_NVRAM_V2.0_20191009A`), SDIO listing from the device (`SDIO_ID=02D0:4359`) [F] |
| Driver | Rockchip/AMPAK **bcmdhd 1.579.77.41.22** (`drivers/net/wireless/rockchip_wlan/rkwifi/bcmdhd`), loadable module `/vendor/lib/modules/bcmdhd.ko`, interface `wlan0` | dmesg, `lsmod` from the device, strings of the .ko [F] |
| Firmware | `fw_bcm4359c0_ag.bin` 9.87.51.11.45, CLM 9.7.5 | dmesg [F] |
| dhd config file | `/vendor/etc/firmware/config.txt` **does not exist** ("Ignore config file"), so all dhd_config defaults apply | dmesg [F] |
| Tools present | `/vendor/bin/wpa_cli`, `/vendor/bin/iwconfig`, `/vendor/bin/iwlist` (vendor). **No `iw`, `wl` or `dhd`/`dhd_priv` in the LOS 23.2 or A17 GSI**; stock A10 system has `iw` | `debugfs ls` on the vendor image and the prepared LOS 23.2 / A17 images [F] |
| Kernel | `CONFIG_CFG80211_DEFAULT_PS=y` (cfg80211 starts every station with power save on), `CONFIG_CFG80211_WEXT` off (iwconfig goes through bcmdhd's own wl_iw) | stock `/proc/config.gz` [F] |

Writable module parameters (permissions parsed from the `.ko`'s `__param` section) [F]: `firmware_path`, `nvram_path`, `clm_path` (0660), `op_mode`, `disable_proptx`, `dhd_console_ms`, `dhd_dpcpoll`, `dhd_doflow`, `clockoverride`, `instance_base`, `dhd_oob_gpio_num` (0644). **Not** exposed (perm 0): `config_path`, `dhd_pkt_filter_enable`, `dhd_arp_enable`, `dhd_slpauto`, `dhd_watchdog_ms`, `dhd_poll`. So there is no `/sys/module/bcmdhd/parameters` switch for power save.

Driver private commands present in the `.ko` (reachable as `wpa_cli ... driver <CMD>`) [F strings]: `SETSUSPENDMODE`, `SETSUSPENDOPT`, `MAX_DTIM_IN_SUSPEND`, `SET_SUSPEND_BCN_LI_DTIM`, and the Rockchip `wl_android_ext` set (`PM`, `CHANNEL`, `ROAM_TRIGGER`, `MONITOR`, `ISAM_INIT`, …). dhd_config keys present [F strings]: `PM=`, `pm_in_suspend=`, `suspend_mode=`, `suspend_bcn_li_dtim=`, `insuspend=`, `xmit_in_suspend=`, `deepsleep=`, `roam_off_suspend=`, `keep_alive_period=`, `pkt_filter_add=` and more.

### 1.2 What turns power save on, and what turns each one off

Two separate things happened at screen-off on Android 13, both measured: dhd's "extra suspend" settings (packet filter, DTIM skipping, `PM_MAX`) and 802.11 power save. With both off the latency with the screen off went from 116–299 ms to 7–21 ms [F, home-assistant-wall-panel.md section 1].

| Source | Mechanism | Off switch | Status |
|---|---|---|---|
| Android `ClientModeImpl` at screen-off | `setSuspendOptimizationsNative(SUSPEND_DUE_TO_SCREEN, true)` → supplicant `setSuspendModeEnabled` → driver cmd `SETSUSPENDMODE 1` → `dhd_set_suspend` ("force extra suspend") | Resource `config_wifiSuspendOptimizationsEnabled` = false. Default true, overlayable in `WifiCustomization`, policy `odm\|product\|system\|vendor` ([config.xml](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/ServiceWifiResources/res/values/config.xml), [overlayable.xml](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/ServiceWifiResources/res/values/overlayable.xml)) [F]. The old `Settings.Global.wifi_suspend_optimizations_enabled` is not read by the Wi-Fi module any more [I] | [T] |
| Android power save on connect | `ClientModeImpl` asks for chip power save; supplicant → nl80211 → `wl_cfg80211_set_power_mgmt` → `WLC_SET_PM 2` (PM_FAST) | `cmd wifi force-hi-perf-mode enabled`: `WifiLockManager.getStrongestLockMode()` returns HIGH_PERF whenever Wi-Fi is connected, **independent of screen and foreground**, and HIGH_PERF calls `setPowerSave(false)`, provided `config_wifiLowLatencyLockDisableChipPowerSave` is true (default true) ([WifiLockManager.java](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/java/com/android/server/wifi/WifiLockManager.java), [WifiShellCommand.java](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/java/com/android/server/wifi/WifiShellCommand.java)) [F source]. Kept in system_server memory, lost at reboot [I] | [T] on this vendor HAL |
| `force-low-latency-mode` | Same power-save path plus the vendor HAL's `setLatencyMode`; the Android 10 Broadcom legacy HAL may not support the latter [I]. Hi-perf and low-latency cancel each other; hi-perf is the one to use | — | [I] |
| dhd defaults | `CONFIG_CFG80211_DEFAULT_PS=y`; `dhd_set_suspend(0)` restores **PM_FAST (2)**, not PM_OFF [I, dhd source pattern] | `iwconfig wlan0 power off` (WLC_SET_PM 0) **after** any `SETSUSPENDMODE 0` | [F] worked on A13 |

Android also stops rejoining while the screen is off: 35 minutes offline after an AP drop, and 15 minutes in a test [F, net_watchdog.sh header]. That suggests the hardware PNO path does not work with this chip/HAL [I]. `config_wifiSwPnoEnabled=true` (overlayable, default false) makes the framework rescan by itself while disconnected with the screen off [F resource exists, I effect]. `wifi_keepawake.sh` asks the supplicant to reconnect as a fallback.

### 1.3 Commands (run as root; screen off when testing)

Check the current state:

```sh
/vendor/bin/iwconfig wlan0 | grep -o 'Power Management:[a-z]*'      # on = PM 1/2, off = PM 0 (CAM)
dmesg | grep dhd_set_suspend | tail -2                               # "force extra suspend" = Android sent SETSUSPENDMODE 1
dumpsys wifi | grep -i -E 'mSuspendOptimizationsEnabled|ForceHiPerf|ForceLowLatency|OpMode'   # names [T]
```

Switch everything off now (runtime, lost at reboot or reconnect):

```sh
WPA="/vendor/bin/wpa_cli -p /data/vendor/wifi/wpa/sockets -i wlan0"
$WPA driver SETSUSPENDMODE 0          # undo dhd extra suspend (restores PM_FAST)
/vendor/bin/iwconfig wlan0 power off  # then PM 0
cmd wifi force-hi-perf-mode enabled   # framework keeps PS off on every (re)connect
$WPA driver PM                        # wl_android_ext: read back PM (0 expected) [T: command present in the .ko, syntax unverified]
```

Make the suspend-mode change permanent without building anything (Android 12+ fabricated overlay, persisted in `/data/resource-cache` [I]):

```sh
cmd overlay fabricate --target com.android.wifi.resources --target-name WifiCustomization --name MirrorWifiSusp \
    com.android.wifi.resources:bool/config_wifiSuspendOptimizationsEnabled 0x12 0x0
cmd overlay fabricate --target com.android.wifi.resources --target-name WifiCustomization --name MirrorWifiPno \
    com.android.wifi.resources:bool/config_wifiSwPnoEnabled 0x12 0xffffffff
cmd overlay enable --user 0 com.android.shell:MirrorWifiSusp
cmd overlay enable --user 0 com.android.shell:MirrorWifiPno
cmd overlay list com.android.wifi.resources      # both [x]; then reboot so the Wi-Fi service reads them
```

Two open questions [T]: (1) whether a fabricated overlay owned by `com.android.shell` meets the overlayable's `system` policy (Shell is a system app, so it should [I]); (2) the resources package name. AOSP/LineageOS builds use `com.android.wifi.resources` (the A17 image ships `com.android.wifi.capex`, LOS `com.android.wifi.apex` [F]); check with `pm list packages | grep wifi.resources`.

**Alternative: a static RRO** (`tools/linux/mirror/build-wifi-rro.sh`; the image uses the fabricated overlays above instead). It builds `MirrorWifiOverlay.apk` with aapt2/apksigner from the SDK command-line tools inside an `eclipse-temurin:17-jdk` podman container. The overlay sets the three booleans, with `targetName="WifiCustomization"`, `isStatic="true"`. Put it in `/system/product/overlay/` with `gsi-mirror-extras.sh`'s `put` (label `system_file`). A static overlay in the product partition is enabled by itself and fulfils the `product` policy [I, standard RRO rules]. Settings needs no APK install and the vendor stays untouched. Not needed by default; the script downloads ~300 MB of SDK.

**Optional, driver-level (only if the layers above are not enough)** [I, T]: dhd derives `conf_path` from the NVRAM directory ("Final conf_path=/vendor/etc/firmware/config.txt"), and `nvram_path` is writable (0660). Copying `nvram_ap6398s.txt` to `/system/etc/mirror/wifi/` next to a `config.txt` with `PM=0` and `pm_in_suspend=0`, then writing that path into `/sys/module/bcmdhd/parameters/nvram_path` and toggling Wi-Fi once, should make dhd itself refuse power save. This depends on two unverified details of the RK dhd_config code (that the conf path follows `nvram_path`, and that `PM=` overrides cfg80211's `set_power_mgmt`). It also needs a Wi-Fi restart at every boot. Not recommended unless the RRO + watchdog fail.

### 1.4 Watchdog fallback: `wifi_keepawake.sh`

A port of `net_watchdog.sh` without its adb parts. It reacts within about 5 s of a screen-off (backlight sysfs) and checks every 20 s. If `iwconfig` reports power save on, it runs `SETSUSPENDMODE 0` and then `power off`. That order matters (see 1.2). It no longer greps the whole kernel log every 20 s. It re-asserts `force-hi-perf-mode` every ~10 min. When the gateway misses 3 pings it runs `svc wifi enable` and `wpa_cli reconnect` if the supplicant is idle (at most 3 repairs per 30 min). It never disconnects a working link and never wakes the screen. Log: `/data/local/wifi_keepawake.log`. If the RRO works, the log should stay quiet after boot. Each logged fix shows that some layer above did not hold.

### 1.5 How to verify (from the HA host, screen off for at least 1 minute)

```sh
M=<mirror-ip>                                  # placeholder: the mirror's LAN address
ping -c 200 -i 0.3 $M | tail -2              # target: 0 % loss, avg < 30 ms, max < 100 ms (A13 with PS on: 116–299 ms)
sudo ip neigh flush to $M; ping -c 5 $M      # the "cold ARP" case that broke `adb connect` on A13
T=$(cat mirror_ctl.token)                     # end to end, section 2
time curl -s -X POST -H "Authorization: Bearer $T" http://$M:8765/screen/on
```

Repeat after the AP drops the mirror (reboot the AP or switch the SSID off for 2 min with the screen dark). The mirror should be back within about 1–2 minutes without anyone touching it.

---

## 2. Wake and sleep the screen from Home Assistant

### 2.1 The options

| | (a) adb over the network (`androidtv` integration, `input keyevent 224/223`) | (b) Fully Kiosk REST (`/screenOn`, `/screenOff`, `/forceSleep`) | (c) Companion notification commands | (d) On-device HTTP listener (`mirror_ctl.sh`) |
|---|---|---|---|---|
| Works today | Yes; sleep "within a second" [F, wall-panel doc section 4] | Not set up | Wake: yes, ~2 s [F, doorbell doc section 3] | Not deployed; handler tested offline [F] |
| Wake / sleep | Both | Both | **Wake only**: no screen-off command; `command_screen_off_timeout` is the only lever (minimum ~10 s, counts from the last touch) ([docs](https://companion.home-assistant.io/docs/notifications/notification-commands/)) [F] | Both, plus brightness and state |
| Requirements | adbd on TCP 5555 (`persist.adb.tcp.port`), HA keeps an adb-shell session | **Fully PLUS** licence, Remote Admin on, port 2323, password in the query string or (v62+) a Bearer API token ([REST docs](https://www.fully-kiosk.com/docs/en/api/rest)) [F]. Screen-off on Android 9+ normally needs Fully as Device Admin (lockNow) or root [I] | Persistent websocket = `ALWAYS` (doorbell doc) [F]; screen-on needs no device admin according to the docs [F] | Nothing new: toybox `nc` (0.8.12-android, has `-L`) is in both GSIs [F, image check]; init service |
| Latency | < 1 s [F] | ~0.3–1 s [I]; users report `screenOn` sometimes ignored on newer versions ([HA forum](https://community.home-assistant.io/t/anybody-else-noticed-fully-kiosk-rest-commands-less-reliable-on-recent-version/606430)) | ~2 s [F] | ~0.2–0.5 s (TCP + one `sh` fork + `cmd input`) [I] |
| Security | **A shell (not root: `adb root` doesn't work on these `user` builds) for anyone who can reach port 5555** while `ro.adb.secure=0` [F, linux-notes]. With keys: still a shell for whoever holds HA's key | Password/token over plain HTTP unless HTTPS is set up; API has far more power than screen control (load URL, install APK, …) | Goes through HA's own auth | Only 5 fixed actions; token; source-IP firewall. Plain HTTP on the LAN |
| Breaks when | adb session drops, adbd restarts, Wi-Fi power save (A13: `adb connect` timed out with the screen off) | Fully not running / killed; Android 16 background limits irrelevant while it is the foreground HOME app [I] | Companion websocket dropped / app restricted (optimization-ideas B5) | Service not running (init restarts it) |

### 2.2 Recommendation

**Primary: (d) `mirror_ctl`**, because it is the fastest path and has the smallest attack surface. It also lets adb over TCP be switched off or firewalled, which removes the biggest security hole on the panel. **Fallback: (c) Companion `command_screen_on`** for waking (already proven, independent of the mirror's root services), and the existing adb script for sleeping for as long as the `androidtv` integration is kept. (b) is the choice only if you want Fully's other remote-admin features anyway: it costs a licence, and its screen-off goes through Device Admin.

If you keep (a): set `ro.adb.secure=1` in the image and put HA's key in `/data/misc/adb/adb_keys`. HA stores it as `/config/.storage/androidtv_adbkey.pub`, path per the androidtv integration [I]. Also restrict port 5555 to the HA host (`ADB_ALLOW_FROM` in `mirror_ctl.conf` adds an iptables chain). Keep USB adb as the way back in.

### 2.3 `mirror_ctl.sh` (on the device)

- `mirror_ctl.sh serve` is the init service. On first start it creates `/data/local/mirror_ctl.token` (24 random bytes, hex, mode 0600). It installs the firewall rules from `/data/local/mirror_ctl.conf`, then `exec nc -L -p 8765 -W 5 /system/bin/sh mirror_ctl.sh handle`. Toybox `nc -L` forks the handler once per connection with the socket on stdin/stdout [F, toybox help text in the image].
- The handler reads the request line and up to 40 headers. It accepts the token only in `Authorization: Bearer …` or `X-Mirror-Token:`, never in the URL. With a wrong token it waits 2 s, logs to logcat and returns 401. Routes: `GET /state`, `POST /screen/on[?brightness=N]`, `POST /screen/off`, `POST /brightness?value=N`, `POST /camera` (runs `/data/local/camera_open.sh`, replacing the adb camera button). Numbers are validated to 1–255; globbing is off.
- Config (`/data/local/mirror_ctl.conf`, sourced):

  ```sh
  PORT=8765
  ALLOW_FROM="<ha-ip>"              # placeholder: HA host(s); the chain mirror_ctl drops everyone else, IPv6 to the port is dropped
  ADB_ALLOW_FROM="<ha-ip> <pc-ip>"  # optional: same for adb 5555 (HA + your PC)
  ```

  Android's netd owns the `INPUT` chain's own sub-chains. A rule inserted at position 1 after boot should survive, because netd does not flush `INPUT` at runtime [I, T]. Check with `iptables -S INPUT | head`.
- Init: `zz_mirror_power.rc` (`user root`, `seclabel u:r:shell:s0`, as the other mirror services).
- Copy the token to HA's `secrets.yaml` once: `adb shell su -c cat /data/local/mirror_ctl.token`.

An MQTT listener was not chosen: neither GSI has an MQTT client binary [F, image listing]. It would need a static `mosquitto_sub` added to the image for no gain over HTTP on the LAN.

### 2.4 HA side

`tools/linux/mirror/ha-mirror-power.yaml` (package file) contains:

- `rest_command.mirror_screen_on/off`, `mirror_brightness`, a `rest` binary_sensor "Mirror screen" + backlight sensor (30 s poll).
- `script.mirror_wake` (HTTP, falls back to `notify.mobile_app_mirror` `command_screen_on` when the call fails or is not 200) and `script.mirror_sleep` (HTTP, falls back to an existing adb sleep script; `script.speil_skjerm_av` in the file is an example name, replace it with yours).
- Automations: presence sensor `on` → wake (not in night mode); presence `off` for 2 min → sleep; night schedule (section 3); doorbell wake with night brightness.

Core of it (the IP and entity names are examples to replace):

```yaml
rest_command:
  mirror_screen_on:
    url: "http://<mirror-ip>:8765/screen/on{{ '?brightness=' ~ brightness if brightness is defined else '' }}"
    method: post
    headers: { Authorization: !secret mirror_ctl_auth }   # "Bearer <token>"
    timeout: 5
automation:
  - alias: "Mirror: presence wakes the screen"
    trigger: [{ trigger: state, entity_id: binary_sensor.living_room_presence, to: "on" }]
    condition: [{ condition: state, entity_id: input_boolean.mirror_night, state: "off" }]
    action: [{ action: script.mirror_wake }]
```

With an mmWave sensor (LD2410 on ESPHome, optimization-ideas A5), set its own "presence off" delay short and let the HA `for: 2 min` decide sleep. Then a person reading the dashboard while standing still keeps it on, which a camera or PIR cannot do [I].

---

## 3. Powering down at night

### 3.1 What "off" can mean here

| Level | What happens | Wake paths that still work | Estimated wall power [I] |
|---|---|---|---|
| Screen on (brightness 102/255, as measured) | Everything | All | **~9–13 W**: RK3399 board + Wi-Fi + USB (webcam idle, touch) 3–4 W, plus a 21.5" LED backlight at ~40 % PWM duty 5–8 W, plus the LT9211 bridge/panel logic ~1 W. Typical 21.5" monitors take 12–20 W at full brightness |
| **Android asleep, backlight 0** (KEYCODE_SLEEP, `mWakefulness=Asleep`) | Panel and backlight off (lights HAL writes 0 [F, linux-notes "No doze": backlight at 0 while not Awake]); SoC idles | Touch (tw_daemon), HTTP, Companion, adb, doorbell | **~3–4 W** |
| Suspend-to-RAM | ATF/PSCI suspend; see 3.2 | Only enabled wake sources | ~0.8–1.5 W (PMIC + DDR self-refresh + Wi-Fi in PM + PSU no-load loss) |
| Mains off (smart plug) | Nothing | None; full boot (~1 min) | ~0.3 W (plug) |

The difference between "asleep" and suspend is about 2–3 W, or ~8 kWh a year for 8 h/night [I]. Switching off the backlight already saves the large part (~6–9 W, ~20 kWh/year for 8 h/night, more with presence-based sleep during the day) [I]. **Measure with a smart plug before deciding anything** [T]: on, asleep, and asleep for 30 min (to catch autosuspend).

### 3.2 Does this BSP suspend, and what would break?

- Kernel: `CONFIG_SUSPEND=y`, `CONFIG_PM_WAKELOCKS=y`, `CONFIG_PM_AUTOSLEEP` not set (Android's `system_suspend` does opportunistic suspend through `/sys/power/state`), `CONFIG_ROCKCHIP_SUSPEND_MODE=y` [F, config.gz].
- DT `rockchip-suspend`: `sleep-mode-config = 0xde`, `wakeup-config = 0x884` [F, stock DT]. Decoded with `include/dt-bindings/suspend/rockchip-rk3399.h`, that is PERILP power-down, DDR retention, PLL power-down, SCU, CENTER power-down and AP_PWROFF (the deep mode), with **wake from GPIO, USB and PWM only** [I, bit decoding from the RK BSP header]. Wi-Fi host-wake is a GPIO interrupt (`WIFI,host_wake_irq`, oob irq 88 [F dmesg]), so a packet can wake the SoC [I]. A USB touch wakes it only if the eGalax device supports remote wakeup and `power/wakeup` is enabled on it and its hub [T]. `vcc5v0_host` is `regulator-always-on` [F DT].
- **Unknown whether the mirror autosuspends today with the screen off** [T]. HA's open adb session and the Companion websocket kept working with the screen off on A13 [F], which fits either "never suspends" or "suspends and is woken by every packet". Check after 30 min dark:

  ```sh
  cat /d/suspend_stats            # success / fail counts (debugfs on 4.19)
  dumpsys suspend_control_internal | head -40
  cat /sys/power/wake_lock; cat /d/wakeup_sources | sort -k6 -n | tail   # who holds it awake
  ```

- Risks if it does suspend [I]: touch-to-wake depends on USB remote wakeup; the webcam/microphone (Assist) re-enumerates after resume, which has already been seen to break Assist after USB resets (wall-panel doc section 2); dhd's suspend path re-enables `PM_MAX`/filters; and the Rockchip VOP/DSI/LT9211 resume path has never been exercised with this GSI. **Recommendation: prevent suspend**, which removes a whole class of failures for ~2 W: hold a kernel wakelock from an init service, `echo mirror_panel > /sys/power/wake_lock` (`CONFIG_PM_WAKELOCKS=y` [F]). Do it only if the check above shows suspends happening, so the behaviour stays as it was tested on A13 [T].
- **No smart-plug power-off**: no wake path, and f2fs/ext4 on eMMC without a clean shutdown. If the GSI still boots through DSU, check what a cold boot comes back into [T].

### 3.3 Schedule from HA, not on the device

HA knows presence, alarm state and the doorbell. The device would only need a clock. In `ha-mirror-power.yaml`:

- 23:00: `input_boolean.mirror_night` on, brightness 30 (the DT floor, still readable [F, display.md]), sleep.
- 06:30: night off, brightness back to 102. The screen stays dark until presence or a touch.
- Presence wake is suppressed at night; touch still wakes, and so does the doorbell.

**Doorbell at night:** the doorbell automation calls `script.mirror_wake` with `brightness: 30` at night (102 by day), then presses the overlay helper as in doorbell-camera-performance.md section 3. Because the mirror is only asleep (not suspended) and Wi-Fi power save is off (section 1), the HTTP path answers within well under a second [I]; the Companion fallback is ~2 s [F]. The overlay closes after 45 s [F] and the screen times out by itself (60 s, first-boot default [F, gsi-mirror-extras.sh]). If you do not want night wakes, add a `condition: state input_boolean.mirror_night off` to that automation.

---

## 4. tw_daemon v2

`tools/linux/mirror/tw_daemon.sh` is meant to replace `device/etc/tw_daemon.sh`. **Not integrated yet:** the GSI image still installs upstream's v1 as `/system/etc/mirror/tw_daemon.sh`; to try v2, copy it over that path (same service block, see `zz_mirror_power.rc`). Offline test: with mocked sysfs, `/proc/bus/input/devices` (two eGalax nodes, only one with `B: ABS=`) and a fake `getevent`, it picked the ABS node, ignored a release during the grace time and sent exactly one `cmd input keyevent 224` on the next touch-down [F, bash `--posix`]. On-device behaviour is [T].

| v1 problem | v2 change | Why |
|---|---|---|
| `dumpsys power` (binder dump of the whole power service, two forks) after every touch event, up to 1/s **during every drag** [F, script] | Screen state from sysfs with the shell's own `read`: `backlight/brightness == 0`, or `bl_power != 0`, or `card*-DSI-*/dpms != On`. Any one "off" counts | Brightness 0 when not Awake is observed (linux-notes) [F]. `bl_power`=4 is what `backlight_disable()` sets in 4.19's panel path [I]. `dpms` is updated by the atomic helpers on modesets [I]. OR-ing makes a stale indicator harmless: a false "off" only costs a redundant WAKEUP (a no-op), and a false "on" is covered by brightness. `TW_USE_DPMS=0` turns dpms off if it misbehaves |
| Listens to the touchscreen all the time | Listens **only while dark**. While the screen is on, it polls sysfs once a second (one `sleep` fork/s, no other forks) | Dashboard drags and 3D orbiting generate hundreds of events/s; v2 never sees them [I: well under 0.1 % of one core] |
| Wakes on any event, including the **finger lifting** after the "switch mirror off" tap or a finger still on the glass | Wakes only on a **new contact** (`EV_KEY BTN_TOUCH 1` or a new `ABS_MT_TRACKING_ID`), and only after `TW_GRACE` (2 s) from when the screen was seen dark | Release (`BTN_TOUCH 0`, tracking id `ffffffff`) and moves are ignored. A fresh `getevent` never sees events from before it opened the node (evdev per-client buffer) [I] |
| `sleep 1` debounce, no limit | `TW_DEBOUNCE` (2 s) between wakes; after a wake the listener stops and the daemon goes back to polling. If the screen is still dark 2 s later it logs a warning and re-arms | No key spam if Android is slow to wake |
| `/dev/input/eventN` resolved once at start; a USB reset (the Assist heal re-enumerates USB) leaves it reading a dead node or exits silently | Resolves the node by name (`TW_NAME`, default `eGalax`) each time listening starts, preferring the block with `B: ABS=` (the touch interface). When `getevent` exits (device gone) the read sees EOF, waits 2 s and resolves again. `TW_DEV` forces a node | `getevent` exits with "could not get event" when the device disappears [I, AOSP getevent.c] |
| `input keyevent` = `sh` + `cmd` | `cmd input keyevent 224` | `/system/bin/input` is a two-line `sh` wrapper around `cmd input` [F, LOS image] |
| No logging | `log -t tw_daemon` at start, on device changes, per wake (`TW_LOG_WAKES=0` to silence) and on failures, rate-limited (600 s / 60 s) | `logcat -s tw_daemon` |
| — | `tw_daemon.sh probe` prints brightness/bl_power/dpms, the daemon's verdict, `mWakefulness` and the chosen node | **First thing to run on the device**, awake and asleep, to confirm the sysfs indicators |

How the event stream is read: `getevent "$dev"` runs in the background, writing into a FIFO (`/data/local/tmp/tw_daemon.fifo`), and the shell reads it line by line. The reader is a plain `while read` loop (POSIX; no mksh coprocess). If bionic stdio fully buffered `getevent`'s output on a FIFO, wakes would be late or missing. `toolbox` imports `setbuf`, which fits getevent unbuffering stdout [I]. **Test once with `probe` + a real tap** [T]. If it buffers, replace the listener with `getevent -c 1` in a loop (v1 style) and keep the rest.

Tunables go in `/data/local/tw_daemon.conf` (sourced): `TW_NAME`, `TW_DEV`, `TW_GRACE`, `TW_DEBOUNCE`, `TW_POLL`, `TW_USE_DPMS`, `TW_LOG_WAKES`.

---

## Test checklist for the device (in order)

1. `sh /system/etc/mirror/tw_daemon.sh probe`, awake and after `input keyevent 223`. Which indicators flip? [T]
2. Tap the dark screen: one `wake on touch` in `logcat -s tw_daemon`. Press "switch mirror off" on the dashboard and keep the finger down for 1 s: it must stay dark. Unplug/replug the touch USB (or the USB reset from the Assist heal) while dark, then tap: it wakes.
3. Wi-Fi: section 1.3 commands with the screen off, then the ping test in 1.5. The image's fabricated overlays are active from the second boot (`cmd overlay list com.android.wifi.resources`); check that `dmesg | grep dhd_set_suspend` no longer shows "force extra suspend" after a screen-off.
4. `mirror_ctl`: `curl` each route from the HA host. A wrong token gets 401, and another LAN host gets no answer once `ALLOW_FROM` is set. Then switch HA over to `ha-mirror-power.yaml`.
5. Smart plug: watts on / asleep / asleep 30 min; then `cat /d/suspend_stats` (section 3.2).

## Sources

- This unit (from the device and the eMMC backup, not published): stock dmesg, SDIO/USB listings, `/proc/config.gz`; `vendor.img` (`/lib/modules/bcmdhd.ko` parameters and strings, `/etc/init/hw/init.connectivity.rc`, `/bin`), the prepared LOS 23.2 and A17 images (`/system/bin` contents, toybox 0.8.12-android `netcat` help, `/system/bin/input`), stock DT (`rockchip-suspend`, regulators).
- Repo: `device/etc/tw_daemon.sh`, `device/data-local/net_watchdog.sh`, `device/ha/screen-scripts.yaml`, `tools/linux/gsi-mirror-extras.sh`, docs `home-assistant-wall-panel.md` (sections 1, 4), `doorbell-camera-performance.md` (section 3), `optimization-ideas.md` (A5, B2, B4, B7, B12), `linux-notes.md` (mirror-specific tuning), `display.md`.
- AOSP android16-release, packages/modules/Wifi: [config.xml](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/ServiceWifiResources/res/values/config.xml), [overlayable.xml](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/ServiceWifiResources/res/values/overlayable.xml), [WifiLockManager.java](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/java/com/android/server/wifi/WifiLockManager.java), [WifiShellCommand.java](https://android.googlesource.com/platform/packages/modules/Wifi/+/refs/heads/android16-release/service/java/com/android/server/wifi/WifiShellCommand.java).
- [HA Companion notification commands](https://companion.home-assistant.io/docs/notifications/notification-commands/); [Fully Kiosk REST API](https://www.fully-kiosk.com/docs/en/api/rest); [HA forum: Fully REST reliability](https://community.home-assistant.io/t/anybody-else-noticed-fully-kiosk-rest-commands-less-reliable-on-recent-version/606430).
