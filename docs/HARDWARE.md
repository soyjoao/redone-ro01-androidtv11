# Hardware & Firmware Reference — REDONE RO01 (Allwinner H616 / Raw NAND)

## 1. Platform Identification

| Property | Value |
| :--- | :--- |
| `ro.board.platform` | `cupid` |
| `ro.boot.hardware` / `ro.hardware` | `sun50iw9p1` |
| `ro.product.vendor.name` | `walley` |
| `ro.product.vendor.platform` | `homlet` |
| `ro.vndk.version` | `29` |
| `ro.product.cpu.abilist` | `armeabi-v7a,armeabi` (`abilist64` empty) |
| `ro.zygote` | `zygote32` |
| `ro.opengles.version` | `196610` (OpenGL ES 3.2) |

- **PMIC:** `axp1530` (`axp1530-dcdc1..3`, `axp1530-aldo1`, `axp1530-dldo1`)
- **Kernel:** Linux `4.9.170` (`SMP preempt mod_unload modversions aarch64`, full extracted stock config saved in [`configs/kernel_4.9.170_defconfig.txt`](../configs/kernel_4.9.170_defconfig.txt))
- **Stock U-Boot:** `2018.05` (`boot_type=0` / Raw NAND, `cma=64M`, `bootcmd=run setargs_nand boot_normal`)

---

## 2. Raw NAND Partition Layout (`/dev/block/nand0`)

Total capacity: `8069120` 1K-blocks (~7.69 GiB raw logical blocks in `/proc/partitions`). See [`configs/partitions.txt`](../configs/partitions.txt) and [`configs/cmdline_sanitized.txt`](../configs/cmdline_sanitized.txt).

| Device | Name | Purpose |
| :--- | :--- | :--- |
| `nand0p1` | `bootloader` | 32 MiB FAT16 partition (`bootlogo.bmp`, `fastbootlogo.bmp`, `magic.bin`, SFT fonts, battery BMPs) |
| `nand0p2` | `env` | 16 MiB U-Boot environment variables |
| `nand0p3` | `boot` | 32 MiB Android boot image header v2 (64-bit `4.9.170` kernel + gzip ramdisk + DTB) |
| `nand0p4` | `super` | **2 GiB** (`2,147,483,648` bytes) Android Dynamic Partitions container (`system`, `vendor`, `product` in group `sb`) |
| `nand0p5` | `misc` | 16 MiB BCB / boot mode message |
| `nand0p6` | `recovery` | 32 MiB stock recovery image |
| `nand0p7` | `cache` | ~890 MiB cache partition |
| `nand0p8..p10` | `vbmeta`, `vbmeta_system`, `vbmeta_vendor` | 16 MiB each (AVB disabled / verification unlocked in stock configuration) |
| `nand0p11..p16` | `metadata`, `private`, `frp`, `empty`, `media_data`, `Reserve0` | Device-unique calibration, factory MAC/`snum` data, metadata |
| `nand0p17` | `UDISK` | ~4.56 GiB `/data` userdata (`f2fs`) |

### Stock `boot.img` Header v2 Offsets (`scripts/host/unpack_android_boot.py`)

| Field | Value |
| :--- | :--- |
| Header version | `2` (`header_size = 1660`, `page_size = 2048`) |
| `kernel_addr` | `0x40080000` (`kernel_size = 18,651,144` bytes) |
| `ramdisk_addr` | `0x43000000` (`ramdisk_size = 771,329` bytes, `gzip`) |
| `dtb_addr` | `0x44000000` (`dtb_size = 119,955` bytes) |
| `tags_addr` | `0x40000100` |
| OS Version / Patch | Android `10.0.0` / `2019-12` |

### `super` Dynamic Partition Geometry (`configs/lpdump_super_layout.txt`)

- Block device: `super`, size `2,147,483,648` bytes (2 GiB), `metadata_max_size = 65536`, `metadata_slot_count = 2`
- Group `sb` maximum size: **`2,139,095,040` bytes**
- Latest LineageOS 18.1 ATV + pruned MindTheGapps Rev 2 layout:
  - `system`: `1,736,048` sectors (`888,856,576` B / ~847.7 MiB)
  - `vendor` (stock): `292,304` sectors (`149,659,648` B / ~142.7 MiB)
  - `product`: `389,656` sectors (`199,503,872` B / ~190.3 MiB)
  - Free headroom in `sb`: **~859 MiB**

---

## 3. Stock Kernel `4.9.170` Constraints

