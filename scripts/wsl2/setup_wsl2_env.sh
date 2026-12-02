#!/usr/bin/env bash
set -euo pipefail

# Host toolchain preparation for Ubuntu 22.04/24.04 (WSL2 or native Linux)
# Installs build/image packages and compiles xboot/xfel + linux-sunxi/sunxi-tools.

SRC_CACHE="${SRC_CACHE:-$HOME/h616_tools_src}"
OUT_BIN_DIR="${OUT_BIN_DIR:-/usr/local/bin}"

mkdir -p "$SRC_CACHE"

echo "=== [1/4] Installing Ubuntu packages ==="
sudo apt-get update
sudo apt-get install -y \
  build-essential git pkg-config cmake ninja-build \
  libusb-1.0-0-dev libfdt-dev zlib1g-dev liblz4-tool \
  android-sdk-libsparse-utils e2fsprogs abootimg \
  python3 python3-pip curl unzip xz-utils \
  device-tree-compiler gcc-aarch64-linux-gnu ccache

echo "=== [2/4] Building xboot/xfel (Allwinner H616 FEL support) ==="
if [ ! -d "$SRC_CACHE/xfel" ]; then
  git clone --depth 1 https://github.com/xboot/xfel.git "$SRC_CACHE/xfel"
fi
make -C "$SRC_CACHE/xfel" -j"$(nproc)"
sudo install -m 0755 "$SRC_CACHE/xfel/xfel" "$OUT_BIN_DIR/xfel"

echo "=== [3/4] Building linux-sunxi/sunxi-tools ==="
if [ ! -d "$SRC_CACHE/sunxi-tools" ]; then
  git clone --depth 1 https://github.com/linux-sunxi/sunxi-tools.git "$SRC_CACHE/sunxi-tools"
fi
make -C "$SRC_CACHE/sunxi-tools" -j"$(nproc)" tools
sudo make -C "$SRC_CACHE/sunxi-tools" install-tools

echo "=== [4/4] Verifying installed CLI tools ==="
for cmd in xfel sunxi-fel fex2bin simg2img img2simg e2fsck resize2fs dtc aarch64-linux-gnu-gcc; do
  if command -v "$cmd" >/dev/null 2>&1; then
    echo "  [OK] $cmd -> $(command -v "$cmd")"
  else
    echo "  [MISSING] $cmd"
  fi
done

for tool in lpmake lpunpack lpdumps; do
  if command -v "$tool" >/dev/null 2>&1; then
    echo "  [OK] $tool -> $(command -v "$tool")"
  else
    echo "  [INFO] $tool not in PATH (available via AOSP build 'out/host/linux-x86/bin' or otatools)"
  fi
done
