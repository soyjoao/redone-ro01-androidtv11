# Flashing, Recovery & Stock Rollback Guide

> [!CAUTION]
> Flashing partitions on a Raw NAND (`nand0`) TV Box without a verified backup can permanently soft-brick or hard-brick your unit if hardware revisions differ. Always create and verify a complete stock dump before writing anything.

---

## 1. Mandatory Pre-Flight Backup (Stock Firmware)

Stock firmware on REDONE RO01 ships with `userdebug` / root ADB access. Dump **all 15 firmware partitions** (excluding `cache` and `UDISK`) with cross-device SHA-256 verification before unlocking/flashing:

```powershell
# PowerShell on Windows (replace IP with your box's LAN address)
.\scripts\host\backup_nand.ps1 -Target 192.168.1.50:5555 -OutDir .\backup
```

Wait until output confirms `15 / 15 OK` in `backup\SHA256SUMS.txt`. Keep `backup\` somewhere safe offline.

Next, extract your stock `vendor.img` (needed during build/repack) and convert stock `super.img` to sparse format for emergency Fastboot rollback:

```bash
# Unpack vendor.img from your stock super.img
python3 scripts/host/unpack_super_lp.py /path/to/backup/super.img ./stock_unpacked

# Keep a sparse copy of stock super.img for Fastboot rollback
img2simg /path/to/backup/super.img /path/to/backup/super_stock_sparse.img
```

---

## 2. Entering Fastboot (`1f3a:1010`)

### Method A — From ADB (Device Booting Normally)
Connect a USB-A-to-USB-A cable (or host OTG port, typically USB-C/OTGA on H616 boards) between PC and TV Box, then:
```bash
adb reboot bootloader
```

### Method B — From Allwinner FEL Mode (`1f3a:efe8`) if Unbootable / No ADB
If the box is in BROM FEL mode (USB ID `1f3a:efe8`, triggered via internal reset/recovery pin or UART/unbootable NAND):
```bash
# Using xboot/xfel compiled via scripts/wsl2/setup_wsl2_env.sh (or Windows xfel.exe):
xfel write32 0x07000118 0x5f
# Trigger H616 watchdog immediate reset into U-Boot Fastboot:
xfel write32 0x030090b4 0x16aa0001
xfel write32 0x030090b8 0x00000001
```
U-Boot reads RTC register `0x07000118 == 0x5f` on reboot and drops straight into Fastboot (`1f3a:1010`).

---

## 3. Windows Host Flashing Tips (Important for H616 USB)

Allwinner U-Boot `2018.05` Fastboot on H616 is sensitive to USB transfer chunking and USB/WSL2 sharing conflicts:

1. **Flash from native host `fastboot`, NOT through WSL2 `usbipd`:** WSL2 USB passthrough frequently disconnects mid-transfer on multi-hundred-MB images (`AdbWriteEndpointSync failed: 121`).
2. **Always pass `-S 16M`:** Sending an unsplit image or huge sparse chunk stalls H616 U-Boot USB buffers.
3. **Shut down WSL2 / background USB monitors while flashing** (`wsl --shutdown` on Windows if you previously attached USB devices).
4. **Minimize bus/power load during flash:** Disconnect HDMI and Ethernet while running `fastboot flash` on USB-powered/sensitive boards if you experience USB resets.
5. **Driver separation:** Use native Android Bootloader / WinUSB (`1f3a:1010`) for `fastboot`; use WinUSB via Zadig on `1f3a:efe8` for `xfel`. Do not mix PhoenixSuit's proprietary `awusb` driver on `1f3a:efe8` when using `xfel`.

---

## 4. Flashing the ROM (`super_sparse.img`)

If you downloaded a prebuilt release archive (`.img.xz`), verify its checksum against `SHA256SUMS.txt` and decompress it first (using `xz -d`, 7-Zip, or Windows `tar -xf`):
```bash
xz -d redone-ro01-los18.1-atv-vanilla-super_sparse.img.xz
```

Verify your device is visible:
```bash
fastboot devices
```

Flash **only `super`** (do not overwrite `boot`, `bootloader`, `env`, or `recovery`):
```bash
fastboot -S 16M flash super redone-ro01-los18.1-atv-vanilla-super_sparse.img
```

### First-Time Migration from Stock Android 10 (or Switching GApps/NoGApps)
Wipe userdata/cache so `/data` initializes cleanly for LineageOS 18.1:
```bash
fastboot -w
# Or:
fastboot erase userdata
fastboot erase cache
fastboot reboot
```

*(Upgrading between matching builds of the same LineageOS 18.1 ROM does not require wiping `userdata` unless changing GApps/signature sets.)*

---

## 5. Rollback to Stock Android 10

At any time, as long as `boot.img`, `bootloader.img`, and `env.img` were left untouched:

```bash
fastboot -S 16M flash super /path/to/backup/super_stock_sparse.img
fastboot -w
fastboot reboot
```

If for any reason `boot.img` or `bootloader.img` was also flashed and needs restoration:
```bash
fastboot flash boot /path/to/backup/boot.img
fastboot flash bootloader /path/to/backup/bootloader.img
fastboot -S 16M flash super /path/to/backup/super_stock_sparse.img
fastboot -w
fastboot reboot
```
