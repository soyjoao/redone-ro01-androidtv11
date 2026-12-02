#!/usr/bin/env python3
"""
Offline Android super.img (liblp dynamic partitions) unpacker for Windows/Linux.
Reads primary LpMetadataGeometry + LpMetadataHeader and extracts each logical
partition (e.g. system, vendor, product) along with lp_metadata.json.
"""

import argparse
import json
import struct
import sys
from pathlib import Path

LP_PARTITION_RESERVED_BYTES = 4096
LP_METADATA_GEOMETRY_MAGIC = 0x616C4467
LP_METADATA_HEADER_MAGIC = 0x414C5030
LP_TARGET_TYPE_LINEAR = 0
LP_TARGET_TYPE_ZERO = 1
SECTOR_SIZE = 512


def unpack_super(super_path: Path, out_dir: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    with super_path.open("rb") as f:
        f.seek(LP_PARTITION_RESERVED_BYTES)
        geom_raw = f.read(52)
        magic, _struct_size, _geom_cksum, meta_max_size, meta_slots, logical_blk_sz = struct.unpack("<II32sIII", geom_raw)
        if magic != LP_METADATA_GEOMETRY_MAGIC:
            raise ValueError(f"Invalid LpMetadataGeometry magic: {hex(magic)}")

        meta_offset = LP_PARTITION_RESERVED_BYTES + 2 * 4096
        f.seek(meta_offset)
        hdr_raw = f.read(128)
        (
            h_magic,
            major_v,
            minor_v,
            header_size,
            _hdr_cksum,
            tables_size,
            _tbl_cksum,
            part_off, part_num, part_esz,
            ext_off, ext_num, ext_esz,
            grp_off, grp_num, grp_esz,
            bdev_off, bdev_num, bdev_esz,
        ) = struct.unpack("<IHHI32sI32s12I", hdr_raw)

        if h_magic != LP_METADATA_HEADER_MAGIC:
            raise ValueError(f"Invalid LpMetadataHeader magic: {hex(h_magic)}")

        tables_start = meta_offset + header_size
        f.seek(tables_start)
        tables = f.read(tables_size)

        groups = []
        for i in range(grp_num):
            off = grp_off + i * grp_esz
            g_name_raw, g_flags, g_max_sz = struct.unpack_from("<36sIQ", tables, off)
            groups.append({
                "name": g_name_raw.split(b"\x00", 1)[0].decode("ascii", errors="replace"),
                "flags": g_flags,
                "maximum_size": g_max_sz,
            })

        block_devices = []
        for i in range(bdev_num):
            off = bdev_off + i * bdev_esz
            first_sec, align, align_off, size, pname_raw, b_flags = struct.unpack_from("<QIIQ36sI", tables, off)
            block_devices.append({
                "partition_name": pname_raw.split(b"\x00", 1)[0].decode("ascii", errors="replace"),
                "first_logical_sector": first_sec,
                "alignment": align,
                "alignment_offset": align_off,
                "size": size,
                "flags": b_flags,
            })

        extents = []
        for i in range(ext_num):
            off = ext_off + i * ext_esz
            num_sec, tgt_type, tgt_data, tgt_src = struct.unpack_from("<QIQI", tables, off)
            extents.append({
                "num_sectors": num_sec,
                "target_type": tgt_type,
                "target_data": tgt_data,
                "target_source": tgt_src,
            })

        partitions = []
        for i in range(part_num):
            off = part_off + i * part_esz
            pname_raw, p_attr, first_ext, num_ext, grp_idx = struct.unpack_from("<36sIIII", tables, off)
            pname = pname_raw.split(b"\x00", 1)[0].decode("ascii", errors="replace")
            p_extents = extents[first_ext : first_ext + num_ext]
            total_bytes = sum(e["num_sectors"] * SECTOR_SIZE for e in p_extents)

            part_img = out_dir / f"{pname}.img"
            with part_img.open("wb") as out_f:
                for ext in p_extents:
                    rem = ext["num_sectors"] * SECTOR_SIZE
                    if ext["target_type"] == LP_TARGET_TYPE_LINEAR:
                        f.seek(ext["target_data"] * SECTOR_SIZE)
                        while rem > 0:
                            chunk = f.read(min(rem, 4 * 1024 * 1024))
                            if not chunk:
                                raise EOFError(f"Unexpected EOF while extracting {pname}")
                            out_f.write(chunk)
                            rem -= len(chunk)
                    elif ext["target_type"] == LP_TARGET_TYPE_ZERO:
                        zero_buf = b"\x00" * (1024 * 1024)
                        while rem > 0:
                            n = min(rem, len(zero_buf))
                            out_f.write(zero_buf[:n])
                            rem -= n
                    else:
                        raise ValueError(f"Unknown extent target_type: {ext['target_type']}")

            partitions.append({
                "name": pname,
                "attributes": p_attr,
                "group": groups[grp_idx]["name"] if grp_idx < len(groups) else grp_idx,
                "size_bytes": total_bytes,
                "extents": p_extents,
                "output_file": part_img.name,
            })
            print(f"[OK] Extracted logical partition '{pname}' -> {part_img} ({total_bytes} bytes)")

        meta_dump = {
            "source_super": super_path.name,
            "geometry": {
                "metadata_max_size": meta_max_size,
                "metadata_slot_count": meta_slots,
                "logical_block_size": logical_blk_sz,
            },
            "header_version": f"{major_v}.{minor_v}",
            "groups": groups,
            "block_devices": block_devices,
            "partitions": partitions,
        }
        (out_dir / "lp_metadata.json").write_text(json.dumps(meta_dump, indent=2) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Unpack raw Android super.img (liblp) offline")
    parser.add_argument("super_img", type=Path, help="Path to raw super.img")
    parser.add_argument("outdir", type=Path, help="Destination directory")
    args = parser.parse_args()
    unpack_super(args.super_img, args.outdir)
    return 0


if __name__ == "__main__":
    sys.exit(main())
