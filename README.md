# LineageOS 18.1 (Android TV 11) for REDONE RO01 (Allwinner H616)

Maintainer source patches, device extras, hardware configuration references, and reproducible packaging scripts for running **LineageOS 18.1 Android TV (`a64_bvS` / `arm32_binder64` VNDKLite)** on the **REDONE RO01** (`Allwinner H616 / sun50iw9p1`) Raw NAND TV Box.

This port replaces only the `super` dynamic image (`system` + `product` built cleanly from source, paired with the bit-exact stock `vendor.img`), preserving the original `boot.img` (`4.9.170` kernel with proprietary Raw NAND NFTL driver), `recovery.img`, and U-Boot environment for low brick risk and instant rollback.

| REDONE RO01 TV Box | Stock IR Remote Control |
| :---: | :---: |
| <img src="assets/redone-ro01-tvbox.jpg" alt="REDONE RO01 TV Box" width="320" /> | <img src="assets/redone-ro01-remote.jpg" alt="REDONE RO01 Stock IR Remote Control" width="320" /> |

---

## Hardware Summary

| Component | Observed Specification |
| :--- | :--- |
| **Model / Board** | REDONE RO01 (`Allwinner sun50iw9p1` / `cupid` / `titan-p1`) |
| **SoC / CPU** | Allwinner H616 — 4x ARM Cortex-A53 (`aarch64` kernel, 32-bit `armeabi-v7a` userland) |
| **GPU** | ARM Mali-G31 MP2 (Bifrost, OpenGL ES 3.2 via 32-bit `libGLES_mali.so`) |
| **PMIC** | AXP1530 / AXP313A (`axp1530`) |
| **Memory** | 1 GiB physical RAM (~970 MiB usable) + 727 MiB `lz4` ZRAM (`/dev/block/zram0`) |
| **Storage** | 8 GiB Raw NAND (`/dev/block/nand0`, `boot_type=0`, `CONFIG_SUNXI_RAWNAND=y`), 2 GiB dynamic `super` (`sb` group ceiling `2,139,095,040` bytes) |
| **Wi-Fi / Ethernet** | `ssv6x5x` Dual-Band 2.4/5 GHz + 100 Mbps Ethernet (`eth0`) |
| **Bluetooth** | None on stock hardware *(optional USB Realtek RTL8723BU `0bda:b720` mod guide in [`docs/OPTIONAL_USB_BT_DONGLE.md`](docs/OPTIONAL_USB_BT_DONGLE.md))* |
| **Input / IR** | `sunxi-ir` (`7040000.s_cir`, NEC `0xfe01`); Air Mouse `0c45:51f4` (`BTN_RIGHT -> KEY_BACK`) supported when connected |
| **Stock Firmware Base** | Android 10 (`QP1A.191105.004`), Kernel `4.9.170 aarch64`, VNDK 29 (`armeabi-v7a`) |

---

## Status & Known Constraints

### Working
- **Android TV UI & SystemUI (`common_full_tv.mk`):** Native LineageOS 18.1 Leanback / `TwoPanelSettingsOverlay` UI (`213 dpi` default) with SystemUI null-safety patches for TV mode (no Keyguard crash).
- **Hardware Video & Audio:** Allwinner **CedarX OMX** hardware decoders (`H.264`, `HEVC/H.265`, `VP9`, `VP8`, `MPEG2`, `MPEG4`, `H.263`), software `AV1` (`c2.android.av1.decoder`), ALSA HDMI/Analog dual output, HDMI passthrough (`AC3`/`E-AC3`/`DTS`), and **HDMI-CEC** (navigation/power enabled; CEC volume hijacking disabled by default so local volume works).
- **Native Allwinner `TvSettings` Integration:** Reverse-engineered `vendor.display.config@1.0::IDisplayConfig` (`HwBinder`) and `AudioManager.setParameters()` controls directly inside **Settings**:
  - HDMI resolution (with 15s auto-revert confirmation dialog), overscan width/height margins (80%–100%), HDR mode (`Auto` / `HDR10` / `SDR`), and color format.
  - Display scale (`213`/`180`/`160` dpi), dynamic system font overlay switching (`IOverlayManager` with `CHANGE_OVERLAY_PACKAGES`), font scale, rotation, animation scale, pointer size/speed, Private DNS (DoT), and per-app boot autostart.
  - Hardware extras: front blue LED night-mode toggle (`normal_led`), CPU/GPU governor profile (`performance` / `schedutil` / `interactive` / `ondemand`), live CPU temperature readout, and thermal watchdog daemon (throttles at 85 °C, shuts down cleanly at 95 °C).
