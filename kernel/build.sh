#!/usr/bin/env bash
# Build the X700 kernel (Image, DTB, and modules) from the pinned upstream commit + this overlay.
#   ./build.sh [options] [workdir]   (default workdir: ./work)
#     -> $workdir/out/{Image,sm8450-samsung-gts8wifi.dtb,kernel.release,.config}
#     -> $workdir/out/modules/lib/modules/<release>/   + $workdir/out/kernel-modules.tar.gz
# Options / env:
#   --debug / DEBUG=1              also merge config/x700-debug.config
#   --no-nethunter / NETHUNTER=0   skip merging config/nethunter-pro.config
#   --dtb-only / DTB_ONLY=1        build only the DTB (fast DTS iteration)
#   --modules / MODULES=1          build & stage kernel modules (default: 1)
#   --no-modules / MODULES=0       skip building kernel modules (Image + DTB only)
#   --modules-only / MODULES_ONLY=1 build & stage only kernel modules
#   --reconfig / RECONFIG=1        force regenerating .config
#   --clean / CLEAN=1              re-extract and re-patch the kernel source tree
#   --cache DIR / CACHE_DIR        directory to cache the upstream tarball (default: $work)
#   KEEP_SRC=1                     never replace an existing source tree when patches change
#                                  (or touch $src/.local-edits to protect manual edits)
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=versions.env
source "$here/versions.env"

work=
cache=${CACHE_DIR:-}
debug=${DEBUG:-0}
nethunter=${NETHUNTER:-1}
dtb_only=${DTB_ONLY:-0}
modules=${MODULES:-1}
modules_only=${MODULES_ONLY:-0}
reconfig=${RECONFIG:-0}
clean=${CLEAN:-0}

while [ $# -gt 0 ]; do
    case $1 in
        --debug) debug=1; shift ;;
        --nethunter) nethunter=1; shift ;;
        --no-nethunter) nethunter=0; shift ;;
        --dtb-only) dtb_only=1; modules=0; shift ;;
        --modules) modules=1; shift ;;
        --no-modules) modules=0; shift ;;
        --modules-only) modules_only=1; modules=1; dtb_only=0; shift ;;
        --reconfig) reconfig=1; shift ;;
        --clean) clean=1; shift ;;
        --work) work=$2; shift 2 ;;
        --cache) cache=$2; shift 2 ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        -*) echo "unknown option: $1" >&2; exit 2 ;;
        *) work=$1; shift ;;
    esac
done

work=${work:-$here/work}
cache=${cache:-$work}
commit=$KERNEL_COMMIT
src=$work/linux-$commit
out=$work/out
mkdir -p "$work" "$out" "$cache"
work=$(cd "$work" && pwd)
out=$(cd "$out" && pwd)
cache=$(cd "$cache" && pwd)
src=$work/linux-$commit

