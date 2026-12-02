#!/usr/bin/env bash
set -euo pipefail

# Convert raw compiled LineageOS system image into:
#   1) VNDKLite system.img (flattened APEX + vndk-28/29-arm32 + /firmware/radio + RO01 init hooks)
#   2) Standalone kernel-4.9.170-compatible /product ext4 image (^metadata_csum, ^64bit, ^has_journal, ^flex_bg)
#   3) Optional GApps (pruned MindTheGapps 11 ARM ATV), /adb_keys, custom launcher, and bootanimation
#
# Requires root privileges for loop mounts and SELinux xattr preservation.
#
# Required env:
#   AOSP_SRC   - LineageOS 18.1 source tree (uses out/... host tools validatekeymaps, aapt2, apksigner)
#   VNDK_DIR   - Directory containing vndk-28-arm32/ and vndk-29-arm32/ (from sas-creator/vendor_vndk)
# Optional env:
#   WORK_DIR   - Working directory (default: $PWD/work)
#   REPO_DIR   - Repository root (auto-detected)
#   VENDOR_IMG - Stock vendor.img path to check exact 2,139,095,040 B super 'sb' group headroom
#   ADB_PUBKEY_PATH - Public RSA key file to install at /adb_keys (optional)
#   GAPPS_ZIP  - Path to MindTheGapps-11.0.0-arm-ATV-*.zip (optional)
#   CUSTOM_LAUNCHER_APK - Release APK replacing TVLauncherNoGMS/TVRecommendationsNoGMS (optional)
#   BOOTANIM_ZIP - Custom /system/media/bootanimation.zip (optional)
#   LCD_DENSITY  - Override ro.sf.lcd_density (default: 213)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${REPO_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
SRC="${AOSP_SRC:?Set AOSP_SRC to your LineageOS 18.1 source root}"
VNDK_DIR="${VNDK_DIR:?Set VNDK_DIR to sas-creator/vendor_vndk}"
WORK_DIR="${WORK_DIR:-$PWD/work}"

RAW_SYS="$WORK_DIR/raw_compiled_system.img"
[ -f "$RAW_SYS" ] || { echo "FATAL: Missing $RAW_SYS (run build_lineageos_atv.sh first)"; exit 1; }

SYS_IMG="$WORK_DIR/system.img"
PROD_IMG="$WORK_DIR/product.img"
MNT_SYS="$WORK_DIR/mnt_sys"
MNT_PROD="$WORK_DIR/mnt_prod"

mkdir -p "$MNT_SYS" "$MNT_PROD"
umount "$MNT_PROD" 2>/dev/null || true
umount "$MNT_SYS" 2>/dev/null || true

cleanup() {
  umount "$MNT_PROD" 2>/dev/null || true
  umount "$MNT_SYS" 2>/dev/null || true
}
trap cleanup EXIT

echo "=== [1/6] Preparing writable unshared system image ==="
cp -f "$RAW_SYS" "$SYS_IMG"
e2fsck -fy "$SYS_IMG" || true
resize2fs "$SYS_IMG" 2400M
e2fsck -E unshare_blocks -fy "$SYS_IMG" || true
mount -o loop,rw "$SYS_IMG" "$MNT_SYS"

echo "=== [2/6] Applying VNDKLite (flatten APEX + inject vndk-28/29-arm32 + /firmware/radio) ==="
APEX_DEL=$(find "$MNT_SYS" -type f \( -name '*.apex' -o -name '*.capex' \) | wc -l)
find "$MNT_SYS" -type f \( -name '*.apex' -o -name '*.capex' \) -delete
echo "Deleted $APEX_DEL compressed .apex/.capex archives (keeping flattened APEX directories)"

export REPO_DIR WORK_DIR SRC VNDK_DIR MNT_SYS MNT_PROD
export ADB_PUBKEY_PATH="${ADB_PUBKEY_PATH:-}"
export GAPPS_ZIP="${GAPPS_ZIP:-}"
export CUSTOM_LAUNCHER_APK="${CUSTOM_LAUNCHER_APK:-}"
export BOOTANIM_ZIP="${BOOTANIM_ZIP:-}"
export LCD_DENSITY="${LCD_DENSITY:-213}"
export ENABLE_BT_RTL8723BU="${ENABLE_BT_RTL8723BU:-false}"
export ENABLE_ADB_TCP="${ENABLE_ADB_TCP:-false}"

