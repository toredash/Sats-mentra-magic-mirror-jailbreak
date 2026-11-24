# Hardware of the SATS Mentra Rflex (what we know)

Compiled 2026-11-22 from the device itself: `/sys`, I2C device names, `lsusb`-style USB listing, ALSA cards, and the device tree as seen from stock Android 10 and the Android 16 DSU guest. No teardown has been done. Lines marked **[unverified]** are guesses that need a look inside or at the board.

## Back panel (as seen by the owner)
- 1x **USB-A**
- 1x **USB-C**
- 1x **RJ45** (Ethernet)
- 3x **antenna connectors**
- 1x recessed button = Rockchip **maskrom** (hold while powering on; see the README)
- Power input

## Main components
| Part | What | How it shows up |
|---|---|---|
| SoC | Rockchip **RK3399** (2x Cortex-A72 + 4x Cortex-A53) | `/proc/cpuinfo`; device tree model "Rockchip RK3399 Excavator Board lvds avb (Android)" (a Rockchip reference-board DT) |
| GPU | ARM **Mali-T860 MP4** (Midgard), Rockchip blob `r18p0` | `mali_so` in logcat |
| RAM | 4 GB (3.93 GB visible) | `MemTotal` |
| Storage | 59 GB Samsung **eMMC** (`fe330000.sdhci`) | `rfi`: 120,832,000 sectors |
| PMIC | **RK808** + **SYR827/SYR828** (CPU/GPU buck regulators) | I2C 0-001b, 0-0040, 0-0041 |
| RTC | **HYM8563** | I2C 0-0051 (keeps time while off, if it has a backup cell **[unverified]**) |
| Display | 1080x1920 portrait panel, **MIPI DSI → LVDS** via a **Lontium LT9211** bridge | I2C 4-002d; DRM connector `DSI-1` connected |
| HDMI | An HDMI controller exists in the DT (`HDMI-A-1`, "disconnected") | Probably **not wired to a connector [unverified]**; no HDMI port on the back |
| Touch | **eGalax** USB touch controller (`0eef:c002`, "eGalaxTouch P80H84") | USB, behind a hub |
| Camera | USB UVC webcam "**RGB Camera**" (`0bda:5018`, Realtek-based, USB 2.0), MJPEG; also has a **USB microphone** (ALSA card 1 "USB-Audio - RGB Camera") | `/dev/video*` (the rkisp1 nodes are the SoC's own unused ISP) |
| Flash/LED driver | **SGM3784** (SG Micro flash/torch LED driver, DT compatible misspelt `sgmicro,gsm3784`) | I2C 1-0030. It is **not** a GSM modem. What LED it drives is unknown (maybe a front light) **[unverified]** |
| Audio | **ES8323** codec (ALSA card 0, speakers/line), **RT5651** codec also on I2C (no ALSA card registered) | I2C 1-0010, 1-001a |
| Motion sensor | **InvenSense MPU-6500** accelerometer + gyroscope | I2C 4-0068 (could detect knocks/vibration; unused so far) |
| USB-C | **FUSB302** Type-C/PD controller, RK3399 Type-C PHY + xHCI (USB 3.0 capable) | I2C 4-0022; this is the port used for maskrom/adb **[assumed]** |
| USB hubs | 2x **Terminus FE1.1s** USB 2.0 hubs (`1a40:0101`): one carries the touch controller, the other the camera | The USB-A port is probably on one of them, so it runs at USB 2.0 speed **[unverified]** |
| Ethernet | RK3399 **GMAC** (`rk_gmac-dwmac`) + PHY id `0x001cc915` = **Realtek RTL8211E** (gigabit) | `eth0` |
| Wi-Fi/BT | **Broadcom BCM4359** over SDIO (`02d0:4359`, driver `bcmdhd`): 2x2 802.11ac Wi-Fi + Bluetooth 5 | Usually an Ampak AP6359SA module **[unverified]** |

## The three antennas [unverified]
The BCM4359 is a 2x2 MIMO chip, so two antennas are almost certainly Wi-Fi (chain 0 and 1), with Bluetooth sharing one of them. Nothing found so far explains a third: there is no cellular modem, GPS or NFC in the device tree or USB list. Possibilities: a dedicated Bluetooth antenna, or an unused connector. Check by opening the back and following the cables.

## Practical notes
- Ethernet works (`eth0`, gigabit PHY). For a wall panel it is more reliable than Wi-Fi and makes the Wi-Fi keep-awake tricks unnecessary.
- Free USB-A: a Zigbee/Thread stick, keyboard, or a USB presence sensor would work there. It is likely USB 2.0 behind a hub.
- The webcam's microphone works as a normal USB audio input (wake word, intercom).
- The MPU-6500 and the RTC are present, but nothing in Android uses them on this unit.

How these were read (adb shell, no root needed on most): `ls /sys/bus/i2c/devices/*/name`, `/sys/bus/usb/devices/*/{idVendor,idProduct,product,speed}`, `cat /proc/asound/cards`, `/sys/class/net/eth0/phydev/phy_id`, `/sys/class/drm/*/status`, `cat /proc/device-tree/model`.
