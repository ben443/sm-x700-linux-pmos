#!/usr/bin/env python3
"""Extract the ramdisk from an Android boot image (header v0-v4).

Works on both regular boot.img files and raw block devices (e.g.
/dev/disk/by-partlabel/boot on the tablet), with no external dependencies.
"""
import argparse
import hashlib
import pathlib
import struct
import sys

BOOT_MAGIC = b"ANDROID!"
BOOT_V3_PAGE_SIZE = 4096


def align_up(value: int, page_size: int) -> int:
    return ((value + page_size - 1) // page_size) * page_size


def extract_ramdisk(boot_img: pathlib.Path, out_path: pathlib.Path) -> tuple[int, int, str]:
    with boot_img.open("rb") as f:
        hdr = f.read(64)
        if len(hdr) < 44 or hdr[:8] != BOOT_MAGIC:
            raise ValueError(f"{boot_img}: not an Android boot image (missing ANDROID! magic)")

        header_version = struct.unpack_from("<I", hdr, 40)[0]
        if header_version in (3, 4):
            kernel_size, ramdisk_size, _os_ver, header_size = struct.unpack_from("<4I", hdr, 8)
            page_size = BOOT_V3_PAGE_SIZE
            header_bytes = align_up(max(header_size, 1), page_size)
        elif header_version in (0, 1, 2):
            kernel_size = struct.unpack_from("<I", hdr, 8)[0]
            ramdisk_size = struct.unpack_from("<I", hdr, 16)[0]
            page_size = struct.unpack_from("<I", hdr, 36)[0]
            if page_size == 0 or (page_size & (page_size - 1)) != 0:
                raise ValueError(f"{boot_img}: invalid page_size {page_size}")
            header_bytes = page_size
        else:
            raise ValueError(f"{boot_img}: unsupported Android boot header version {header_version}")

        if ramdisk_size == 0:
            raise ValueError(f"{boot_img}: boot image contains no ramdisk (ramdisk_size=0)")

        ramdisk_offset = header_bytes + align_up(kernel_size, page_size)
        f.seek(ramdisk_offset)
        ramdisk = f.read(ramdisk_size)
        if len(ramdisk) != ramdisk_size:
            raise ValueError(
                f"{boot_img}: truncated ramdisk (expected {ramdisk_size} bytes at "
                f"{ramdisk_offset:#x}, got {len(ramdisk)})"
            )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_suffix(out_path.suffix + ".tmp")
    tmp_path.write_bytes(ramdisk)
    tmp_path.replace(out_path)
    digest = hashlib.sha256(ramdisk).hexdigest()
    return header_version, ramdisk_size, digest


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("boot_img", type=pathlib.Path, help="Input boot.img file or block device")
    parser.add_argument("out", type=pathlib.Path, help="Output ramdisk path")
    args = parser.parse_args()
    try:
        ver, size, digest = extract_ramdisk(args.boot_img, args.out)
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(f"extracted ramdisk (boot header v{ver}, {size} bytes, sha256={digest[:16]}...) -> {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