python3 - <<'PY'
import os
import shutil
from pathlib import Path

mnt_sys = Path(os.environ["MNT_SYS"])
vndk_root = Path(os.environ["VNDK_DIR"])

def set_ctx(path: Path, ctx: str):
    os.setxattr(str(path), "security.selinux", (ctx + "\x00").encode("ascii"), follow_symlinks=False)

for vndk in ("28", "29"):
    src_dir = vndk_root / f"vndk-{vndk}-arm32"
    apex_dir = mnt_sys / f"system/system_ext/apex/com.android.vndk.v{vndk}"
    dst_lib = apex_dir / "lib"
    dst_etc = apex_dir / "etc"
    if not src_dir.is_dir() or not dst_lib.is_dir():
        print(f"SKIP vndk {vndk}: src={src_dir.is_dir()} dst={dst_lib.is_dir()}")
        continue
    added = []
    for f in sorted(src_dir.iterdir()):
        if not f.is_file():
            continue
        dst = dst_lib / f.name
        shutil.copyfile(f, dst)
        os.chown(dst, 0, 0)
        os.chmod(dst, 0o644)
        set_ctx(dst, "u:object_r:system_lib_file:s0")
        added.append(f.name)

    core_txt = dst_etc / f"vndkcore.libraries.{vndk}.txt"
    existing = [line.strip() for line in core_txt.read_text().splitlines() if line.strip()]
    merged = sorted(set(existing + added))
    core_txt.write_text("\n".join(merged) + "\n")
    os.chown(core_txt, 0, 0)
    os.chmod(core_txt, 0o644)
    set_ctx(core_txt, "u:object_r:system_file:s0")

    priv_txt = dst_etc / f"vndkprivate.libraries.{vndk}.txt"
    priv_lines = [line for line in priv_txt.read_text().splitlines() if "libgui.so" not in line and "libft2.so" not in line]
    priv_txt.write_text("\n".join(priv_lines) + "\n")
    os.chown(priv_txt, 0, 0)
    os.chmod(priv_txt, 0o644)
    set_ctx(priv_txt, "u:object_r:system_file:s0")
    print(f"VNDKLITE v{vndk}-arm32: injected {len(added)} libs")

for rel in ("firmware", "firmware/radio"):
    d = mnt_sys / rel
    d.mkdir(parents=True, exist_ok=True)
    os.chown(d, 0, 0)
    os.chmod(d, 0o755)
    set_ctx(d, "u:object_r:firmware_file:s0")
print("Created /firmware/radio with firmware_file context")
PY

echo "=== [3/6] Splitting /product into standalone kernel-4.9.170-compatible ext4 (^flex_bg) ==="
PROD_DU_MB=$(du -sm "$MNT_SYS/system/product" | awk '{print $1}')
EXTRA_PROD_MB=64
if [ -n "$GAPPS_ZIP" ]; then
  EXTRA_PROD_MB=220
fi
PROD_ALLOC_MB=$((PROD_DU_MB + EXTRA_PROD_MB))
echo "Measured /system/product: ${PROD_DU_MB} MiB -> allocating ${PROD_ALLOC_MB} MiB ext4 (^metadata_csum,^64bit,^has_journal,^flex_bg)"

rm -f "$PROD_IMG"
truncate -s "${PROD_ALLOC_MB}M" "$PROD_IMG"
mke2fs -t ext4 -b 4096 -I 256 \
  -O ext_attr,resize_inode,dir_index,filetype,extent,sparse_super,large_file,huge_file,uninit_bg,dir_nlink,extra_isize,^has_journal,^metadata_csum,^64bit,^flex_bg \
  -L product "$PROD_IMG"

mount -o loop,rw "$PROD_IMG" "$MNT_PROD"
cp -a --preserve=all "$MNT_SYS/system/product/." "$MNT_PROD/"
chmod 0644 "$MNT_PROD/build.prop"

rm -rf "$MNT_SYS/system/product" "$MNT_SYS/product"
mkdir -p "$MNT_SYS/product"
chmod 0755 "$MNT_SYS/product"
chown 0:0 "$MNT_SYS/product"
ln -s /product "$MNT_SYS/system/product"

