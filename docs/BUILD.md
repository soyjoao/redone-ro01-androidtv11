# Build Guide

This guide documents how to reproduce the `super_sparse.img` build for REDONE RO01 from LineageOS 18.1 sources on Ubuntu 22.04/24.04 (native Linux or WSL2).

---

## 1. Prerequisites

### Host Machine
- Ubuntu 22.04 LTS or 24.04 LTS (native or WSL2 with >= 32 GB RAM/swap recommended for Soong/Java builds)
- ~120 GB free disk space (`ext4` Linux filesystem, e.g. `/root/los18_atv` or `~/los18_atv`)
- Install base tools and Allwinner utilities:
  ```bash
  bash scripts/wsl2/setup_wsl2_env.sh
  ```

### External Binary Inputs (Not Included in This Repo)
Obtain or prepare these files locally before packaging:

1. **Stock `vendor.img` (Required):**
   Extract from your own REDONE RO01 NAND backup (`super.img`) using:
   ```bash
   python3 scripts/host/unpack_super_lp.py /path/to/backup/super.img ./stock_unpacked
   ```
   This yields `./stock_unpacked/vendor.img` (`149,659,648` bytes on stock firmware).
2. **`sas-creator/vendor_vndk` (Required for VNDKLite):**
   Clone `vendor_vndk` containing `vndk-28-arm32/` and `vndk-29-arm32/` directories.
3. **Optional Root App (`me.phh.superuser.apk`):**
   If building `lineage_a64_bvS-userdebug` (`ENABLE_SU=true`), download the F-Droid `me.phh.superuser` APK (`v1033`, expected SHA-256 `8350033f83e9029256046b1ca64519e9192f2b4a3e5bb8fdef679bbd8002ca9d`) and place it at:
   `$AOSP_SRC/device/phh/treble/superuser/me.phh.superuser.apk`
   *(Alternatively, build `LUNCH_TARGET=lineage_a64_bvN-userdebug ENABLE_SU=false` for a non-rooted build without this APK.)*
4. **Optional Android TV GApps (`GAPPS_ZIP`):**
   `MindTheGapps-11.0.0-arm-ATV-*.zip` (ARM 32-bit Android 11 TV). `build_vndklite_and_images.sh` automatically prunes heavy/incompatible bloat (`Katniss`, `AtvRemoteService`, `Backdrop`, `talkback`, `SetupWraithPrebuilt`) and injects only the 5 essential APKs + 6 permission/sysconfig XMLs (`PrebuiltGmsCorePano`, `Tubesky`, `SssAuthbridgePrebuilt`, `GoogleServicesFramework`, `GoogleFeedback`).
5. **Optional Pre-authorized ADB Public Key (`ADB_PUBKEY_PATH`):**
   Path to your workstation's `adbkey.pub` (NEVER the private key) to inject `/adb_keys` (`0644`, `u:object_r:adb_keys_file:s0`) so `ro.adb.secure=1` accepts your host on first boot without interactive prompt blocking headless setup.
6. **Optional Custom Bootanimation / Launcher (`BOOTANIM_ZIP`, `CUSTOM_LAUNCHER_APK`):**
   Optional overrides applied cleanly during packaging.

---

## 2. Sync LineageOS 18.1 + TrebleDroid Base

Sync a standard **LineageOS 18.1 (`lineage-18.1`)** tree combined with AndyCGYan's **`lineage_build_unified` / `treble_experimentations`** Treble patches (`device/phh/treble` on `android-11.0`, phh AOSP/Lineage patches applied, and `bash generate.sh lineage_atv` ready to run).

Verify `AOSP_SRC` points to the root of that synced tree:
```bash
export AOSP_SRC=~/los18_atv/src
export REPO_DIR=/path/to/redone-ro01-androidtv11
export WORK_DIR=~/los18_atv/work
```

---

## 3. Apply REDONE RO01 Patches & Device Extras

Apply each clean unified diff to its matching project:

