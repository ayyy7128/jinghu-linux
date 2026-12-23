# jinghu-linux

Arch Linux ARM desktop port for **Xiaomi Pad 7 Ultra (`jinghu`, XRING O1)** — maintained by **ayyy**.

Boots mainline-derived **Linux 6.18.21 (`6.18.21-jinghu-linux-ayyy`)** directly from Project Silicium UEFI (`O1LinuxBoot`), with hardware-accelerated **Panthor GPU**, **Niri + DankMaterialShell (DMS)** Wayland desktop, custom **Goodix GT7997F THP multi-touch daemon**, **8-speaker + internal stereo mic audio**, **Wi-Fi 7**, **MT6639 Bluetooth**, **power-key screen toggle / lock**, and **clean instant reboot**.

---

## Hardware Support Status

| Component | Status | Notes |
| --- | --- | --- |
| **UEFI Direct Boot (`O1LinuxBoot`)** | Working | Loads `\LINUX\Image`, `\LINUX\initramfs.img`, `\LINUX\cmdline.txt` from FAT32 ESP while inheriting ABL LiveFDT |
| **Display (`xring-drm`)** | Working | Native 3200×2136 OLED panel, hardware backlight control (`/sys/class/backlight/panel0-backlight`) |
| **GPU (`panthor`)** | Working | Hardware-accelerated Wayland desktop (Niri + DMS), Vulkan/OpenGL via Mesa Panthor |
| **Touchscreen (`jinghu-touchd`)** | Working | 120Hz multi-touch via Goodix GT7997F THP raw capacitance frames -> `/dev/uinput` |
| **Keyboard Cover (`nanosic_driver` / `xiaomi_keyboard_driver`)** | Working | Magnetic Pogo keyboard & touchpad |
| **Wi-Fi 7 (MT6639)** | Working | `wlan_drv_gen4m_eap_6639` + `wmt_nvram_push` + `/dev/wmtWifi` |
| **Bluetooth (MT6639)** | Working | Patched `btmtk_uart_unify.ko` (`pre_cal_mode=2` fix) + `uart_launcher` + `jinghu-bt-bridge` -> BlueZ `hci0` (BLE + BR/EDR + PipeWire A2DP) |
| **Audio (8-Speaker + Internal Mic)** | Working | PipeWire + ALSA UCM/mixer init (`jinghu-audio-init.service`) |
| **Battery / Charging** | Working | Reported via `upower` / `sysfs`; magnetic pen wireless charger reports pen SOC & MAC |
| **Power Key & Lockscreen** | Working | Short press toggles display backlight (`jinghu-pwrkey.service`); S3 sleep targets masked |
| **On-Screen Keyboard** | Working | `squeekboard` integrated with Niri + DMS |
| **USB-C Gadget (NCM) & Host** | Working | `usb0` (`172.16.42.1/24`) bring-up fallback via ConfigFS |
| **Reboot** | Working | Instant clean reboot via `/usr/lib/systemd/system-shutdown/99-jinghu-reboot.shutdown` |
| **Fingerprint (`/dev/xiaomi-fp`)** | Unsupported | Hardware SPI sensor and matcher are locked inside MITEE Secure World TA |
| **Xiaomi Focus Pen (Active Writing)** | Unsupported | Magnetic charging & SOC/MAC telemetry work; active stylus emission requires Xiaomi's proprietary encrypted BLE handshake and closed-source `libthp` stylus decoder |
| **S3 Suspend / Deep Sleep** | Disabled | Masked by default to avoid panel/Wi-Fi resume hangs; use screen blanking via power button |

---

## Repository Structure

```text
jinghu-linux/
├── uefi/
│   ├── O1LinuxBoot/                # Standalone UEFI ARM64 Linux loader (C + ASM + INF)
│   └── esp-template/LINUX/         # Kernel cmdline.txt template for ESP:\LINUX\
├── kernel/
│   ├── configs/                    # Linux 6.18.21 config fragment & full .config
│   ├── early-init/                 # Static C initramfs /init (GPT partition & loopback image boot)
│   └── patches/                    # Out-of-tree driver patches (incl. MT6639 BT pre_cal_mode=2 fix)
├── tools/
│   ├── jinghu-touchd/              # Goodix GT7997F 120Hz THP-to-uinput multi-touch daemon
│   ├── wmt_nvram_push/             # MT6639 Wi-Fi NVRAM uploader
│   └── jinghu_kms_test/            # Early DRM/KMS verification utility
├── rootfs-overlay/
│   ├── etc/                        # systemd units, PipeWire/WirePlumber, BlueZ, udev, modprobe, touchd conf
│   ├── usr/                        # /usr/local/bin helper scripts & shutdown reboot hook
│   └── skel/.config/niri/          # Verified Niri compositor config for DMS + touch/OSK
├── scripts/                        # Kernel, UEFI, initramfs, out-of-tree module build & overlay install scripts
└── prebuilt/                       # (Ignored by git; place Release artifacts here)
```