echo "=== [4/6] Injecting RO01 init scripts, keylayouts check, props, and optional bundles ==="
python3 - <<'PY'
import os
import shutil
import subprocess
import zipfile
from pathlib import Path

repo_dir = Path(os.environ["REPO_DIR"])
src_root = Path(os.environ["SRC"])
mnt_sys = Path(os.environ["MNT_SYS"])
mnt_prod = Path(os.environ["MNT_PROD"])
lcd_density = os.environ["LCD_DENSITY"]

def set_ctx(path: Path, ctx: str = "u:object_r:system_file:s0"):
    os.setxattr(str(path), "security.selinux", (ctx + "\x00").encode("ascii"), follow_symlinks=False)

def ensure_dir(d: Path):
    parts = []
    cur = d
    while not cur.exists():
        parts.append(cur)
        cur = cur.parent
    for p in reversed(parts):
        p.mkdir(exist_ok=True)
        os.chown(p, 0, 0)
        os.chmod(p, 0o755)
        set_ctx(p, "u:object_r:system_file:s0")

def install_file(src: Path, dst: Path, mode: int = 0o644, uid: int = 0, gid: int = 0, ctx: str = "u:object_r:system_file:s0"):
    ensure_dir(dst.parent)
    shutil.copyfile(src, dst)
    os.chown(dst, uid, gid)
    os.chmod(dst, mode)
    set_ctx(dst, ctx)

def install_bytes(dst: Path, data: bytes, mode: int = 0o644, ctx: str = "u:object_r:system_file:s0"):
    ensure_dir(dst.parent)
    dst.write_bytes(data)
    os.chown(dst, 0, 0)
    os.chmod(dst, mode)
    set_ctx(dst, ctx)

set_ctx(mnt_sys / "product", "u:object_r:system_file:s0")
set_ctx(mnt_sys / "system/product", "u:object_r:system_file:s0")

# Validate the 16 build-installed keylayouts
validatekeymaps = str(src_root / "out/host/linux-x86/bin/validatekeymaps")
kl_paths = sorted(str(p) for p in (mnt_sys / "system/usr/keylayout").glob("customer_*.kl"))
for base_kl in ("sunxi-ir.kl", "sunxi-ir-uinput.kl", "virtual-remote.kl", "Generic.kl"):
    p = mnt_sys / "system/usr/keylayout" / base_kl
    assert p.is_file(), f"Missing keylayout: {p}"
    kl_paths.append(str(p))
subprocess.check_call([validatekeymaps, *kl_paths])
print(f"Validated {len(kl_paths)} keylayouts via validatekeymaps")

# Install init hooks & boot wrapper
init_dir = repo_dir / "device-extras/init"
if os.environ.get("ENABLE_BT_RTL8723BU", "false").lower() == "true":
    install_file(init_dir / "rtk_btusb.rc", mnt_sys / "system/etc/init/rtk_btusb.rc", 0o644)
    print("Installed optional /system/etc/init/rtk_btusb.rc")
install_file(init_dir / "ro01_hw.rc", mnt_sys / "system/etc/init/ro01_hw.rc", 0o644)
install_file(init_dir / "appsdisable.rc", mnt_sys / "system/etc/init/appsdisable.rc", 0o644)
install_file(init_dir / "appsdisable.sh", mnt_sys / "system/bin/appsdisable", 0o755, 0, 2000)
print("Installed /system/etc/init/{ro01_hw,appsdisable}.rc and /system/bin/appsdisable")

# Optional: pre-authorize an ADB public RSA key
pubkey = os.environ.get("ADB_PUBKEY_PATH", "").strip()
if pubkey:
    pub_bytes = Path(pubkey).read_bytes()
    if not pub_bytes.endswith(b"\n"):
        pub_bytes += b"\n"
    adb_dst = mnt_sys / "adb_keys"
    adb_dst.write_bytes(pub_bytes)
    os.chown(adb_dst, 0, 0)
    os.chmod(adb_dst, 0o644)
    set_ctx(adb_dst, "u:object_r:adb_keys_file:s0")
    print(f"Installed /adb_keys from {pubkey}")