- **IR & Optional Air Mouse Daemon (`ro01_ir_daemon`):** Lightweight C `/dev/uinput` translator (~1.8 MiB RSS) decoding stock `customer_ir_fe01` `EV_MSC` frames, mapping optional `0c45:51f4` Air Mouse `BTN_RIGHT -> KEY_BACK`, fixing `Generic.kl` `key 28 -> DPAD_CENTER` for on-screen TV keyboards, and providing a built-in **Virtual Mouse Mode** toggled by the IR `MOUSE` key (`0x00`) with zero AccessibilityService overhead.
- **Networking & Optional USB Bluetooth:** Dual-band 2.4/5 GHz Wi-Fi (`ssv6x5x`, note Android prioritizes `eth0` if an Ethernet cable is plugged in). Because the factory REDONE RO01 has no onboard Bluetooth hardware, `FEATURE_BLUETOOTH` stays disabled by default just like stock; optional USB dongle support (`RTL8723BU`) is documented separately in [`docs/OPTIONAL_USB_BT_DONGLE.md`](docs/OPTIONAL_USB_BT_DONGLE.md).

### Hardware & Architectural Limitations
- **32-bit `arm32_binder64` (`a64`) Userspace Required:** Stock `/vendor` contains zero `lib64` libraries; passthrough GPU HAL (`libGLES_mali.so` + `graphics.mapper@2.1`), CedarX codecs, and HWC are 32-bit `armeabi-v7a` only, and 1 GiB RAM cannot sustain dual 64/32 Zygotes cleanly.
- **Stock Kernel `4.9.170` Lock:** Allwinner's NFTL Raw NAND driver (`nand0`) is tightly coupled to the vendor 4.9.170 tree; mainline Linux / BSP Android 12+ (`5.4+`) trees targeting eMMC boards do not boot or flash Raw NAND `AXP1530` units.
- **`userdebug` + `SELinux permissive` & Widevine L3:** Inherited from stock `boot.img` (`androidboot.selinux=permissive`, `secure_os_exist=0`) and vendor sepolicy v26.0; `ro.adb.secure=1` enforces on-screen RSA authorization when ADB is enabled.
- **No TWRP for Raw NAND:** Recovery and flashing rely on **Fastboot (`fastboot -S 16M`)** and **Allwinner FEL (`xfel`)**.
- **Low-RAM Discipline:** With ~970 MiB physical RAM, avoid heavy background daemons (Samba, `Traceur`, Accessibility mouse overlays, non-pruned GApps like `Katniss`/`AtvRemoteService`).

---

## Prebuilt Clean Release

