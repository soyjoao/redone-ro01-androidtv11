#!/usr/bin/env bash
set -euo pipefail

# Pack system.img + stock vendor.img + product.img into dynamic super.img, verify with lpunpack,
# mount read-only to assert SELinux contexts / props / keylayouts, and convert to sparse image
# with lossless simg2img round-trip SHA-256 verification.
#
# Required env:
#   AOSP_SRC    - LineageOS 18.1 source root (host tools: validatekeymaps, aapt2)
#   VENDOR_IMG  - Path to stock REDONE RO01 vendor.img (extracted from backup super.img)
# Optional env:
#   WORK_DIR    - Working directory holding system.img and product.img (default: $PWD/work)
#   OUT_DIR     - Destination directory for flashable super_sparse.img (default: $WORK_DIR/out)
#   EXPECTED_VENDOR_SHA - Optional SHA-256 sanity check on vendor.img

SRC="${AOSP_SRC:?Set AOSP_SRC to your LineageOS 18.1 source root}"
VENDOR_IMG="${VENDOR_IMG:?Set VENDOR_IMG to stock vendor.img}"
WORK_DIR="${WORK_DIR:-$PWD/work}"
OUT_DIR="${OUT_DIR:-$WORK_DIR/out}"

SYS_IMG="$WORK_DIR/system.img"
PROD_IMG="$WORK_DIR/product.img"
RAW_SUPER="$WORK_DIR/super_raw.img"
ROUNDTRIP_RAW="$WORK_DIR/roundtrip_super_raw.img"
SPARSE_SUPER="$OUT_DIR/super_sparse.img"
LPDUMPS_TXT="$OUT_DIR/lpdump_super.txt"
SHASUMS_TXT="$OUT_DIR/SHA256SUMS.txt"

LPMAKE="${LPMAKE:-$(command -v lpmake || echo "$SRC/out/host/linux-x86/bin/lpmake")}"
LPUNPACK="${LPUNPACK:-$(command -v lpunpack || echo "$SRC/out/host/linux-x86/bin/lpunpack")}"
LPDUMPS="${LPDUMPS:-$(command -v lpdumps || echo "$SRC/out/host/linux-x86/bin/lpdumps")}"
IMG2SIMG="${IMG2SIMG:-$(command -v img2simg || echo "$SRC/out/host/linux-x86/bin/img2simg")}"
SIMG2IMG="${SIMG2IMG:-$(command -v simg2img || echo "$SRC/out/host/linux-x86/bin/simg2img")}"

[ -f "$SYS_IMG" ] || { echo "FATAL: Missing $SYS_IMG"; exit 1; }
[ -f "$PROD_IMG" ] || { echo "FATAL: Missing $PROD_IMG"; exit 1; }
[ -f "$VENDOR_IMG" ] || { echo "FATAL: Missing $VENDOR_IMG"; exit 1; }

mkdir -p "$OUT_DIR" "$WORK_DIR/unpacked" "$WORK_DIR/v_sys" "$WORK_DIR/v_prod"
cleanup() {
  umount "$WORK_DIR/v_prod" 2>/dev/null || true
  umount "$WORK_DIR/v_sys" 2>/dev/null || true
}
trap cleanup EXIT
cleanup

echo "=== [1/6] Running read-only e2fsck -fn & SHA-256 ==="
e2fsck -fn "$SYS_IMG"
e2fsck -fn "$PROD_IMG"
SYS_SZ=$(stat -c %s "$SYS_IMG")
VEND_SZ=$(stat -c %s "$VENDOR_IMG")
PROD_SZ=$(stat -c %s "$PROD_IMG")

SYS_SHA=$(sha256sum "$SYS_IMG" | awk '{print $1}')
VEND_SHA=$(sha256sum "$VENDOR_IMG" | awk '{print $1}')
PROD_SHA=$(sha256sum "$PROD_IMG" | awk '{print $1}')

if [ -n "${EXPECTED_VENDOR_SHA:-}" ] && [ "$VEND_SHA" != "$EXPECTED_VENDOR_SHA" ]; then
  echo "FATAL: vendor.img SHA-256 mismatch: got=$VEND_SHA expected=$EXPECTED_VENDOR_SHA"
  exit 1
fi

echo "=== [2/6] Packing raw 2 GiB super image via lpmake ==="
rm -f "$RAW_SUPER"
"$LPMAKE" \
  --metadata-size=65536 \
  --super-name=super \
  --metadata-slots=2 \
  --device=super:2147483648:1048576:0 \
  --group=sb:2139095040 \
  --partition=system:readonly:"$SYS_SZ":sb \
  --partition=vendor:readonly:"$VEND_SZ":sb \
  --partition=product:readonly:"$PROD_SZ":sb \
  --image=system="$SYS_IMG" \
  --image=vendor="$VENDOR_IMG" \
  --image=product="$PROD_IMG" \
  --output="$RAW_SUPER"

RAW_SHA=$(sha256sum "$RAW_SUPER" | awk '{print $1}')
"$LPDUMPS" "$RAW_SUPER" > "$LPDUMPS_TXT"
cat "$LPDUMPS_TXT"