---

## Quick Start (Arch Linux ARM)

### 1. Prepare ESP Boot Files
Extract `jinghu-linux-6.18.21-ayyy-esp.tar.gz` from [Releases](https://github.com/ayyy7128/jinghu-linux/releases) into the FAT32 ESP partition so it contains:

```text
ESP:\LINUX\Image
ESP:\LINUX\initramfs.img
ESP:\LINUX\cmdline.txt
```

Boot using the Project Silicium multiboot UEFI image from [ayyy7128/Mu-XringO1](https://github.com/ayyy7128/Mu-XringO1) (UEFI images are distributed separately there, not in this repo's Releases) and choose **Linux** in the boot menu.

### 2. Prepare Rootfs
- **Option A (Dedicated partition)**: Create an `ext4` partition labeled `LINUX` (or GPT `PARTNAME=linux`) and extract `ArchLinuxARM-aarch64-latest.tar.gz`.
- **Option B (Loopback image on NTFS/Windows partition)**: Place an `ext4` disk image at `\Linux\linux.img` on the Windows NTFS partition — `early_init` mounts it automatically.

### 3. Install Kernel Modules, Firmware & Overlay
1. Extract `jinghu-linux-6.18.21-ayyy-modules.tar.gz` into `/` (includes the complete `6.18.21-jinghu-linux-ayyy` module tree plus signed out-of-tree `btmtk_uart_unify.ko`, `goodix_core.ko`, `xiaomi_touch_jinghu.ko`, `panthor.ko`, `xring-drm.ko`, `nanosic_driver.ko`, and `xiaomi_keyboard_driver.ko`), then run `depmod -a 6.18.21-jinghu-linux-ayyy`.
2. Extract required vendor/odm firmware blobs from your own device's Android `/vendor/firmware` and `/odm/firmware` into `/lib/firmware` (proprietary firmware blobs are **not** redistributed in this repository).
3. Extract `jinghu-linux-userspace-aarch64.tar.gz` into `/usr/local/bin/` (or compile `tools/jinghu-touchd/jinghu-touchd.c` and `tools/wmt_nvram_push/wmt_nvram_push.c` for `aarch64`).
4. Apply the rootfs overlay and enable services:
   ```bash
   sudo ./scripts/install-overlay.sh /
   ```

### 4. Key Patches Highlight
- **MT6639 Bluetooth (`kernel/patches/0001-btmtk-fix-pre-cal-mode-2.patch`)**: When `/lib/firmware/conninfra.cfg` sets `pre_cal_mode=2` (`PRE_CAL_ALL_DISABLED`), `connv3` skips `btmtk_pre_cal_do_cal_cb()`, leaving `g_sbdev->is_pre_cal_done == FALSE` indefinitely. Patching `btmtk_char_dev.c` and `proj/btmtk_proj_sp.c` allows `/dev/stpbt` power-on to complete so `jinghu-bt-bridge` can attach `hci0`.
- **Goodix GT7997F Multi-Touch (`tools/jinghu-touchd/jinghu-touchd.c`)**: `jinghu`'s touch firmware operates exclusively in THP raw capacitance frame mode. `jinghu-touchd` reads 120Hz `51×76` frames via `/dev/xiaomi-touch` mmap + `POLLPRI`, tracks an adaptive baseline, extracts multi-touch centroids, and emits standard Linux MT-B events via `/dev/uinput`.
- **Clean Reboot (`rootfs-overlay/usr/lib/systemd/system-shutdown/99-jinghu-reboot.shutdown`)**: Works around shutdown hang during final platform teardown so `reboot` returns immediately to UEFI/ABL.

---

## Safety Warning
- Back up your stock `boot_a` / `boot_b` / `uefi_a` / `uefi_b` partitions before flashing UEFI.
- Never modify LUN 0 / 1 / 3 or stock GPT headers unless you have a verified recovery path.
- Proprietary Xiaomi / MediaTek / XRING firmware binaries are not included in this repository; users must extract them from their own device.

---

## Credits & Acknowledgments
- **ayyy** — `jinghu` Linux 6.18 port, UEFI direct boot (`O1LinuxBoot`), `jinghu-touchd`, MT6639 Bluetooth fix, audio/desktop integration
- **Project Silicium / Mu** — ARM64 UEFI foundation for XRING O1
- **Arch Linux ARM**, **Niri**, **DankMaterialShell (DMS)**, **Mesa Panthor** communities
