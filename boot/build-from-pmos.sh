#!/usr/bin/env bash
# Flashable boot.img from a postmarketOS /boot (the kernel, DTB and initramfs that
# `pmbootstrap install` or an on-device `apk upgrade` + mkinitfs produced).
#
#   build-from-pmos.sh --boot DIR --stock-ramdisk FILE --out DIR [options]
#
# --boot DIR          a pmOS /boot: vmlinuz, initramfs, dtbs/qcom/sm8450-samsung-gts8wifi.dtb
#                     e.g. <pmbootstrap work>/chroot_rootfs_samsung-gts8wifi/boot, or a copy
#                     of the tablet's /boot (after gts8wifi-firmware-setup it carries the
#                     device firmware in its initramfs)
# --stock-ramdisk     ramdisk of Samsung's boot.img (see README.md)
# --firmware DIR      optional: gpu/ audio/ sensors/ trees from stage-firmware.sh, appended
#                     to the initramfs (for a first boot before gts8wifi-firmware-setup)
# --kernel-image FILE optional: override kernel Image (raw or gzipped) instead of --boot/vmlinuz
# --dtb FILE          optional: override DTB instead of --boot/dtbs/.../sm8450-samsung-gts8wifi.dtb
# --debug-initramfs   optional: append boot/initramfs-extras/usb-debug-tree (USB NCM + sshd)
# --extra-initramfs D optional (repeatable): append an extra directory tree to the initramfs
# --stock-fdt FILE    optional: stock Android FDT, to additionally audit stock reservations
# Other options (--append-bootargs, --uniloader-src) are passed to build-boot-img.sh.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
boot= fw= out= kernel_override= dtb_override= debug_initramfs=0
extras=()
pass=()
while [ $# -gt 0 ]; do
    case $1 in
        --boot) boot=$2; shift 2;;
        --firmware) fw=$2; shift 2;;
        --kernel-image) kernel_override=$2; shift 2;;
        --dtb) dtb_override=$2; shift 2;;
        --debug-initramfs) debug_initramfs=1; shift;;
        --extra-initramfs) extras+=("$2"); shift 2;;
        --out) out=$2; pass+=("$1" "$2"); shift 2;;
        --stock-ramdisk|--stock-fdt|--append-bootargs|--uniloader-src) pass+=("$1" "$2"); shift 2;;
        -h|--help) sed -n '2,19p' "$0"; exit 0;;
        *) echo "unknown option $1" >&2; exit 2;;
    esac
done
[ -d "$boot" ] && [ -n "$out" ] || { sed -n 2,19p "$0"; exit 2; }
mkdir -p "$out"; out=$(cd "$out" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# uniLoader boots a raw arm64 Image
kernel_src=${kernel_override:-$boot/vmlinuz}
[ -f "$kernel_src" ] || { echo "kernel image not found: $kernel_src" >&2; exit 2; }
case $(file -b "$kernel_src") in
    gzip*) gzip -dc "$kernel_src" > "$work/Image" ;;
    *) cp "$kernel_src" "$work/Image" ;;
esac

if [ -n "$dtb_override" ]; then
    dtb=$dtb_override
else
    dtb=$boot/dtbs/qcom/sm8450-samsung-gts8wifi.dtb
    [ -f "$dtb" ] || dtb=$boot/sm8450-samsung-gts8wifi.dtb
fi
[ -f "$dtb" ] || { echo "DTB not found: $dtb" >&2; exit 2; }

initramfs=$boot/initramfs
[ -f "$initramfs" ] || { echo "initramfs not found: $initramfs" >&2; exit 2; }

trees=()
if [ -n "$fw" ]; then
    for t in gpu audio sensors; do [ -d "$fw/$t" ] && trees+=("$fw/$t"); done
fi
if [ "$debug_initramfs" = 1 ]; then
    trees+=("$here/initramfs-extras/usb-debug-tree")
fi
if [ "${#extras[@]}" -gt 0 ]; then
    trees+=("${extras[@]}")
fi
if [ "${#trees[@]}" -gt 0 ]; then
    "$here/assemble-initramfs.sh" --base "$initramfs" --out "$work/initramfs" "${trees[@]}"
    initramfs=$work/initramfs
fi

"$here/build-boot-img.sh" --image "$work/Image" --dtb "$dtb" --initramfs "$initramfs" "${pass[@]}"
cp "$work/Image" "$out/Image"
cp "$dtb" "$out/sm8450-samsung-gts8wifi.dtb"
cp "$initramfs" "$out/initramfs"
( cd "$out" && sha256sum boot.img Image sm8450-samsung-gts8wifi.dtb initramfs > SHA256SUMS )
