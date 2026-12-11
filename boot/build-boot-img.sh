#!/usr/bin/env bash
# Assemble a flashable boot.img for the Galaxy Tab S8 (SM-X700).
#
# ABL cannot be trusted to hand a kernel its own DTB (it overlays and corrupts it), so
# the image's "kernel" is uniLoader (github.com/ivoszbg/uniLoader + boot/uniloader/*.patch)
# with Image + DTB + initramfs embedded. The Android boot-image wrapper only has to satisfy
# ABL, so it carries Samsung's own stock ramdisk.
#
#   build-boot-img.sh --image Image --dtb x.dtb --initramfs initramfs.cpio.gz \
#                     --stock-ramdisk stock-boot-ramdisk --out outdir \
#                     [--stock-fdt runtime.dtb] [--uniloader-src DIR] \
#                     [--append-bootargs "pmos_root_uuid=... earlycon ..."]
#
# --stock-ramdisk : the ramdisk from Samsung's own boot.img (unpack_bootimg from AOSP).
#                   Not shipped here (Samsung's file); take it from your firmware download.
# --stock-fdt     : optional live Android FDT (/sys/firmware/fdt from the stock system);
#                   if given, stock reservations are checked in addition to the built DTB.
# --uniloader-src : an upstream uniLoader checkout at the pinned commit (default: cached
#                   in $CACHE_DIR/uniLoader.git and fetched with git on first run).
# --append-bootargs: appended to the DTB's /chosen/bootargs (uniLoader passes no command
#                   line), e.g. an install's pmos_boot_uuid=/pmos_root_uuid= or debug options.
#                   The DTS default finds the partitions by their pmOS_boot/pmOS_root labels.
# Env: MKBOOTIMG (auto-detected: mkbootimg / mkbootimg.py), CROSS_COMPILE (default
#      aarch64-linux-gnu-, or empty on native aarch64), CACHE_DIR (default <repo>/work/cache),
#      BUILD_DATE (uniLoader embeds it in its banner; set it for a bit-reproducible image).
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=../kernel/versions.env
source "$repo_root/kernel/versions.env"

image= dtb= initramfs= stock_ramdisk= stock_fdt= out= src= append=
while [ $# -gt 0 ]; do
    case $1 in
        --image) image=$2;; --dtb) dtb=$2;; --initramfs) initramfs=$2;;
        --stock-ramdisk) stock_ramdisk=$2;; --stock-fdt) stock_fdt=$2;;
        --out) out=$2;; --uniloader-src) src=$2;; --append-bootargs) append=$2;;
        -h|--help) sed -n '2,25p' "$0"; exit 0;;
        *) echo "unknown option $1" >&2; exit 2;;
    esac; shift 2
done
for v in image dtb initramfs stock_ramdisk out; do
    [ -n "${!v}" ] || { echo "missing --${v//_/-}" >&2; exit 2; }
done
for v in image dtb initramfs stock_ramdisk; do
    [ -f "${!v}" ] || { echo "file not found for --${v//_/-}: ${!v}" >&2; exit 2; }
done

if [ -n "${MKBOOTIMG:-}" ]; then
    read -ra mkbootimg_cmd <<< "$MKBOOTIMG"
elif command -v mkbootimg >/dev/null 2>&1; then
    mkbootimg_cmd=(mkbootimg)
elif command -v mkbootimg.py >/dev/null 2>&1; then
    mkbootimg_cmd=(python3 "$(command -v mkbootimg.py)")
else
    echo "error: mkbootimg not found (install mkbootimg or set MKBOOTIMG=...)" >&2
    exit 1
fi

if [ -z "${CROSS_COMPILE+x}" ]; then
    if [ "$(uname -m)" = aarch64 ]; then
        CROSS_COMPILE=""
    else
        CROSS_COMPILE="aarch64-linux-gnu-"
    fi
fi
export CROSS_COMPILE

# uniLoader stamps "(git-hash) - date <BUILD_DATE>" into its banner. Our private tree has no .git.
export GIT_VERSION_TAG=$UNILOADER_COMMIT
export BUILD_DATE=${BUILD_DATE:-$(date "+%Y-%m-%d %H:%M:%S")}

mkdir -p "$out"; out=$(cd "$out" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# 1. private uniLoader tree: upstream + our board port (never touches other checkouts)
if [ -n "$src" ]; then
    git -C "$src" archive "$UNILOADER_COMMIT" 2>/dev/null | tar -x -C "$work" \
        || cp -r "$src"/. "$work"/
else
    cache_dir=${CACHE_DIR:-$repo_root/work/cache}
    uni_cache=$cache_dir/uniLoader.git
    mkdir -p "$cache_dir"
    if [ ! -d "$uni_cache" ]; then
        echo ">> cloning uniLoader into $uni_cache"
        git clone --bare -q "$UNILOADER_REPO" "$uni_cache"
    elif ! git --git-dir="$uni_cache" cat-file -e "$UNILOADER_COMMIT^{commit}" 2>/dev/null; then
        echo ">> updating cached uniLoader ($uni_cache)"
        git --git-dir="$uni_cache" fetch -q origin
    fi
    git --git-dir="$uni_cache" archive "$UNILOADER_COMMIT" | tar -x -C "$work"
fi
patch -p1 -d "$work" -s < "$here/uniloader/0001-add-samsung-gts8wifi.patch"

# 2. embed the payloads
cp "$image" "$work/blob/Image"
cp "$dtb" "$work/blob/dtb"
if [ -n "$append" ]; then
    fdtput -t s "$work/blob/dtb" /chosen bootargs \
        "$(fdtget -t s "$work/blob/dtb" /chosen bootargs) $append"
fi
fdtget -t s "$work/blob/dtb" /chosen bootargs > "$out/bootargs.txt"
cp "$initramfs" "$work/blob/ramdisk"
if ! {
    LC_ALL=C make -C "$work" ARCH=aarch64 gts8wifi_defconfig > "$out/loader-build.log" 2>&1
    LC_ALL=C make -C "$work" ARCH=aarch64 -j"$(nproc)" >> "$out/loader-build.log" 2>&1
}; then
    echo "error: uniLoader build failed (see $out/loader-build.log):" >&2
    tail -n 40 "$out/loader-build.log" >&2
    exit 1
fi

# 3. always audit payload placement (and also check stock reservations when --stock-fdt is given)
audit_args=(
    --kernel "$work/blob/Image"
    --ramdisk "$work/blob/ramdisk"
    --dtb "$work/blob/dtb"
    --loader-config "$work/.config"
    --loader-elf "$work/uniLoader.o"
)
[ -n "$stock_fdt" ] && audit_args+=(--stock "$stock_fdt")
if ! python3 "$here/audit-boot-layout.py" "${audit_args[@]}" > "$out/layout-audit.txt" 2>&1; then
    echo "error: boot layout audit FAILED:" >&2
    cat "$out/layout-audit.txt" >&2
    exit 1
fi
cat "$out/layout-audit.txt"

# 4. Android boot image (header v4): uniLoader as the kernel, stock ramdisk as ramdisk
"${mkbootimg_cmd[@]}" --header_version 4 --os_version 12.0.0 --os_patch_level 2025-09 \
    --kernel "$work/uniLoader" --ramdisk "$stock_ramdisk" --cmdline '' -o "$out/boot.img"

cp "$work/uniLoader" "$out/uniLoader"
cp "$work/.config" "$out/uniloader.config"
( cd "$out" && sha256sum boot.img uniLoader > SHA256SUMS )
echo "built: $out/boot.img"