# Compute a stamp over the pinned commit and every overlay patch so edits to
# kernel/patches/*.patch are never silently ignored on incremental rebuilds.
patch_stamp=$(
    {
        printf 'commit=%s\n' "$commit"
        LC_ALL=C sha256sum "$here"/patches/*.patch
    } | sha256sum | awk '{print $1}'
)

need_extract=0
if [ "$clean" = 1 ] || [ ! -d "$src" ]; then
    need_extract=1
elif [ ! -f "$src/.overlay-patch-stamp" ] || [ "$(cat "$src/.overlay-patch-stamp")" != "$patch_stamp" ]; then
    if [ "${KEEP_SRC:-0}" = 1 ] || [ -e "$src/.local-edits" ]; then
        echo "!! warning: kernel/patches/ changed, keeping existing $src (KEEP_SRC=1 or .local-edits)" >&2
    else
        echo ">> kernel patches changed; refreshing $src"
        need_extract=1
    fi
fi

if [ "$need_extract" = 1 ]; then
    tarball=$cache/linux-$commit.tar.gz
    # Reuse legacy $work/linux.tar.gz if already downloaded
    if [ ! -f "$tarball" ] && [ -f "$work/linux.tar.gz" ]; then
        tarball=$work/linux.tar.gz
    fi
    if [ ! -f "$tarball" ]; then
        tmp_tar=$tarball.tmp.$$
        trap 'rm -f "$tmp_tar"' EXIT
        echo ">> fetching upstream kernel $commit"
        curl -fL --retry 5 --retry-delay 15 --retry-all-errors -o "$tmp_tar" \
            "$KERNEL_REPO/archive/$commit.tar.gz"
        mv "$tmp_tar" "$tarball"
        trap - EXIT
    fi
    rm -rf "$src"
    tar -C "$work" -xzf "$tarball"
    for p in "$here"/patches/*.patch; do
        echo ">> applying $(basename "$p")"
        patch -p1 -d "$src" -s < "$p"
    done
    printf '%s\n' "$patch_stamp" > "$src/.overlay-patch-stamp"
    reconfig=1
fi

if [ -z "${CROSS_COMPILE+x}" ]; then
    if [ "$(uname -m)" = aarch64 ]; then
        CROSS_COMPILE=""
    else
        CROSS_COMPILE="aarch64-linux-gnu-"
    fi
fi
export ARCH=arm64 CROSS_COMPILE

frags=("$here/config/x700.config")
[ "$nethunter" = 1 ] && frags+=("$here/config/nethunter-pro.config")
[ "$debug" = 1 ] && frags+=("$here/config/x700-debug.config")

config_stamp=$(
    {
        printf 'patch=%s\nnethunter=%s\ndebug=%s\n' "$patch_stamp" "$nethunter" "$debug"
        sha256sum "${frags[@]}"
    } | sha256sum | awk '{print $1}'
)

if [ "$reconfig" = 1 ] || [ ! -f "$out/.config" ] || [ ! -f "$out/.overlay-config-stamp" ] \
    || [ "$(cat "$out/.overlay-config-stamp")" != "$config_stamp" ]; then
    echo ">> configuring kernel (NETHUNTER=$nethunter DEBUG=$debug)"
    make -C "$src" O="$out" defconfig sm8450.config
    (cd "$out" && "$src/scripts/kconfig/merge_config.sh" -m .config "${frags[@]}")
    make -C "$src" O="$out" olddefconfig
    printf '%s\n' "$config_stamp" > "$out/.overlay-config-stamp"
fi

targets=()
if [ "$modules_only" = 1 ]; then
    if [ ! -f "$out/vmlinux.symvers" ]; then
        echo ">> vmlinux.symvers not found yet; building Image + modules so modpost can resolve symbols"
        targets=(Image modules)
    else
        targets=(modules)
    fi
elif [ "$dtb_only" = 1 ]; then
    targets=(qcom/sm8450-samsung-gts8wifi.dtb)
else
    targets=(Image qcom/sm8450-samsung-gts8wifi.dtb)
    [ "$modules" = 1 ] && targets+=(modules)
fi

make -C "$src" O="$out" -j"$(nproc)" "${targets[@]}"

if [ -f "$out/include/config/kernel.release" ]; then
    cp "$out/include/config/kernel.release" "$out/kernel.release"
fi

if [ "$modules_only" != 1 ]; then
    cp "$out/arch/arm64/boot/dts/qcom/sm8450-samsung-gts8wifi.dtb" "$out/"
fi
if [ "$dtb_only" != 1 ] && [ -f "$out/arch/arm64/boot/Image" ]; then
    cp "$out/arch/arm64/boot/Image" "$out/"
fi

if [ "$modules" = 1 ] && [ "$dtb_only" != 1 ]; then
    krel=$(cat "$out/include/config/kernel.release")
    echo ">> staging kernel modules for $krel -> $out/modules"
    rm -rf "$out/modules"
    mkdir -p "$out/modules"
    make -C "$src" O="$out" \
        INSTALL_MOD_PATH="$out/modules" \
        INSTALL_MOD_STRIP=1 \
        modules_install
    rm -f "$out/modules/lib/modules/$krel/build" "$out/modules/lib/modules/$krel/source"

    depmod_bin=$(PATH="$PATH:/usr/sbin:/sbin" command -v depmod || true)
    if [ -n "$depmod_bin" ]; then
        "$depmod_bin" -b "$out/modules" "$krel"
    else
        echo "!! warning: depmod not found; run 'sudo depmod -a $krel' on the tablet after installing modules" >&2
    fi

    # Verify the NT36523 touchscreen driver is present (either as a module or built-in)
    ts_mod=$(find "$out/modules/lib/modules/$krel" -name 'novatek-nvt-ts.ko*' | head -1 || true)
    if [ -n "$ts_mod" ]; then
        echo ">> verified touchscreen module: ${ts_mod#$out/modules/}"
    elif grep -q 'novatek-nvt-ts\.ko' "$out/modules/lib/modules/$krel/modules.builtin" 2>/dev/null; then
        echo ">> verified touchscreen driver: built-in (novatek-nvt-ts)"
    else
        echo "!! warning: novatek-nvt-ts touchscreen module was NOT found in staged modules!" >&2
    fi

    # Verify the MSM DRM module is present when CONFIG_DRM_MSM=m
    if grep -q '^CONFIG_DRM_MSM=m$' "$out/.config" 2>/dev/null; then
        msm_mod=$(find "$out/modules/lib/modules/$krel" -name 'msm.ko*' | head -1 || true)
        if [ -n "$msm_mod" ]; then
            echo ">> verified MSM DRM module: ${msm_mod#$out/modules/}"
        else
            echo "!! warning: msm.ko was NOT found in staged modules despite CONFIG_DRM_MSM=m!" >&2
        fi
    fi

    tar -C "$out/modules" -czf "$out/kernel-modules.tar.gz" lib/modules
    echo "built modules: $out/modules/lib/modules/$krel  ($out/kernel-modules.tar.gz)"
fi

if [ "$modules_only" = 1 ]; then
    :
elif [ "$dtb_only" = 1 ]; then
    echo "built: $out/sm8450-samsung-gts8wifi.dtb"
else
    echo "built: $out/Image  $out/sm8450-samsung-gts8wifi.dtb"
fi