A clean **Vanilla** `super` image (stock Android TV launcher, no GApps, no built-in BT dongle hacks, no pre-baked ADB keys, standard AOSP cursors/fonts) is published on the [Releases](https://github.com/soyjoao/redone-ro01-androidtv11/releases) page for hardware-matching **REDONE RO01 (`sun50iw9p1` / `AXP1530` / Raw NAND)** units. Always dump your stock NAND first before flashing.

---

## Repository Structure

```text
.
├── assets/                          # Target device and stock IR remote photos
├── patches/                         # Clean source patches for LineageOS 18.1 + TrebleDroid
│   ├── 01_system_core.patch         # Early /product mount in SecondStageMain before PropertyInit()
│   ├── 02_system_bt.patch           # Optional: isolate BTM_BYPASS_EXTRA_ACL_SETUP to BR_EDR (for USB BT dongles)
│   ├── 03_frameworks_base.patch     # SystemUI TV null-safety, Generic.kl key 28, HDMI-CEC vol default, Home priority, AppWarnings
│   ├── 04_packages_apps_TvSettings.patch  # Allwinner IDisplayConfig HwBinder, Audio, dynamic font overlays, Thermal, DNS/Autostart
│   ├── 05_packages_apps_SetupWizard.patch # Grant NETWORK_SETTINGS & skip mandatory BT pairing on first boot
│   ├── 06_device_lineage_atv.patch  # Strip phone/camera/Traceur bloat + persist ADB TCP port when enabled
│   └── 07_device_phh_treble.patch   # lineage_atv.mk, LMKD/RAM props, bdroid_buildcfg.h, base.mk, superuser Android.mk
├── device-extras/
│   ├── ro01_ir/                     # C uinput IR + Virtual Mouse + optional 0c45:51f4 Air Mouse Back daemon & keymap
│   ├── keylayouts/                  # 16 validatekeymaps-verified IR & remote .kl layouts
│   ├── init/                        # ro01_hw.rc, optional rtk_btusb.rc, optional appsdisable hook
│   └── bluetooth/                   # Optional external RTL8723BU dongle reference configs & ueventd rule diff
├── configs/                         # Stock kernel 4.9.170 defconfig, NAND partitions, super lp layout, LMKD props
├── scripts/
│   ├── wsl2/                        # Build, VNDKLite/^flex_bg image split, lpmake pack & offline verification
│   └── host/                        # Offline boot/super unpackers, ADB NAND backup, web remote, scrcpy helper
└── docs/
    ├── HARDWARE.md                  # SoC, NAND map, boot header v2 offsets, ALSA/OMX/IDisplayConfig internals
    ├── ARCHITECTURE.md              # 32-bit binder64 rationale, ^flex_bg + /product mount, LMKD & RE notes
    ├── BUILD.md                     # Step-by-step build workflow, patches & external prerequisites
    ├── FLASH_AND_RECOVERY.md        # Backup, sparse Fastboot flashing, FEL jump, Windows USB tips & rollback
    └── OPTIONAL_USB_BT_DONGLE.md    # Guide for enabling optional external RTL8723BU (0bda:b720) USB Bluetooth dongles
```

---

## Quick Start (Build Overview)

> [!IMPORTANT]
> Full source compilation requires a Linux/WSL2 host with **LineageOS 18.1** synced alongside **TrebleDroid / AndyCGYan** patches (~100 GB free disk), plus your box's own `vendor.img` extracted from a stock NAND backup. Prebuilt proprietary vendor blobs, APKs, and GApps archives are **not** redistributed in this repository.

1. **Back up your device first** using [`backup_nand.ps1`](scripts/host/backup_nand.ps1) and extract `vendor.img` via [`unpack_super_lp.py`](scripts/host/unpack_super_lp.py). See [`docs/FLASH_AND_RECOVERY.md`](docs/FLASH_AND_RECOVERY.md).
2. **Prepare WSL2 / Linux tools** with [`setup_wsl2_env.sh`](scripts/wsl2/setup_wsl2_env.sh).
3. **Apply `patches/01..07*.patch`** to your synced LineageOS 18.1 tree, place external prerequisites (`sas-creator/vendor_vndk`, optional `me.phh.superuser.apk` v1033, optional `MindTheGapps-11.0.0-arm-ATV`), and run:
   - [`build_lineageos_atv.sh`](scripts/wsl2/build_lineageos_atv.sh)
   - [`build_vndklite_and_images.sh`](scripts/wsl2/build_vndklite_and_images.sh)
   - [`pack_and_verify_super.sh`](scripts/wsl2/pack_and_verify_super.sh)
   Detailed instructions are in [`docs/BUILD.md`](docs/BUILD.md).
4. **Flash `super_sparse.img`** from native Fastboot with `-S 16M` (see [`docs/FLASH_AND_RECOVERY.md`](docs/FLASH_AND_RECOVERY.md)).

---

## Credits & Upstream Projects

- [LineageOS](https://github.com/LineageOS) — Android TV 11 base (`lineage-18.1`, `android_device_lineage_atv`, `TvSettings`)
- [TrebleDroid](https://github.com/TrebleDroid) / `phhusson` & [AndyCGYan](https://github.com/AndyCGYan) — Project Treble `lineage_build_unified`, `sas-creator` (`vendor_vndk`), and `device_phh_treble` foundation
- [bibinktom/h616-stick-flasher](https://github.com/bibinktom/h616-stick-flasher) & [xboot/xfel](https://github.com/xboot/xfel) — Allwinner H616 FEL-to-Fastboot jump (`0x07000118`) and sparse flashing insight
- [linux-sunxi/sunxi-tools](https://github.com/linux-sunxi/sunxi-tools) — Allwinner FEL/FEX tooling
- [DesktopECHO/T95-H616-Malware](https://github.com/DesktopECHO/T95-H616-Malware) — Malware IOC reference used to audit stock firmware cleanliness

---

## License

All original device scripts, C/Java sources, and patches in this repository are licensed under the **Apache License 2.0** (see [`LICENSE`](LICENSE)), matching the upstream AOSP / LineageOS components they extend.
