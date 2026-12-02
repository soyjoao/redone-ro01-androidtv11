# Port Architecture & Design Decisions

This document explains why key architectural constraints on the REDONE RO01 dictated the structure of the LineageOS 18.1 port.

---

## 1. Why `arm32_binder64` (`a64`) Userspace on a 64-bit Cortex-A53 SoC?

Although the Allwinner H616 CPU (4x Cortex-A53) and stock Linux `4.9.170` kernel run in 64-bit mode (`aarch64` with `CONFIG_COMPAT=y` and 64-bit Binder IPC), the Android userland **must** remain 32-bit (`armeabi-v7a`, target `lineage_a64_bvS`):

1. **Zero 64-bit vendor libraries:** Stock `/vendor` ships exclusively 32-bit binaries (`vendor/lib/` only; `vendor/lib64/` does not exist, `ro.product.cpu.abilist64` is empty).
2. **Passthrough GPU HAL constraint:** Under Project Treble, `android.hardware.graphics.mapper@2.1` and ARM's proprietary Mali-G31 driver (`libGLES_mali.so`) are loaded **in-process via `dlopen()`** inside `SurfaceFlinger`, `HwUI`, and every graphical app. A 64-bit process cannot load a 32-bit ELF shared object.
3. **Proprietary media/display/connectivity HALs:** `CedarX` (`media.omx@1.0`), `hwcomposer.cupid.so`, `libdisplayd.so`, `audio.primary.cupid.so`, and the patched Realtek BT HAL exist only as 32-bit blobs tied to the stock 4.9.170 kernel ABI.
4. **Raw NAND keeps the stock kernel locked:** Allwinner's proprietary `CONFIG_SUNXI_RAWNAND=y` / NFTL storage stack prevents casually swapping to a mainline Linux or Android 12+ (`5.4+` eMMC-only) BSP.
5. **1 GiB RAM budget:** Single-ABI `armeabi-v7a` avoids running duplicate `zygote` + `zygote64` processes and saves ~30%+ memory footprint compared to 64-bit ART pointer overhead.

---

## 2. Keeping Stock `boot.img` & `vendor.img` Intact

- **`boot.img` (nand0p3):** Kept unmodified so kernel `4.9.170`, Raw NAND drivers, DTB, `AXP1530` PMIC bindings, and first-stage ramdisk remain 100% stock.
- **`vendor.img` (inside `super`):** Kept bit-exact (`149,659,648` bytes), preserving Mali-G31, CedarX HW video decoders, HWC/DisplayConfig HIDL, `ssv6x5x` Wi-Fi, and the patched Realtek USB Bluetooth stack (`0bda:b720`).
- **`system` + `product` (inside `super`):** Rebuilt cleanly from LineageOS 18.1 source + TrebleDroid `vndklite`, packed alongside stock `vendor.img` using `lpmake` within the `2,139,095,040`-byte `sb` group budget.

---

## 3. Solving `/product` Mounting & Kernel 4.9 `ext4` Compatibility

During early bring-up, rebuilding Android 11 `/product` as a separate dynamic partition failed to mount on boot (causing missing `WebView`, missing `ModuleMetadata`, ignored `/product/build.prop` properties, and a 60-second framework crash loop). Two root causes were resolved together:

1. **Incompatible `ext4` feature flags in modern `mke2fs`:** Kernel `4.9.170` rejects `metadata_csum`, `64bit`, `has_journal` on read-only system/product images, and specifically rejects `flex_bg` when mounting `product` over `dm-2`. [`build_vndklite_and_images.sh`](../scripts/wsl2/build_vndklite_and_images.sh) formats `product.img` with strict flags (`^has_journal,^metadata_csum,^64bit,^flex_bg`) and verifies `tune2fs -l` before packing.
2. **Stock Android 10 ramdisk omits `/product` mount:** Because stock `boot.img` `first_stage_mount` didn't always map `/product` early enough, [`01_system_core.patch`](../patches/01_system_core.patch) mounts `/dev/block/mapper/product` (fallback `/dev/block/dm-2`) in `SecondStageMain()` **before `PropertyInit()`**, reinforced by `on early-fs` and `on fs` rules in [`device-extras/init/ro01_hw.rc`](../device-extras/init/ro01_hw.rc).

---

## 4. Property Precedence (`property_service.cpp`)

Android's `init` loads properties in order so later files override earlier ones:
1. `/system/etc/prop.default`
2. `/vendor/build.prop` (stock)
3. `/product/build.prop`

Stock `/vendor/build.prop` ships high phone-style `dalvik.vm.*` heap settings that starve a 970 MiB TV Box. Therefore [`07_device_phh_treble.patch`](../patches/07_device_phh_treble.patch) (`PRODUCT_PRODUCT_PROPERTIES` in `lineage_atv.mk`) and [`configs/product_build_prop_extras.prop`](../configs/product_build_prop_extras.prop) inject low-RAM / `dex2oat` / LMKD properties (`ro.config.per_app_memcg=false`, `dalvik.vm.heapgrowthlimit=96m`, `dalvik.vm.heapsize=192m`, `dalvik.vm.dex2oat-Xmx=256m`, `ro.lmk.thrashing_limit=30`, `ro.sys.fw.bg_apps_limit=8`, `persist.traced.enable=0`) into `/product/build.prop` so they cleanly take precedence over `/vendor/build.prop` without modifying `vendor.img`.

