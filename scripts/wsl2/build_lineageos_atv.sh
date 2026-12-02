#!/usr/bin/env bash
set -euo pipefail

# Build LineageOS 18.1 Android TV GSI (arm32_binder64 / phhgsi_a64_ab) for REDONE RO01.
#
# Required env:
#   AOSP_SRC  - Path to synced LineageOS 18.1 + TrebleDroid source tree
# Optional env:
#   REPO_DIR  - Path to this repository (auto-detected)
#   WORK_DIR  - Output working directory (default: $PWD/work)
#   LUNCH_TARGET - Defaults to lineage_a64_bvS-userdebug (or lineage_a64_bvN-userdebug without su)
#   JOBS      - Make parallelism (default: nproc)
#   ENABLE_SU - Set WITH_SU=true during build (default: true)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
SRC="${AOSP_SRC:?Set AOSP_SRC to your LineageOS 18.1 source root}"
WORK_DIR="${WORK_DIR:-$PWD/work}"
LUNCH_TARGET="${LUNCH_TARGET:-lineage_a64_bvS-userdebug}"
JOBS="${JOBS:-$(nproc)}"
ENABLE_SU="${ENABLE_SU:-true}"

OUT_PROD="$SRC/out/target/product/phhgsi_a64_ab"
OUT_SYS="$OUT_PROD/system"
SIMG2IMG="${SIMG2IMG:-$(command -v simg2img || echo "$SRC/out/host/linux-x86/bin/simg2img")}"

mkdir -p "$WORK_DIR"
LOG="$WORK_DIR/build_lineageos_atv.log"

echo "=== [1/5] Syncing device-extras/ro01_ir and keylayouts into AOSP tree ===" | tee "$LOG"
mkdir -p "$SRC/device/phh/treble/ro01_ir" "$SRC/device/phh/treble/ro01_keylayouts"
cp -f "$REPO_DIR/device-extras/ro01_ir/"* "$SRC/device/phh/treble/ro01_ir/"
cp -f "$REPO_DIR/device-extras/keylayouts/"*.kl "$SRC/device/phh/treble/ro01_keylayouts/"

echo "=== [2/5] Cleaning stale phone/carrier outputs in \$OUT_SYS ===" | tee -a "$LOG"
rm -rf \
  "$OUT_SYS/system_ext/priv-app/Settings" \
  "$OUT_SYS/system_ext/etc/permissions/com.android.settings.xml" \
  "$OUT_SYS/system_ext/etc/compatconfig/settings-platform-compat-config.xml" \
  "$OUT_SYS/priv-app/TeleService" \
  "$OUT_SYS/app/SecureElement" \
  "$OUT_SYS/app/RcsService" \
  "$OUT_SYS/priv-app/ONS" \
  "$OUT_SYS/app/Stk" \
  "$OUT_SYS/priv-app/MmsService" \
  "$OUT_SYS/app/Traceur" \
  "$OUT_SYS/product/app/messaging" \
  "$OUT_SYS/product/priv-app/Dialer" \
  "$OUT_SYS/product/priv-app/Contacts" \
  "$OUT_SYS/product/app/DeskClock" \
  "$OUT_SYS/system_ext/priv-app/Camera2" \
  "$OUT_SYS/system_ext/priv-app/Gallery2" \
  "$OUT_SYS/etc/permissions/android.hardware.bluetooth.xml" \
  "$OUT_SYS/etc/permissions/android.hardware.bluetooth_le.xml" \
  "$OUT_SYS/etc/permissions/android.software.secure_lock_screen.xml" \
  "$OUT_SYS/etc/permissions/android.software.controls.xml" \
  "$OUT_SYS/etc/init/android.hardware.biometrics.fingerprint@2.1-service.oppo.rc" \
  "$OUT_SYS/etc/init/android.hardware.biometrics.fingerprint@2.1-service.oplus.rc" \
  "$OUT_SYS/etc/init/oplus-alert-slider.rc" \
  "$OUT_SYS/etc/init/mtk-sms-fwk-ready.rc" \
  "$OUT_SYS/etc/init/vr_hwc.rc" \
  "$OUT_SYS/etc/init/huawei-charger.rc" \
  "$OUT_SYS/bin/oplus-alert-slider" \
  "$OUT_SYS/bin/mtk-sms-fwk-ready" \
  "$OUT_SYS/bin/vr_hwc" \
  "$OUT_SYS/bin/xiaomi-motor" \
  "$OUT_SYS/bin/oneplus-motor" \
  "$OUT_SYS/bin/asus-motor" \
  "$OUT_SYS/bin/huawei-charger" \
  "$OUT_SYS/bin/hw/android.hardware.biometrics.fingerprint@2.1-service.oppo.compat" \
  "$OUT_SYS/bin/hw/android.hardware.biometrics.fingerprint@2.1-service.oplus.compat" \
  "$OUT_SYS/etc/vintf/manifest/manifest_vr_hwc.xml" \
  "$OUT_SYS/etc/charger" \
  "$OUT_SYS/product/build.prop" \
  "$OUT_SYS/build.prop" \
  "$OUT_SYS/etc/prop.default" \
  "$OUT_PROD/obj/PACKAGING/systemimage_intermediates" \
  "$OUT_PROD/system.img"