Verified directly from `/proc/config.gz` ([`configs/kernel_4.9.170_defconfig.txt`](../configs/kernel_4.9.170_defconfig.txt)):

- `CONFIG_ARM64=y`, `CONFIG_64BIT=y`, `CONFIG_COMPAT=y` (runs 64-bit kernel with 32-bit `armeabi-v7a` userland compatibility)
- `CONFIG_MODVERSIONS=y` (out-of-tree kernel modules must match exact `Module.symvers`)
- `CONFIG_PSTORE_RAM=y` is compiled in, but **no `ramoops`/`reserved-memory` DT node exists** in the stock DTB, so `/sys/fs/pstore` cannot persist panic logs across resets.
- **Missing kernel features relative to Android 12+ / modern tooling:**
  - `# CONFIG_KPROBES is not set` (blocks dynamic kprobe-based root hooks like standard KernelSU)
  - `# CONFIG_BPF_JIT is not set` (limits modern eBPF JIT pipelines)
  - `# CONFIG_CGROUP_PIDS is not set`, `# CONFIG_USERFAULTFD is not set`, no `UTS_NS`/`USER_NS`/`PID_NS`
  - Missing `/sys/kernel/autohotplug/` and `cpu_budget_cooling/roomage` nodes referenced by generic H616 `init.device.rc` templates

---

## 4. Subsystems & Interfaces

### Display (`vendor.display.config@1.0::IDisplayConfig`)
- Implemented inside stock `/vendor` (`hwcomposer.cupid.so` + `libdisplayd.so` / `composer@2.2-service`).
- Exposes HIDL transactions for HDMI active mode, supported mode enumeration, margin/overscan (`setDisplayArgs`), dataspace (`Auto=0`, `HDR10=1`, `SDR=3`), and pixel format (`Auto=0`, `YUV422_12BIT=4`, `YUV420_10BIT=6`, `YUV444_8BIT=5`, `RGB888_8BIT=1`).
- Note: `getSupportedPixelFormats()` on stock `composer@2.2-service` aborts with `_hidl_cb not called` on displays lacking an EDID pixel-format block; [`AllwinnerDisplayConfigClient.java`](../patches/04_packages_apps_TvSettings.patch) exposes a safe static list instead of calling that transaction.

### Media & Audio
- **CedarX OMX HW Decoders:** `OMX.allwinner.video.decoder.{avc,hevc,vp9,vp8,mpeg2,mpeg4,h263}` loaded via `media.omx@1.0-service`.
- **ALSA Interfaces:** `audiocodec`, `sndspdif`, `sndahub`, `sndhdmi` (`SUNXI-HDMIAUDIO`), `snddaudio0` managed by `audio.primary.cupid.so` (`android.hardware.audio@5.0`).
- **Audio Routing Parameters (`AudioManager.setParameters`):** `audio_devices_out_active=AUDIO_CODEC,AUDIO_HDMI` (dual simultaneous), `AUDIO_HDMI` (PCM), `HDMI_RAW` (AC3/E-AC3/DTS passthrough), and `AUDIO_CODEC` (3.5mm analog AV).

### Connectivity & Peripherals
- **Wi-Fi (`ssv6x5x.ko`):** Dual-band 2.4 GHz + 5 GHz (`wlan0` / `p2p0`). Note: if `eth0` has link, Android `ConnectivityService` drops concurrent Wi-Fi `NetworkRequest`s (`CMD_START_CONNECT but no requests and not connected, bailing`).
- **Bluetooth (`rtl_btlpm.ko` + `rtk_btusb.ko`):** USB Realtek RTL8723BU (`0bda:b720`) bound to `/dev/rtkbt_dev` (`0660 bluetooth:net_bt_admin`, see [`device-extras/init/rtk_btusb.rc`](../device-extras/init/rtk_btusb.rc) and [`device-extras/bluetooth/`](../device-extras/bluetooth/)). Stock `vendor.img` carries an 8-byte Thumb-2 patch in `android.hardware.bluetooth@1.0-impl.so` forcing selection of `libbt-realtek.so`.
- **IR & Front LED & Thermal:**
  - IR hardware receiver: `7040000.s_cir` (`sunxi-ir`), NEC scancode family `0xfe01`.
  - Front blue LED sysfs: `/sys/class/gpio_sw/normal_led/light`.
  - SoC thermal sensor: `/sys/class/thermal/thermal_zone0/temp` (millidegrees C).
