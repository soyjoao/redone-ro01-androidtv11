#!/usr/bin/env python3
"""
Offline Android Boot/Recovery Image unpacker (headers v0, v1, v2) for Windows/Linux.
Extracts kernel, ramdisk, dtb/dtbo, writes header_info.json, and unpacks newc CPIO
ramdisks safely without requiring root or special POSIX device-node privileges.
"""

import argparse
import gzip
import json
import struct
import sys
from pathlib import Path

BOOT_MAGIC = b"ANDROID!"


def unpack_cpio_newc(cpio_bytes: bytes, out_dir: Path, manifest_path: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    pos = 0
    total = len(cpio_bytes)
    manifest_lines = []

    while pos + 110 <= total:
        magic = cpio_bytes[pos : pos + 6]
        if magic not in (b"070701", b"070702"):
            raise ValueError(f"Invalid CPIO magic at offset {pos}: {magic!r}")

        hdr = cpio_bytes[pos : pos + 110].decode("ascii")
        fields = [int(hdr[6 + i * 8 : 6 + (i + 1) * 8], 16) for i in range(13)]
        _ino, mode, uid, gid, _nlink, _mtime, filesize, _dmaj, _dmin, rdevmajor, rdevminor, namesize, _chk = fields

        name_start = pos + 110
        name_end = name_start + namesize
        raw_name = cpio_bytes[name_start:name_end].rstrip(b"\x00").decode("utf-8", errors="replace")

        data_start = (name_end + 3) & ~3
        data_end = data_start + filesize
        next_pos = (data_end + 3) & ~3

        if raw_name == "TRAILER!!!":
            break

        clean_name = raw_name.lstrip("/")
        ftype = mode & 0o170000
        perm = mode & 0o7777
        file_data = cpio_bytes[data_start:data_end]

        type_label = {
            0o040000: "DIR",
            0o100000: "FILE",
            0o120000: "SYMLINK",
            0o020000: "CHARDEV",
            0o060000: "BLKDEV",
            0o010000: "FIFO",
            0o140000: "SOCK",
        }.get(ftype, f"UNK({oct(ftype)})")

        extra = ""
        if clean_name and clean_name != ".":
            target = (out_dir / clean_name).resolve()
            if not str(target).startswith(str(out_dir.resolve())):
                raise ValueError(f"Path traversal detected in CPIO: {raw_name}")

            if ftype == 0o040000:
                target.mkdir(parents=True, exist_ok=True)
            elif ftype == 0o100000:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(file_data)
            elif ftype == 0o120000:
                link_target = file_data.decode("utf-8", errors="replace")
                extra = f" -> {link_target}"
                target.parent.mkdir(parents=True, exist_ok=True)
                (target.parent / (target.name + ".symlink.txt")).write_text(link_target + "\n", encoding="utf-8")
            else:
                extra = f" dev=({rdevmajor},{rdevminor})"

        manifest_lines.append(
            f"{type_label:8s} mode={perm:04o} uid={uid:4d} gid={gid:4d} size={filesize:9d} {raw_name}{extra}"
        )
        pos = next_pos

    manifest_path.write_text("\n".join(manifest_lines) + "\n", encoding="utf-8")


def decode_os_version(os_version: int) -> dict:
    if os_version == 0:
        return {"android_version": None, "security_patch": None}
    version_bits = os_version >> 11
    patch_bits = os_version & 0x7FF
    major = (version_bits >> 14) & 0x7F
    minor = (version_bits >> 7) & 0x7F
    patch = version_bits & 0x7F
    year = (patch_bits >> 4) + 2000
    month = patch_bits & 0xF
    return {
        "android_version": f"{major}.{minor}.{patch}",
        "security_patch": f"{year:04d}-{month:02d}",
    }


def unpack_boot_image(img_path: Path, out_dir: Path) -> None:
    data = img_path.read_bytes()
    if data[:8] != BOOT_MAGIC:
        raise ValueError(f"{img_path} does not have a valid ANDROID! header")

    (
        _magic,
        kernel_size,
        kernel_addr,
        ramdisk_size,
        ramdisk_addr,
        second_size,
        _second_addr,
        tags_addr,
        page_size,
        header_version,
        os_version,
    ) = struct.unpack_from("<8s10I", data, 0)

    name = data[48:64].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    cmdline = data[64:576].split(b"\x00", 1)[0].decode("ascii", errors="replace")
    img_id = data[576:608].hex()
    extra_cmdline = data[608:1632].split(b"\x00", 1)[0].decode("ascii", errors="replace")

    recovery_dtbo_size = 0
    recovery_dtbo_offset = 0
    header_size = 1632
    dtb_size = 0
    dtb_addr = 0

    if header_version >= 1:
        recovery_dtbo_size, recovery_dtbo_offset, header_size = struct.unpack_from("<IQI", data, 1632)
    if header_version >= 2:
        dtb_size, dtb_addr = struct.unpack_from("<IQ", data, 1648)

    def align_pages(size: int) -> int:
        return (size + page_size - 1) // page_size

    out_dir.mkdir(parents=True, exist_ok=True)

    offset = page_size
    kernel_bytes = data[offset : offset + kernel_size]
    offset += align_pages(kernel_size) * page_size

    ramdisk_bytes = data[offset : offset + ramdisk_size]
    offset += align_pages(ramdisk_size) * page_size

    second_bytes = data[offset : offset + second_size]
    offset += align_pages(second_size) * page_size

    dtbo_bytes = data[offset : offset + recovery_dtbo_size]
    offset += align_pages(recovery_dtbo_size) * page_size

    dtb_bytes = data[offset : offset + dtb_size]

    if kernel_size:
        (out_dir / "kernel").write_bytes(kernel_bytes)
    if ramdisk_size:
        (out_dir / "ramdisk.img").write_bytes(ramdisk_bytes)
    if second_size:
        (out_dir / "second").write_bytes(second_bytes)
    if recovery_dtbo_size:
        (out_dir / "recovery_dtbo").write_bytes(dtbo_bytes)
    if dtb_size:
        (out_dir / "dtb").write_bytes(dtb_bytes)

    ramdisk_format = "none"
    if ramdisk_size:
        if ramdisk_bytes[:2] == b"\x1f\x8b":
            ramdisk_format = "gzip"
            cpio_raw = gzip.decompress(ramdisk_bytes)
            (out_dir / "ramdisk.cpio").write_bytes(cpio_raw)
            unpack_cpio_newc(cpio_raw, out_dir / "ramdisk", out_dir / "ramdisk_manifest.txt")
        elif ramdisk_bytes[:6] in (b"070701", b"070702"):
            ramdisk_format = "raw_cpio"
            unpack_cpio_newc(ramdisk_bytes, out_dir / "ramdisk", out_dir / "ramdisk_manifest.txt")
        else:
            ramdisk_format = f"unknown({ramdisk_bytes[:4].hex()})"

    info = {
        "source_image": img_path.name,
        "header_version": header_version,
        "header_size": header_size,
        "page_size": page_size,
        "board_name": name,
        "cmdline": (cmdline + " " + extra_cmdline).strip(),
        "os_version_raw": hex(os_version),
        **decode_os_version(os_version),
        "kernel_size": kernel_size,
        "kernel_addr": hex(kernel_addr),
        "ramdisk_size": ramdisk_size,
        "ramdisk_addr": hex(ramdisk_addr),
        "ramdisk_format": ramdisk_format,
        "second_size": second_size,
        "tags_addr": hex(tags_addr),
        "recovery_dtbo_size": recovery_dtbo_size,
        "recovery_dtbo_offset": recovery_dtbo_offset,
        "dtb_size": dtb_size,
        "dtb_addr": hex(dtb_addr),
        "id_sha": img_id,
    }
    (out_dir / "header_info.json").write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")
    print(
        f"[OK] Unpacked {img_path.name} -> {out_dir} "
        f"(hv={header_version}, kernel={kernel_size}B, ramdisk={ramdisk_size}B, dtb={dtb_size}B)"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Unpack Android boot/recovery image offline")
    parser.add_argument("image", type=Path, help="Path to boot.img or recovery.img")
    parser.add_argument("outdir", type=Path, help="Destination directory")
    args = parser.parse_args()
    unpack_boot_image(args.image, args.outdir)
    return 0


if __name__ == "__main__":
    sys.exit(main())