---

## 5. Native `TvSettings` Allwinner & UX Integration

Instead of shipping third-party overlay companion apps or parallel settings menus, [`04_packages_apps_TvSettings.patch`](../patches/04_packages_apps_TvSettings.patch) integrates directly into LineageOS `TwoPanelSettingsOverlay` (`LOCAL_OVERRIDES_PACKAGES := TvSettings Settings`):

- **Display (`AllwinnerDisplayConfigClient.java` + `AllwinnerScreenMarginFragment.java`):** Talks directly to `vendor.display.config@1.0::IDisplayConfig/default` using raw `HwBinder` / `HwParcel` calls (avoiding Soong HIDL namespace collisions in AOSP trees and avoiding any JNI binary dependency). Includes a 15-second auto-revert `AlertDialog` when switching HDMI resolutions, HDR, or color formats.
- **Audio (`AllwinnerAudioController.java`):** Calls `AudioManager.setParameters("audio_devices_out_active=...")` directly (matching the behavior of stock vendor audio control without `softwinner.audio.jar`), and restores selection on `BOOT_COMPLETED`.
- **Hardware & Thermal Protection (`AllwinnerHardwareExtrasController.java` + `AllwinnerThermalMonitorService.java`):** Controls the front blue LED via sysfs, switches CPU/GPU governors (`ro01_hw.rc` grants `system:system` ownership to `cpufreq`/`devfreq` nodes so no `su` call is needed), reads `thermal_zone0`, throttles to `ondemand` with a toast warning at `>= 85 °C`, and initiates a clean Android shutdown after two consecutive readings `>= 95 °C` (well before the kernel's 115 °C thermal trip).
- **Dynamic Font Overlays (`AllwinnerUiTweaksHelper.java` + `DisplaySoundFragment.java`):** Early builds failed to switch system font overlays from Settings because `TvSettings` / `TwoPanelSettingsOverlay` lacked `android.permission.CHANGE_OVERLAY_PACKAGES` in both manifests and `com.android.tv.settings.xml`, and `/product/overlay/` required `/product` mounting properly (`^flex_bg` + `SecondStageMain`). `TvSettings` now grants `CHANGE_OVERLAY_PACKAGES` and queries `IOverlayManager` dynamically for any installed `android.theme.customization.font` overlays alongside the stock Roboto default.
- **Private DNS, BT & First Boot:** Adds Private DNS (DoT) into `NetworkFragment` (replacing heavy `hosts`/daemon ad-blockers), keeps `MainFragment.supportBluetooth()` honoring `PackageManager.FEATURE_BLUETOOTH` (hidden on stock BT-less hardware; ready with multi-profile Connect/Disconnect and 120s discoverable support if an external BT dongle mod is applied), sets `HDMI_CONTROL_VOLUME_CONTROL_ENABLED = false` by default (`03_frameworks_base.patch`), and skips mandatory BT setup on first boot (`05_packages_apps_SetupWizard.patch`).

---

## 6. Native C Input Translator (`ro01_ir_daemon.c`)

Java accessibility-based IR mouse tools typically cost 15–25 MiB RAM and suffer `WindowManager` crashes under Android 11 long-presses. [`device-extras/ro01_ir/ro01_ir_daemon.c`](../device-extras/ro01_ir/ro01_ir_daemon.c) solves IR, Air Mouse, and mouse-cursor control in a single ~1.8 MiB RSS C binary via `/dev/uinput`:
- Decodes `sunxi-ir` `EV_MSC/MSC_SCAN` events for NEC address `0xfe01` into standard `EV_KEY` events using [`ro01-ir-remote.kl`](../device-extras/ro01_ir/ro01-ir-remote.kl).
- Translates Air Mouse `0c45:51f4` `BTN_RIGHT` (273) into `KEY_BACK` (158).
- Toggles **Virtual Mouse Mode** when IR `MOUSE` (`code 0x00`) is pressed, converting IR D-Pad arrows into accelerated `EV_REL` cursor motion and `OK` into `BTN_LEFT`.
- Paired with the `key 28 DPAD_CENTER` change in `Generic.kl` (`03_frameworks_base.patch`), virtual keyboards no longer dismiss prematurely when pressing Air Mouse OK.

---

## 7. Why Certain Mods Were Excluded

- **Audio DSP FX (`Dolby`, `JamesDSP`, `ViPER4Android`):** AOSP `EffectsConfig.cpp` loads `/vendor/etc/audio_effects.xml` with highest precedence. Keeping `/vendor` stock blocks system-only effect injection, and software DSP conflicts with `HDMI_RAW` passthrough while consuming scarce RAM.
- **Magisk / KernelSU:** KernelSU requires `CONFIG_KPROBES=y` (disabled in stock `config.gz`) or manual kernel source hooks. Magisk on pure 32-bit `armeabi-v7a` userland with 970 MiB RAM carries higher `SIGILL`/daemon overhead risk than PHH's minimal `phh-su` daemon + `me.phh.superuser`.
- **Android 12+ GSIs on 970 MiB RAM:** Even heavily pruned Android 11 + minimal GMS (`PrebuiltGmsCorePano` + `Tubesky` Play Store) leaves narrow free-memory margins. Android 12+ increases baseline `SystemUI`/APEX memory usage significantly while colliding with missing `4.9.170` eBPF JIT support (`# CONFIG_BPF_JIT`).