```bash
git -C "$AOSP_SRC/system/core"               apply "$REPO_DIR/patches/01_system_core.patch"
# Optional: only if enabling an external USB Bluetooth dongle (see OPTIONAL_USB_BT_DONGLE.md)
# git -C "$AOSP_SRC/system/bt"               apply "$REPO_DIR/patches/02_system_bt.patch"
git -C "$AOSP_SRC/frameworks/base"           apply "$REPO_DIR/patches/03_frameworks_base.patch"
git -C "$AOSP_SRC/packages/apps/TvSettings"  apply "$REPO_DIR/patches/04_packages_apps_TvSettings.patch"
git -C "$AOSP_SRC/packages/apps/SetupWizard" apply "$REPO_DIR/patches/05_packages_apps_SetupWizard.patch"
git -C "$AOSP_SRC/device/lineage/atv"        apply "$REPO_DIR/patches/06_device_lineage_atv.patch"
git -C "$AOSP_SRC/device/phh/treble"         apply "$REPO_DIR/patches/07_device_phh_treble.patch"
```

Copy `ro01_ir` + sanitized `ro01_keylayouts`, then generate product makefiles in `device/phh/treble`:

```bash
mkdir -p "$AOSP_SRC/device/phh/treble/ro01_ir" "$AOSP_SRC/device/phh/treble/ro01_keylayouts"
cp -f "$REPO_DIR/device-extras/ro01_ir/"* "$AOSP_SRC/device/phh/treble/ro01_ir/"
cp -f "$REPO_DIR/device-extras/keylayouts/"*.kl "$AOSP_SRC/device/phh/treble/ro01_keylayouts/"

# Optional if building bvS with phh-su:
# cp /path/to/me.phh.superuser.apk "$AOSP_SRC/device/phh/treble/superuser/me.phh.superuser.apk"

(cd "$AOSP_SRC/device/phh/treble" && bash generate.sh lineage_atv)
```

Verify `device/phh/treble/lineage_a64_bvS.mk` inherits `device/phh/treble/lineage_atv.mk` and sets `PRODUCT_CHARACTERISTICS := tv`.

---

## 4. Compile `systemimage` & `validatekeymaps`

```bash
export AOSP_SRC REPO_DIR WORK_DIR
export LUNCH_TARGET=lineage_a64_bvS-userdebug
export ENABLE_SU=true
bash "$REPO_DIR/scripts/wsl2/build_lineageos_atv.sh"
```

This builds `system.img`, validates all 16 IR keylayouts with `validatekeymaps`, and writes unsparsed `$WORK_DIR/raw_compiled_system.img`.

---

## 5. Build VNDKLite `system.img` & Kernel-4.9 `product.img`

Requires `sudo` / root privileges in Linux/WSL2 so loop mounts preserve exact SELinux `security.selinux` extended attributes (`xattr`).

```bash
sudo \
  AOSP_SRC="$AOSP_SRC" \
  REPO_DIR="$REPO_DIR" \
  WORK_DIR="$WORK_DIR" \
  VNDK_DIR="/path/to/sas-creator/vendor_vndk" \
  VENDOR_IMG="/path/to/stock_unpacked/vendor.img" \
  ADB_PUBKEY_PATH="$HOME/.android/adbkey.pub" \
  GAPPS_ZIP="/path/to/MindTheGapps-11.0.0-arm-ATV-20230922_081030.zip" \
  bash "$REPO_DIR/scripts/wsl2/build_vndklite_and_images.sh"
```

*(Omit `ADB_PUBKEY_PATH` or `GAPPS_ZIP` if you do not want those optional injections.)*

---

## 6. Pack & Verify `super_sparse.img`

Make sure `lpmake`, `lpunpack`, and `lpdumps` are either in `PATH` (`/usr/local/bin/` from AOSP `otatools`) or built in `$AOSP_SRC/out/host/linux-x86/bin/`:

```bash
sudo \
  AOSP_SRC="$AOSP_SRC" \
  WORK_DIR="$WORK_DIR" \
  OUT_DIR="$WORK_DIR/out" \
  VENDOR_IMG="/path/to/stock_unpacked/vendor.img" \
  bash "$REPO_DIR/scripts/wsl2/pack_and_verify_super.sh"
```

Outputs in `$WORK_DIR/out/`:
- `super_sparse.img` — Ready to flash via `fastboot -S 16M flash super`
- `lpdump_super.txt` — Partition extent verification dump
- `SHA256SUMS.txt` — Checksums after lossless `img2simg` / `simg2img` round-trip verification