echo "=== [3/6] Round-trip unpacking via lpunpack & verifying partition hashes ==="
rm -rf "$WORK_DIR/unpacked"/*
"$LPUNPACK" "$RAW_SUPER" "$WORK_DIR/unpacked"

[ "$(sha256sum "$WORK_DIR/unpacked/system.img" | awk '{print $1}')" = "$SYS_SHA" ] || { echo "FATAL: system unpack mismatch"; exit 1; }
[ "$(sha256sum "$WORK_DIR/unpacked/vendor.img" | awk '{print $1}')" = "$VEND_SHA" ] || { echo "FATAL: vendor unpack mismatch"; exit 1; }
[ "$(sha256sum "$WORK_DIR/unpacked/product.img" | awk '{print $1}')" = "$PROD_SHA" ] || { echo "FATAL: product unpack mismatch"; exit 1; }
e2fsck -fn "$WORK_DIR/unpacked/system.img"
e2fsck -fn "$WORK_DIR/unpacked/product.img"
echo "Unpacked partition checksums bit-exact OK!"

echo "=== [4/6] Mounting unpacked images read-only and running structural assertions ==="
mount -o ro,loop "$WORK_DIR/unpacked/system.img" "$WORK_DIR/v_sys"
mount -o ro,loop "$WORK_DIR/unpacked/product.img" "$WORK_DIR/v_prod"

export SRC WORK_DIR
python3 - <<'PY'
import os
import subprocess
from pathlib import Path

src_root = Path(os.environ["SRC"])
work = Path(os.environ["WORK_DIR"])
v_sys = work / "v_sys"
v_prod = work / "v_prod"
validatekeymaps = str(src_root / "out/host/linux-x86/bin/validatekeymaps")

def check_ctx(path: Path, expected_ctx: str = "u:object_r:system_file:s0"):
    assert path.exists() or path.is_symlink(), f"MISSING: {path}"
    val = os.getxattr(str(path), "security.selinux", follow_symlinks=False)
    exp = (expected_ctx + "\x00").encode("ascii")
    assert val == exp, f"XATTR MISMATCH on {path}: got {val!r}, expected {exp!r}"

assert v_sys.joinpath("product").is_dir() and list(v_sys.joinpath("product").iterdir()) == []
assert os.readlink(v_sys / "system/product") == "/product"
assert b"Mounted /product from " in (v_sys / "system/bin/init").read_bytes()

for rel in [
    "system/bin/ro01_ir_daemon",
    "system/etc/init/ro01_ir.rc",
    "system/etc/init/ro01_hw.rc",
    "system/etc/init/appsdisable.rc",
    "system/bin/appsdisable",
    "system/usr/keylayout/ro01-ir-remote.kl",
    "system/usr/keylayout/Generic.kl",
    "system/system_ext/priv-app/TwoPanelSettingsOverlay/TwoPanelSettingsOverlay.apk",
    "system/system_ext/priv-app/LineageSetupWizard/LineageSetupWizard.apk",
]:
    check_ctx(v_sys / rel)
if os.environ.get("ENABLE_BT_RTL8723BU", "false").lower() == "true":
    check_ctx(v_sys / "system/etc/init/rtk_btusb.rc")

assert "key 28    DPAD_CENTER" in (v_sys / "system/usr/keylayout/Generic.kl").read_text()
subprocess.check_call([validatekeymaps, str(v_sys / "system/usr/keylayout/Generic.kl"), str(v_sys / "system/usr/keylayout/ro01-ir-remote.kl")])

seen = {}
dups = []
for line in (v_prod / "build.prop").read_text(encoding="utf-8").splitlines():
    s = line.strip()
    if not s or s.startswith("#") or "=" not in s:
        continue
    k, v = s.split("=", 1)
    if k in seen:
        dups.append(k)
    seen[k] = v
assert not dups, f"Duplicate keys in /product/build.prop: {dups}"
assert seen.get("ro.lmk.thrashing_limit") == "30"
assert seen.get("ro.sys.fw.bg_apps_limit") == "8"
print("All structural, SELinux xattr, keymap, and property checks passed!")
PY

cleanup

echo "=== [5/6] Converting to Android sparse image + lossless round-trip verification ==="
rm -f "$SPARSE_SUPER" "$ROUNDTRIP_RAW"
"$IMG2SIMG" "$RAW_SUPER" "$SPARSE_SUPER"
"$SIMG2IMG" "$SPARSE_SUPER" "$ROUNDTRIP_RAW"
RT_SHA=$(sha256sum "$ROUNDTRIP_RAW" | awk '{print $1}')
[ "$RT_SHA" = "$RAW_SHA" ] || { echo "FATAL: simg2img lossless round-trip mismatch!"; exit 1; }
rm -f "$ROUNDTRIP_RAW"
echo "Sparse round-trip lossless verified OK ($RT_SHA)"

echo "=== [6/6] Writing SHA256SUMS.txt ==="
(cd "$OUT_DIR" && sha256sum super_sparse.img lpdump_super.txt > "$SHASUMS_TXT")
cat "$SHASUMS_TXT"
ls -lh "$OUT_DIR"
echo "PACK_AND_VERIFY_SUPER_SUCCESS"