# Prune smartphone RRO overlays from /product/overlay/
prod_ovl = mnt_prod / "overlay"
PRUNE_PREFIXES = (
    "IconPack",
    "IconShape",
    "AccentColor",
    "DisplayCutoutEmulation",
    "NavigationBarMode",
    "treble-overlay-",
)
if prod_ovl.is_dir():
    pruned = 0
    for entry in sorted(prod_ovl.iterdir()):
        if entry.name.startswith(PRUNE_PREFIXES):
            if entry.is_dir():
                shutil.rmtree(entry)
            else:
                entry.unlink()
            pruned += 1
    print(f"Pruned {pruned} smartphone RRO overlays from /product/overlay/")

# Apply extra LMKD props + ro.sf.lcd_density cleanly without duplicate keys
extras_file = repo_dir / "configs/product_build_prop_extras.prop"
extra_kv = []
for line in extras_file.read_text(encoding="utf-8").splitlines():
    s = line.strip()
    if s and not s.startswith("#") and "=" in s:
        extra_kv.append(tuple(s.split("=", 1)))

def update_prop_file(path: Path, updates: dict[str, str]):
    lines = path.read_text(encoding="utf-8").splitlines()
    seen = set()
    out_lines = []
    for line in lines:
        s = line.strip()
        if s and not s.startswith("#") and "=" in s:
            k, _ = s.split("=", 1)
            if k in updates:
                if k not in seen:
                    out_lines.append(f"{k}={updates[k]}")
                    seen.add(k)
                continue
        out_lines.append(line)
    for k, v in updates.items():
        if k not in seen:
            out_lines.append(f"{k}={v}")
    path.write_text("\n".join(out_lines) + "\n", encoding="utf-8")
    os.chown(path, 0, 0)
    os.chmod(path, 0o644)
    set_ctx(path, "u:object_r:system_file:s0")

prod_updates = {k: v for k, v in extra_kv}
prod_updates["ro.sf.lcd_density"] = lcd_density
update_prop_file(mnt_prod / "build.prop", prod_updates)

def_updates = {
    "ro.sf.lcd_density": lcd_density,
    "ro.build.characteristics": "tv",
    "ro.config.per_app_memcg": "false",
}
if os.environ.get("ENABLE_ADB_TCP", "false").lower() == "true":
    def_updates["persist.adb.tcp.port"] = "5555"
for k, v in extra_kv:
    def_updates[k] = v
update_prop_file(mnt_sys / "system/etc/prop.default", def_updates)
update_prop_file(mnt_sys / "system/build.prop", {"ro.sf.lcd_density": lcd_density})
print(f"Updated /product/build.prop, /system/etc/prop.default, /system/build.prop (density={lcd_density})")

# Optional: inject minimal pruned MindTheGapps 11 ARM ATV
gapps_zip = os.environ.get("GAPPS_ZIP", "").strip()
if gapps_zip:
    gz = Path(gapps_zip)
    assert gz.is_file(), f"Missing GAPPS_ZIP: {gz}"
    product_files = [
        "system/product/priv-app/PrebuiltGmsCorePano/PrebuiltGmsCorePano.apk",
        "system/product/priv-app/Tubesky/Tubesky.apk",
        "system/product/priv-app/SssAuthbridgePrebuilt/SssAuthbridgePrebuilt.apk",
        "system/product/etc/permissions/privapp-permissions-google-p.xml",
        "system/product/etc/permissions/privapp-permissions-atv-product.xml",
        "system/product/etc/sysconfig/google.xml",
        "system/product/etc/sysconfig/google_atv.xml",
        "system/product/etc/sysconfig/google-hiddenapi-package-whitelist.xml",
    ]
    system_ext_files = [
        "system/system_ext/priv-app/GoogleServicesFramework/GoogleServicesFramework.apk",
        "system/system_ext/priv-app/GoogleFeedback/GoogleFeedback.apk",
        "system/system_ext/etc/permissions/privapp-permissions-google-se.xml",
    ]
    with zipfile.ZipFile(gz) as z:
        for rel in product_files:
            sub = rel[len("system/product/"):]
            install_bytes(mnt_prod / sub, z.read(rel), 0o644)
        for rel in system_ext_files:
            sub = rel[len("system/"):]
            install_bytes(mnt_sys / "system" / sub, z.read(rel), 0o644)
    print("Injected minimal pruned MindTheGapps 11 ARM ATV (5 APKs + 6 XMLs)")

