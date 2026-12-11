#!/usr/bin/env bash
# Extract Samsung SM-X700 stock boot ramdisk and (optionally) device firmware from a
# Samsung firmware download, on a PC, without root or loop mounts.
# Nothing proprietary is stored in this repo.
#
#   extract-firmware.sh [--ramdisk-only] [--boot-img FILE] FIRMWARE_DIR OUT_DIR
#
# FIRMWARE_DIR: the unzipped download (BL_*.tar.md5 and AP_*.tar.md5).
#               May be omitted when using `--ramdisk-only --boot-img FILE`.
# OUT_DIR receives:
#   stock-boot/ramdisk                            from boot.img.lz4 (AP), needed by build-boot-img.sh
#   apnhlos/image/{a730_zap,adsp,slpi}.*          from NON-HLOS.bin (BL)  [skipped with --ramdisk-only]
#   vendor/firmware/qca6490/{amss20.bin,m3.bin,bdwlang.elf}               [skipped with --ramdisk-only]
#   vendor/etc/sensors/                           from vendor in super (AP)
#
# Full extraction needs: tar, lz4, mtools, python3, and simg2img + lpunpack (android-tools;
# falls back to nix if installed). Scratch space: ~25 GB while super is unpacked.
# `--ramdisk-only` needs only: tar, lz4, python3 (and ~100 MB scratch space).
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

ramdisk_only=0
boot_img_override=
pos=()
while [ $# -gt 0 ]; do
    case $1 in
        --ramdisk-only) ramdisk_only=1; shift ;;
        --boot-img) boot_img_override=$2; shift 2 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        -*) echo "unknown option: $1" >&2; exit 2 ;;
        *) pos+=("$1"); shift ;;
    esac
done

if [ -n "$boot_img_override" ] && [ "${#pos[@]}" -eq 1 ]; then
    fw=
    out=${pos[0]}
elif [ "${#pos[@]}" -eq 2 ]; then
    fw=${pos[0]}
    out=${pos[1]}
else
    sed -n '2,18p' "$0" >&2
    exit 2
fi

mkdir -p "$out"; out=$(cd "$out" && pwd)
tmp=$(mktemp -d -p "$out"); trap 'rm -rf "$tmp"' EXIT

android_tool() {
    if command -v "$1" >/dev/null 2>&1; then
        "$@"
    elif command -v nix >/dev/null 2>&1; then
        nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#android-tools --command "$@"
    else
        echo "error: required tool '$1' not found in PATH." >&2
        echo "  Install android-tools (or run gts8wifi-firmware-setup on the tablet instead," >&2
        echo "  using --ramdisk-only here to extract only stock-boot/ramdisk)." >&2
        exit 1
    fi
}

find_one() {
    local pattern=$1 label=$2 match
    match=$(compgen -G "$pattern" | head -1 || true)
    [ -n "$match" ] || { echo "error: could not find $label matching $pattern" >&2; exit 1; }
    printf '%s\n' "$match"
}

ap=
if [ -n "$fw" ]; then
    ap=$(find_one "$fw/AP_*.tar.md5" "AP tarball")
fi

echo ">> stock-boot ramdisk (needed by ABL / build-boot-img.sh)"
if [ -n "$boot_img_override" ]; then
    boot_img=$boot_img_override
else
    tar -xOf "$ap" boot.img.lz4 | lz4 -dc > "$tmp/boot.img"
    boot_img=$tmp/boot.img
fi
rm -rf "$out/stock-boot"; mkdir -p "$out/stock-boot"
if [ -n "${UNPACK_BOOTIMG:-}" ]; then
    $UNPACK_BOOTIMG --boot_img "$boot_img" --out "$out/stock-boot" >/dev/null
elif command -v unpack_bootimg >/dev/null 2>&1; then
    unpack_bootimg --boot_img "$boot_img" --out "$out/stock-boot" >/dev/null
else
    python3 "$here/unpack-boot-ramdisk.py" "$boot_img" "$out/stock-boot/ramdisk"
fi
[ -f "$out/stock-boot/ramdisk" ] || { echo "error: failed to extract stock-boot/ramdisk" >&2; exit 1; }
rm -f "$tmp/boot.img"

if [ "$ramdisk_only" = 1 ]; then
    echo "done: $out/stock-boot/ramdisk"
    exit 0
fi

[ -n "$fw" ] || { echo "error: FIRMWARE_DIR is required for full firmware extraction" >&2; exit 2; }
bl=$(find_one "$fw/BL_*.tar.md5" "BL tarball")

echo ">> NON-HLOS (GPU zap, audio DSP, sensor DSP)"
tar -xOf "$bl" NON-HLOS.bin.lz4 | lz4 -dc > "$tmp/NON-HLOS.bin"
rm -rf "$out/apnhlos"; mkdir -p "$out/apnhlos/image"
# a FAT image shorter than its header says (7z stops at that), which mtools reads fine
mcopy -n -i "$tmp/NON-HLOS.bin" '::/image/a730_zap.*' '::/image/adsp.*' '::/image/slpi.*' \
    "$out/apnhlos/image/"
rm "$tmp/NON-HLOS.bin"

echo ">> vendor (Wi-Fi firmware, sensor configuration)"
tar -xOf "$ap" super.img.lz4 | lz4 -dc > "$tmp/super.sparse"
android_tool simg2img "$tmp/super.sparse" "$tmp/super.img" 2>/dev/null \
    || mv "$tmp/super.sparse" "$tmp/super.img"
rm -f "$tmp/super.sparse"
android_tool lpunpack -p vendor "$tmp/super.img" "$tmp/"
rm "$tmp/super.img"
rm -rf "$out/vendor"
for f in amss20.bin m3.bin bdwlang.elf; do
    python3 "$here/f2fs_extract.py" "$tmp/vendor.img" extract "/firmware/qca6490/$f" \
        "$out/vendor/firmware/qca6490/$f"
done
python3 "$here/f2fs_extract.py" "$tmp/vendor.img" extractdir /etc/sensors "$out/vendor/etc/sensors"
echo "done: $out/{stock-boot,apnhlos,vendor}"