cd "$SRC"
export USE_CCACHE="${USE_CCACHE:-1}"
export CCACHE_EXEC="${CCACHE_EXEC:-/usr/bin/ccache}"
export WITHOUT_CHECK_API=true
export WITH_SU="$ENABLE_SU"
export BUILD_USERNAME="${BUILD_USERNAME:-ro01}"
export BUILD_HOSTNAME="${BUILD_HOSTNAME:-ro01-builder}"
export LC_ALL=C

echo "=== [3/5] Running make -j${JOBS} systemimage validatekeymaps (${LUNCH_TARGET}) ===" | tee -a "$LOG"
set +u
source build/envsetup.sh
lunch "$LUNCH_TARGET"
set -u

START_TS=$(date +%s)
set +e
make -j"$JOBS" systemimage validatekeymaps 2>&1 | tee -a "$LOG"
RC=${PIPESTATUS[0]}
set -e
END_TS=$(date +%s)
echo "Build finished rc=$RC elapsed=$((END_TS - START_TS))s" | tee -a "$LOG"
[ "$RC" -eq 0 ] || exit "$RC"

echo "=== [4/5] Validating source and installed IR keylayouts via validatekeymaps ===" | tee -a "$LOG"
"$SRC/out/host/linux-x86/bin/validatekeymaps" "$SRC"/device/phh/treble/ro01_keylayouts/*.kl | tee -a "$LOG"
"$SRC/out/host/linux-x86/bin/validatekeymaps" \
  "$OUT_SYS/usr/keylayout/sunxi-ir.kl" \
  "$OUT_SYS/usr/keylayout/sunxi-ir-uinput.kl" \
  "$OUT_SYS/usr/keylayout/virtual-remote.kl" \
  "$OUT_SYS/usr/keylayout/customer_rc5_ir_04.kl" \
  "$OUT_SYS"/usr/keylayout/customer_ir_*.kl | tee -a "$LOG"

echo "=== [5/5] Staging raw ext4 system image ===" | tee -a "$LOG"
BUILT_IMG="$OUT_PROD/system.img"
if file "$BUILT_IMG" | grep -qi "Android sparse image"; then
  "$SIMG2IMG" "$BUILT_IMG" "$WORK_DIR/raw_compiled_system.img"
else
  cp -f "$BUILT_IMG" "$WORK_DIR/raw_compiled_system.img"
fi
ls -lh "$WORK_DIR/raw_compiled_system.img" | tee -a "$LOG"
echo "BUILD_LINEAGEOS_ATV_DONE" | tee -a "$LOG"