# Optional: install custom bootanimation.zip
bootanim = os.environ.get("BOOTANIM_ZIP", "").strip()
if bootanim:
    ba = Path(bootanim)
    assert ba.is_file(), f"Missing BOOTANIM_ZIP: {ba}"
    install_file(ba, mnt_sys / "system/media/bootanimation.zip", 0o644)
    print(f"Installed custom bootanimation.zip from {ba}")

# Optional: replace stock TVLauncherNoGMS/TVRecommendationsNoGMS with a verified release APK
custom_launcher = os.environ.get("CUSTOM_LAUNCHER_APK", "").strip()
if custom_launcher:
    clk = Path(custom_launcher)
    assert clk.is_file(), f"Missing CUSTOM_LAUNCHER_APK: {clk}"
    aapt2 = str(src_root / "out/soong/host/linux-x86/bin/aapt2")
    apksigner = str(src_root / "out/soong/host/linux-x86/bin/apksigner")
    badging = subprocess.check_output([aapt2, "dump", "badging", str(clk)], text=True)
    assert "application-debuggable" not in badging, "Refusing debuggable custom launcher APK!"
    subprocess.check_call([apksigner, "verify", "--verbose", str(clk)], stdout=subprocess.DEVNULL)
    for old_app in ("TVLauncherNoGMS", "TVRecommendationsNoGMS"):
        p = mnt_sys / "system/priv-app" / old_app
        if p.is_dir():
            shutil.rmtree(p)
    install_file(clk, mnt_sys / "system/priv-app/CustomTvLauncher/CustomTvLauncher.apk", 0o644)
    print(f"Replaced stock TVLauncherNoGMS with {clk.name}")
PY

echo "=== [5/6] Unmounting, minimizing ext4 images, and running e2fsck ==="
sync
umount "$MNT_PROD"
umount "$MNT_SYS"

e2fsck -fy "$PROD_IMG" || true
resize2fs -M "$PROD_IMG"
e2fsck -fy "$PROD_IMG"

e2fsck -fy "$SYS_IMG" || true
resize2fs -M "$SYS_IMG"
e2fsck -fy "$SYS_IMG"

echo "=== [6/6] Verifying kernel 4.9.170 ext4 features and super partition budget ==="
for img in "$SYS_IMG" "$PROD_IMG"; do
  FEATS=$(tune2fs -l "$img" | grep "Filesystem features:")
  for bad in metadata_csum 64bit has_journal; do
    if echo "$FEATS" | grep -qw "$bad"; then
      echo "FATAL: $img contains forbidden kernel-4.9 ext4 feature: $bad"
      exit 1
    fi
  done
done
if tune2fs -l "$PROD_IMG" | grep "Filesystem features:" | grep -qw "flex_bg"; then
  echo "FATAL: $PROD_IMG contains flex_bg (unsupported by kernel 4.9.170 on dm-2)!"
  exit 1
fi

SYS_SZ=$(stat -c %s "$SYS_IMG")
PROD_SZ=$(stat -c %s "$PROD_IMG")
echo "system.img  = $SYS_SZ bytes ($((SYS_SZ / 1048576)) MiB)"
echo "product.img = $PROD_SZ bytes ($((PROD_SZ / 1048576)) MiB)"

if [ -n "${VENDOR_IMG:-}" ] && [ -f "${VENDOR_IMG:-}" ]; then
  VEND_SZ=$(stat -c %s "$VENDOR_IMG")
  TOTAL_SZ=$((SYS_SZ + VEND_SZ + PROD_SZ))
  BUDGET=2139095040
  echo "vendor.img  = $VEND_SZ bytes ($((VEND_SZ / 1048576)) MiB)"
  echo "TOTAL       = $TOTAL_SZ / $BUDGET bytes (headroom=$(( (BUDGET - TOTAL_SZ) / 1048576 )) MiB)"
  [ "$TOTAL_SZ" -le "$BUDGET" ] || { echo "FATAL: Exceeds super 'sb' group budget!"; exit 1; }
fi

echo "BUILD_VNDKLITE_AND_IMAGES_OK"
