#!/usr/bin/env bash
# Unified build orchestrator for Linux (postmarketOS) on the Samsung Galaxy Tab S8 (SM-X700).
# Run `./build.sh help` (or `make help`) for available commands and options.
set -euo pipefail

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=kernel/versions.env
source "$REPO_ROOT/kernel/versions.env"

# ---- Configuration loading (env overrides > build.conf > defaults) ----
_CONFIG_KEYS=(
    FIRMWARE_DIR STOCK_RAMDISK STOCK_FDT LINUX_FIRMWARE_DIR
    PMOS_CHANNEL PMOS_UI PMOS_INIT PMOS_USER PMOS_HOSTNAME PMOS_PASSWORD
    TABLET_HOST APPEND_BOOTARGS DEBUG DEBUG_INITRAMFS
    CROSS_COMPILE MKBOOTIMG UNPACK_BOOTIMG WORK_DIR CACHE_DIR BUILD_DATE
)

declare -A _ENV_SET=()
declare -A _ENV_VAL=()
for _k in "${_CONFIG_KEYS[@]}"; do
    if [ "${!_k+x}" = x ]; then
        _ENV_SET[$_k]=1
        _ENV_VAL[$_k]=${!_k}
    fi
done

BUILD_CONF=${BUILD_CONF:-$REPO_ROOT/build.conf}
if [ -f "$BUILD_CONF" ]; then
    # shellcheck disable=SC1090
    source "$BUILD_CONF"
fi

# Restore explicit environment overrides so `DEBUG=1 ./build.sh kernel` beats build.conf
for _k in "${_CONFIG_KEYS[@]}"; do
    if [ "${_ENV_SET[$_k]:-0}" = 1 ]; then
        printf -v "$_k" '%s' "${_ENV_VAL[$_k]}"
    fi
done

WORK_DIR=${WORK_DIR:-$REPO_ROOT/work}
CACHE_DIR=${CACHE_DIR:-$WORK_DIR/cache}
PMOS_CHANNEL=${PMOS_CHANNEL:-edge}
PMOS_UI=${PMOS_UI:-plasma-desktop}
PMOS_INIT=${PMOS_INIT:-systemd}
PMOS_USER=${PMOS_USER:-user}
PMOS_HOSTNAME=${PMOS_HOSTNAME:-samsung-gts8wifi}
DEBUG=${DEBUG:-0}
DEBUG_INITRAMFS=${DEBUG_INITRAMFS:-0}
APPEND_BOOTARGS=${APPEND_BOOTARGS:-}
FIRMWARE_DIR=${FIRMWARE_DIR:-}
STOCK_RAMDISK=${STOCK_RAMDISK:-}
STOCK_FDT=${STOCK_FDT:-}
LINUX_FIRMWARE_DIR=${LINUX_FIRMWARE_DIR:-}
TABLET_HOST=${TABLET_HOST:-}
PMOS_PASSWORD=${PMOS_PASSWORD:-}

if [ -z "${CROSS_COMPILE+x}" ] || [ -z "${CROSS_COMPILE:-}" ]; then
    if [ "$(uname -m)" = aarch64 ]; then
        CROSS_COMPILE=""
    else
        CROSS_COMPILE="aarch64-linux-gnu-"
    fi
fi

export CACHE_DIR CROSS_COMPILE

# ---- Logging helpers ----
log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31m[ERR]\033[0m %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

resolve_stock_ramdisk() {
    local candidate=${1:-$STOCK_RAMDISK}
    if [ -n "$candidate" ]; then
        [ -f "$candidate" ] || die "STOCK_RAMDISK not found: $candidate"
        printf '%s\n' "$candidate"
        return 0
    fi
    local default_path=$WORK_DIR/firmware/stock-boot/ramdisk
    if [ -f "$default_path" ]; then
        printf '%s\n' "$default_path"
        return 0
    fi
    if [ -n "$FIRMWARE_DIR" ] && [ -d "$FIRMWARE_DIR" ]; then
        log "Stock ramdisk not extracted yet; extracting from FIRMWARE_DIR=$FIRMWARE_DIR"
        "$REPO_ROOT/tools/extract-firmware.sh" --ramdisk-only "$FIRMWARE_DIR" "$WORK_DIR/firmware" >&2
        printf '%s\n' "$default_path"
        return 0
    fi
    die "Stock ramdisk not found. Set STOCK_RAMDISK or FIRMWARE_DIR in build.conf (or pass --stock-ramdisk FILE), or run: ./build.sh extract-ramdisk"
}

pmos_chroot_boot_dir() {
    command -v pmbootstrap >/dev/null 2>&1 || return 1
    local pmb_work
    pmb_work=$(pmbootstrap config work 2>/dev/null || true)
    [ -n "$pmb_work" ] || return 1
    local dir=$pmb_work/chroot_rootfs_samsung-gts8wifi/boot
    [ -d "$dir" ] || return 1
    printf '%s\n' "$dir"
}

# ---- Commands ----
cmd_help() {
    cat <<'EOF'
Usage: ./build.sh <command> [options]   (or `make <target>`)

Setup & diagnostics:
  init-config       Create local build.conf from build.conf.example
  doctor            Check host toolchain, versions.env consistency, and inputs

Firmware & stock ramdisk extraction (no proprietary files are stored in git):
  extract-ramdisk   Fast (~2s) extraction of stock-boot/ramdisk from FIRMWARE_DIR
                    Options: [--firmware-dir DIR] [--boot-img FILE]
  extract-firmware  Full extraction (stock-boot/ramdisk + apnhlos + vendor) from FIRMWARE_DIR
                    Options: [--firmware-dir DIR]
  stage-firmware    Stage GPU/audio/sensor initramfs firmware trees (needs LINUX_FIRMWARE_DIR)

Kernel, modules & fast development loops:
  kernel            Patch-aware, cached incremental build of Image + DTB + modules
                    Options: [--debug] [--dtb-only] [--no-modules] [--modules-only] [--reconfig] [--clean]
  modules           Build & stage kernel modules -> kernel/work/out/{modules,kernel-modules.tar.gz}
                    Options: [--debug] [--reconfig] [--clean]
  push-modules      Push staged kernel modules to TABLET_HOST via SSH and run depmod
                    Options: [--host user@ip] [--reload-touch]
  dev-boot          Fast dev loop: rebuild kernel + modules + assemble boot.img using an
                    existing initramfs (tablet-boot or pmbootstrap chroot), skipping pmbootstrap
                    Options: [--initramfs FILE] [--debug] [--dtb-only] [--no-modules] [--push-modules]
                             [--debug-initramfs] [--with-firmware] [--append-bootargs "..."] [--out DIR]
  pull-boot         Pull /boot from the running tablet over SSH and rebuild boot.img
                    Options: [--host user@ip] [--debug-initramfs] [--append-bootargs "..."]
  touch-diag        Run tools/gts8wifi-touch-diag on TABLET_HOST over SSH (pass --reload to reload)
                    Options: [--host user@ip] [--reload]

postmarketOS packages, rootfs & full build:
  pmos-setup        Configure pmbootstrap for samsung-gts8wifi, install overlay packages, checksum
  pmos-packages     Sync overlay packages to pmaports, checksum, and build the 3 packages
  pmos-rootfs       Run pmbootstrap install + export + img2simg -> work/out/userdata-sparse.img
  boot              Build flashable work/out/boot/boot.img from pmbootstrap /boot (or --boot DIR)
                    Options: [--boot DIR] [--stock-ramdisk FILE] [--stock-fdt FILE]
                             [--firmware DIR | --with-firmware] [--kernel-image FILE] [--dtb FILE]
                             [--debug-initramfs] [--append-bootargs "..."] [--out DIR]
  all               End-to-end build: extract-ramdisk -> pmos-rootfs -> boot

Maintenance:
  clean             Remove build outputs (keeps work/cache and extracted firmware)
  distclean         Remove all work/ and kernel/work/ directories

Config:
  Copy build.conf.example -> build.conf (or run `./build.sh init-config`).
  Any setting in build.conf can also be overridden via environment variables, e.g.:
    DEBUG=1 DEBUG_INITRAMFS=1 ./build.sh dev-boot
EOF
}

cmd_init_config() {
    if [ -f "$BUILD_CONF" ]; then
        log "$BUILD_CONF already exists (leaving it untouched)"
        return 0
    fi
    cp "$REPO_ROOT/build.conf.example" "$BUILD_CONF"
    ok "Created $BUILD_CONF — edit it with your FIRMWARE_DIR / preferences."
}

cmd_doctor() {
    local missing_kernel=0 missing_boot=0 missing_fw=0 missing_pmos=0 missing_flash=0
    doc_warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }

    check_cmd() {
        local bin=$1 group=$2
        if command -v "$bin" >/dev/null 2>&1; then
            ok "$bin ($(command -v "$bin"))"
            return 0
        else
            doc_warn "missing: $bin"
            case $group in
                kernel) missing_kernel=1 ;;
                boot)   missing_boot=1 ;;
                fw)     missing_fw=1 ;;
                pmos)   missing_pmos=1 ;;
                flash)  missing_flash=1 ;;
            esac
            return 1
        fi
    }

    log "Repository consistency"
    local apk_commit
    apk_commit=$(sed -n 's/^_commit="\([^"]*\)"/\1/p' \
        "$REPO_ROOT/device/pmaports/linux-postmarketos-qcom-sm8450/APKBUILD")
    if [ "$apk_commit" = "$KERNEL_COMMIT" ]; then
        ok "kernel/versions.env matches APKBUILD ($KERNEL_COMMIT)"
    else
        err "kernel commit mismatch: versions.env=$KERNEL_COMMIT vs APKBUILD=$apk_commit"
    fi

    log "Kernel build tools (CROSS_COMPILE=${CROSS_COMPILE:-<native>})"
    check_cmd "${CROSS_COMPILE}gcc" kernel || true
    check_cmd "${CROSS_COMPILE}nm" kernel || true
    for c in make bc bison flex curl tar patch python3; do
        check_cmd "$c" kernel || true
    done
    local depmod_bin
    depmod_bin=$(PATH="$PATH:/usr/sbin:/sbin" command -v depmod || true)
    if [ -n "$depmod_bin" ]; then
        ok "depmod ($depmod_bin)"
    else
        doc_warn "optional missing: depmod (from kmod; needed to generate modules.dep at build time)"
    fi

    log "Boot image assembly tools"
    for c in git fdtget fdtput cpio gzip file; do
        check_cmd "$c" boot || true
    done
    if [ -n "${MKBOOTIMG:-}" ] || command -v mkbootimg >/dev/null 2>&1 || command -v mkbootimg.py >/dev/null 2>&1; then
        local mk_bin=${MKBOOTIMG:-$(command -v mkbootimg || command -v mkbootimg.py)}
        if $mk_bin --help >/dev/null 2>&1; then
            ok "mkbootimg ($mk_bin)"
        else
            doc_warn "mkbootimg found ($mk_bin) but failed to run (Ubuntu 24.04's mkbootimg package omits the 'gki' Python module — use Docker or AOSP mkbootimg.py)"
            missing_boot=1
        fi
    else
        doc_warn "missing: mkbootimg (or mkbootimg.py)"
        missing_boot=1
    fi

    log "Firmware & sparse image tools"
    for c in lz4 mcopy img2simg; do
        check_cmd "$c" fw || true
    done
    if command -v simg2img >/dev/null 2>&1 && command -v lpunpack >/dev/null 2>&1; then
        ok "simg2img + lpunpack (full PC-side vendor extraction ready)"
    else
        doc_warn "optional missing: simg2img/lpunpack (only needed for PC-side full extract-firmware; not needed for extract-ramdisk or on-device gts8wifi-firmware-setup)"
    fi

    log "postmarketOS rootfs & flashing tools"
    if command -v pmbootstrap >/dev/null 2>&1; then
        local pmb_ver major
        pmb_ver=$(pmbootstrap --version 2>/dev/null | head -1 || true)
        major=$(printf '%s' "$pmb_ver" | sed -n 's/^\([0-9]*\)\..*/\1/p')
        if [ -n "$major" ] && [ "$major" -ge 3 ]; then
            ok "pmbootstrap $pmb_ver"
        else
            doc_warn "pmbootstrap $pmb_ver detected; version 3.x is required (avoid Ubuntu's older 2.x apt package — install via pipx or git)"
            missing_pmos=1
        fi
    else
        doc_warn "missing: pmbootstrap (3.x)"
        missing_pmos=1
    fi
    check_cmd heimdall flash || true
    if command -v usbreset >/dev/null 2>&1; then
        ok "usbreset ($(command -v usbreset))"
    else
        doc_warn "optional missing: usbreset (from usbutils; useful between Heimdall flashes)"
    fi

    log "Container runtime (optional)"
    if command -v docker >/dev/null 2>&1; then
        ok "docker ($(command -v docker))"
    elif command -v podman >/dev/null 2>&1; then
        ok "podman ($(command -v podman))"
    else
        doc_warn "no docker/podman found (only needed for containerized builds)"
    fi

    log "Local configuration & staged inputs"
    if [ -f "$BUILD_CONF" ]; then
        ok "build.conf found ($BUILD_CONF)"
    else
        doc_warn "build.conf not created yet (run: ./build.sh init-config)"
    fi
    local ramdisk_check=${STOCK_RAMDISK:-$WORK_DIR/firmware/stock-boot/ramdisk}
    if [ -f "$ramdisk_check" ]; then
        ok "stock-boot ramdisk ready ($ramdisk_check)"
    elif [ -n "$FIRMWARE_DIR" ] && [ -d "$FIRMWARE_DIR" ]; then
        ok "FIRMWARE_DIR set ($FIRMWARE_DIR) — run './build.sh extract-ramdisk' to extract stock ramdisk"
    else
        doc_warn "stock ramdisk not found and FIRMWARE_DIR not set"
    fi

    if [ "$missing_kernel" = 1 ] || [ "$missing_boot" = 1 ] || [ "$missing_fw" = 1 ] || [ "$missing_pmos" = 1 ] || [ "$missing_flash" = 1 ]; then
        cat <<'EOF'

Setup hints for missing tools:
  Ubuntu/Debian:
    sudo apt-get install gcc-aarch64-linux-gnu build-essential bc bison flex libssl-dev \
      libelf-dev device-tree-compiler mkbootimg android-sdk-libsparse-utils mtools lz4 \
      cpio zstd git curl patch file rsync heimdall-flash usbutils python3
    # pmbootstrap 3.x (do not use Ubuntu 24.04's older 2.x apt package):
    pipx install git+https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git

  Arch Linux:
    sudo pacman -S aarch64-linux-gnu-gcc base-devel bc dtc android-tools mtools lz4 \
      cpio zstd git curl patch file rsync heimdall usbutils pmbootstrap

  Or skip host toolchain setup entirely for kernel/boot/ramdisk builds with Docker:
    make docker-image && make docker-doctor
EOF
        return 1
    fi
    ok "All core host dependencies are present."
}

cmd_extract_ramdisk() {
    local fw_dir=$FIRMWARE_DIR boot_img=
    while [ $# -gt 0 ]; do
        case $1 in
            --firmware-dir) fw_dir=$2; shift 2 ;;
            --boot-img) boot_img=$2; shift 2 ;;
            *) die "unknown option for extract-ramdisk: $1" ;;
        esac
    done
    if [ -n "$boot_img" ]; then
        "$REPO_ROOT/tools/extract-firmware.sh" --ramdisk-only --boot-img "$boot_img" "$WORK_DIR/firmware"
    else
        [ -n "$fw_dir" ] || die "Set FIRMWARE_DIR in build.conf or pass --firmware-dir DIR (or --boot-img FILE)"
        "$REPO_ROOT/tools/extract-firmware.sh" --ramdisk-only "$fw_dir" "$WORK_DIR/firmware"
    fi
}

cmd_extract_firmware() {
    local fw_dir=$FIRMWARE_DIR
    while [ $# -gt 0 ]; do
        case $1 in
            --firmware-dir) fw_dir=$2; shift 2 ;;
            *) die "unknown option for extract-firmware: $1" ;;
        esac
    done
    [ -n "$fw_dir" ] || die "Set FIRMWARE_DIR in build.conf or pass --firmware-dir DIR"
    "$REPO_ROOT/tools/extract-firmware.sh" "$fw_dir" "$WORK_DIR/firmware"
}

cmd_stage_firmware() {
    local modem=$WORK_DIR/firmware/apnhlos/image
    local lfw=$LINUX_FIRMWARE_DIR
    local out=$WORK_DIR/firmware/stage
    while [ $# -gt 0 ]; do
        case $1 in
            --modem-image) modem=$2; shift 2 ;;
            --linux-firmware) lfw=$2; shift 2 ;;
            --out) out=$2; shift 2 ;;
            *) die "unknown option for stage-firmware: $1" ;;
        esac
    done
    [ -d "$modem" ] || die "modem image dir not found ($modem). Run './build.sh extract-firmware' first."
    [ -n "$lfw" ] && [ -d "$lfw" ] || die "Set LINUX_FIRMWARE_DIR in build.conf or pass --linux-firmware DIR"
    "$REPO_ROOT/boot/stage-firmware.sh" --modem-image "$modem" --linux-firmware "$lfw" --out "$out"
}

cmd_kernel() {
    local args=(--cache "$CACHE_DIR")
    [ "$DEBUG" = 1 ] && args+=(--debug)
    args+=("$@")
    log "Building SM-X700 kernel (commit ${KERNEL_COMMIT:0:12})"
    "$REPO_ROOT/kernel/build.sh" "${args[@]}"
}

cmd_modules() {
    local args=(--cache "$CACHE_DIR" --modules-only)
    [ "$DEBUG" = 1 ] && args+=(--debug)
    args+=("$@")
    log "Building & staging SM-X700 kernel modules (commit ${KERNEL_COMMIT:0:12})"
    "$REPO_ROOT/kernel/build.sh" "${args[@]}"
}

cmd_push_modules() {
    local host=$TABLET_HOST reload_touch=0
    while [ $# -gt 0 ]; do
        case $1 in
            --host) host=$2; shift 2 ;;
            --reload-touch) reload_touch=1; shift ;;
            *) die "unknown option for push-modules: $1" ;;
        esac
    done
    [ -n "$host" ] || die "Set TABLET_HOST in build.conf or pass --host user@<tablet-ip>"

    local kout=$REPO_ROOT/kernel/work/out
    local tarball=$kout/kernel-modules.tar.gz
    local relfile=$kout/kernel.release
    if [ ! -f "$tarball" ] || [ ! -f "$relfile" ]; then
        log "Staged modules not found yet; building them first"
        cmd_modules
    fi
    local krel
    krel=$(cat "$relfile")

    log "Installing kernel modules ($krel) on $host"
    ssh "$host" "sudo tar -C / -xzf - && sudo depmod -a '$krel'" < "$tarball"
    ok "Installed /lib/modules/$krel and ran depmod on $host"

    local remote_krel
    remote_krel=$(ssh "$host" "uname -r" 2>/dev/null || true)
    if [ "$remote_krel" = "$krel" ]; then
        if [ "$reload_touch" = 1 ]; then
            log "Running kernel matches $krel; reloading novatek-nvt-ts on $host"
            ssh "$host" "sudo modprobe -r novatek-nvt-ts 2>/dev/null || true; sudo modprobe novatek-nvt-ts"
            ok "Reloaded novatek-nvt-ts on $host"
        else
            log "Running kernel matches $krel (load touch now with: ssh $host 'sudo modprobe novatek-nvt-ts')"
        fi
    else
        warn "Tablet is currently running '$remote_krel' (installed modules for '$krel'). Flash matching boot.img and reboot."
    fi
}

cmd_touch_diag() {
    local host=$TABLET_HOST reload=0
    while [ $# -gt 0 ]; do
        case $1 in
            --host) host=$2; shift 2 ;;
            --reload) reload=1; shift ;;
            *) die "unknown option for touch-diag: $1" ;;
        esac
    done
    [ -n "$host" ] || die "Set TABLET_HOST in build.conf or pass --host user@<tablet-ip>"
    if [ "$reload" = 1 ]; then
        ssh "$host" "sudo sh -s -- --reload" < "$REPO_ROOT/tools/gts8wifi-touch-diag"
    else
        ssh "$host" "sudo sh -s" < "$REPO_ROOT/tools/gts8wifi-touch-diag"
    fi
}

cmd_pmos_setup() {
    command -v pmbootstrap >/dev/null 2>&1 || die "pmbootstrap not found in PATH"

    local pmb_work aports
    pmb_work=$(pmbootstrap config work)
    aports=$(pmbootstrap config aports)
    mkdir -p "$pmb_work"

    if [ ! -d "$aports/device" ]; then
        log "Cloning postmarketOS pmaports ($PMOS_CHANNEL) into $aports"
        mkdir -p "$(dirname "$aports")"
        local branch=master
        [ "$PMOS_CHANNEL" = edge ] || branch=$PMOS_CHANNEL
        git clone --depth=1 --branch "$branch" \
            https://gitlab.postmarketos.org/postmarketOS/pmaports.git "$aports"
    fi

    log "Installing SM-X700 overlay packages into $aports"
    "$REPO_ROOT/device/pmaports/install-to-pmaports.sh" "$aports"

    log "Updating package checksums"
    pmbootstrap checksum hexagonrpcd linux-postmarketos-qcom-sm8450 device-samsung-gts8wifi

    log "Configuring pmbootstrap for samsung-gts8wifi (UI=$PMOS_UI, init=$PMOS_INIT)"
    pmbootstrap config device samsung-gts8wifi
    pmbootstrap config ui "$PMOS_UI"
    pmbootstrap config user "$PMOS_USER"
    pmbootstrap config hostname "$PMOS_HOSTNAME"
    if [ "$PMOS_INIT" = systemd ]; then
        pmbootstrap config systemd always >/dev/null 2>&1 || true
    else
        pmbootstrap config systemd never >/dev/null 2>&1 || true
    fi
    ok "pmbootstrap configured (work=$pmb_work, aports=$aports)"
}

cmd_pmos_packages() {
    cmd_pmos_setup
    log "Building overlay packages via pmbootstrap"
    pmbootstrap build hexagonrpcd linux-postmarketos-qcom-sm8450 device-samsung-gts8wifi
    ok "Overlay packages built"
}

cmd_pmos_rootfs() {
    command -v pmbootstrap >/dev/null 2>&1 || die "pmbootstrap not found in PATH"
    command -v img2simg >/dev/null 2>&1 || die "img2simg not found in PATH (install android-sdk-libsparse-utils / android-tools)"

    cmd_pmos_setup

    local install_args=()
    if [ -n "$PMOS_PASSWORD" ]; then
        install_args+=(--password "$PMOS_PASSWORD")
    fi
    install_args+=("$@")

    log "Running pmbootstrap install (single image for USERDATA — NOT --split)"
    pmbootstrap install "${install_args[@]}"

    log "Exporting postmarketOS image"
    pmbootstrap export

    local exported=/tmp/postmarketOS-export/samsung-gts8wifi.img
    [ -f "$exported" ] || die "Expected exported image not found at $exported"

    local out_dir=$WORK_DIR/out
    mkdir -p "$out_dir"
    log "Converting raw rootfs image to Android sparse format for Heimdall"
    img2simg "$exported" "$out_dir/userdata-sparse.img"
    ( cd "$out_dir" && sha256sum userdata-sparse.img > userdata-sparse.img.sha256 )
    ok "Built $out_dir/userdata-sparse.img"
}

cmd_boot() {
    local boot_dir= stock_ramdisk= stock_fdt=$STOCK_FDT fw_dir= with_fw=0
    local out_dir=$WORK_DIR/out/boot
    local append=$APPEND_BOOTARGS
    local debug_initramfs=$DEBUG_INITRAMFS
    local kernel_img= dtb_file=
    local extra_args=()

    while [ $# -gt 0 ]; do
        case $1 in
            --boot) boot_dir=$2; shift 2 ;;
            --stock-ramdisk) stock_ramdisk=$2; shift 2 ;;
            --stock-fdt) stock_fdt=$2; shift 2 ;;
            --firmware) fw_dir=$2; shift 2 ;;
            --with-firmware) with_fw=1; shift ;;
            --kernel-image) kernel_img=$2; shift 2 ;;
            --dtb) dtb_file=$2; shift 2 ;;
            --debug-initramfs) debug_initramfs=1; shift ;;
            --append-bootargs) append=$2; shift 2 ;;
            --out) out_dir=$2; shift 2 ;;
            --extra-initramfs|--uniloader-src) extra_args+=("$1" "$2"); shift 2 ;;
            *) die "unknown option for boot: $1" ;;
        esac
    done

    if [ -z "$boot_dir" ]; then
        if boot_dir=$(pmos_chroot_boot_dir); then
            log "Using pmbootstrap chroot boot dir: $boot_dir"
        elif [ -d "$WORK_DIR/tablet-boot" ]; then
            boot_dir=$WORK_DIR/tablet-boot
            log "Using cached tablet boot dir: $boot_dir"
        else
            die "No /boot directory found. Run './build.sh pmos-rootfs', './build.sh pull-boot', or pass --boot DIR"
        fi
    fi

    stock_ramdisk=$(resolve_stock_ramdisk "$stock_ramdisk")

    if [ "$with_fw" = 1 ] && [ -z "$fw_dir" ]; then
        fw_dir=$WORK_DIR/firmware/stage
        [ -d "$fw_dir" ] || die "Staged firmware not found at $fw_dir (run './build.sh stage-firmware' first)"
    fi

    local cmd=(
        "$REPO_ROOT/boot/build-from-pmos.sh"
        --boot "$boot_dir"
        --stock-ramdisk "$stock_ramdisk"
        --out "$out_dir"
    )
    [ -n "$stock_fdt" ] && cmd+=(--stock-fdt "$stock_fdt")
    [ -n "$fw_dir" ] && cmd+=(--firmware "$fw_dir")
    [ -n "$kernel_img" ] && cmd+=(--kernel-image "$kernel_img")
    [ -n "$dtb_file" ] && cmd+=(--dtb "$dtb_file")
    [ "$debug_initramfs" = 1 ] && cmd+=(--debug-initramfs)
    [ -n "$append" ] && cmd+=(--append-bootargs "$append")
    [ "${#extra_args[@]}" -gt 0 ] && cmd+=("${extra_args[@]}")

    log "Assembling boot.img -> $out_dir/boot.img"
    "${cmd[@]}"
    ok "Flashable boot image ready: $out_dir/boot.img"
}

cmd_dev_boot() {
    local initramfs_override= with_fw=0 push_mods=0
    local out_dir=$WORK_DIR/out/boot
    local append=$APPEND_BOOTARGS
    local debug_initramfs=$DEBUG_INITRAMFS
    local kernel_args=()

    while [ $# -gt 0 ]; do
        case $1 in
            --initramfs) initramfs_override=$2; shift 2 ;;
            --debug) kernel_args+=(--debug); shift ;;
            --dtb-only) kernel_args+=(--dtb-only); shift ;;
            --no-modules) kernel_args+=(--no-modules); shift ;;
            --push-modules) push_mods=1; shift ;;
            --clean) kernel_args+=(--clean); shift ;;
            --reconfig) kernel_args+=(--reconfig); shift ;;
            --with-firmware) with_fw=1; shift ;;
            --debug-initramfs) debug_initramfs=1; shift ;;
            --append-bootargs) append=$2; shift 2 ;;
            --out) out_dir=$2; shift 2 ;;
            *) die "unknown option for dev-boot: $1" ;;
        esac
    done

    cmd_kernel "${kernel_args[@]}"

    local kout=$REPO_ROOT/kernel/work/out
    local kimage=$kout/Image
    local kdtb=$kout/sm8450-samsung-gts8wifi.dtb
    [ -f "$kimage" ] || die "Kernel Image missing at $kimage (omit --dtb-only on first build)"
    [ -f "$kdtb" ] || die "Kernel DTB missing at $kdtb"

    local boot_dir= tmp_boot=
    if [ -n "$initramfs_override" ]; then
        [ -f "$initramfs_override" ] || die "initramfs not found: $initramfs_override"
        tmp_boot=$(mktemp -d)
        trap 'rm -rf "$tmp_boot"' RETURN
        ln -s "$(cd "$(dirname "$initramfs_override")" && pwd)/$(basename "$initramfs_override")" \
            "$tmp_boot/initramfs"
        boot_dir=$tmp_boot
    elif [ -f "$WORK_DIR/tablet-boot/initramfs" ]; then
        boot_dir=$WORK_DIR/tablet-boot
        log "Reusing tablet initramfs from $boot_dir/initramfs"
    elif boot_dir=$(pmos_chroot_boot_dir) && [ -f "$boot_dir/initramfs" ]; then
        log "Reusing pmbootstrap initramfs from $boot_dir/initramfs"
    else
        die "No base initramfs found. Pass --initramfs FILE, or run './build.sh pull-boot' / './build.sh pmos-rootfs' once."
    fi

    local boot_args=(
        --boot "$boot_dir"
        --kernel-image "$kimage"
        --dtb "$kdtb"
        --out "$out_dir"
    )
    [ "$with_fw" = 1 ] && boot_args+=(--with-firmware)
    [ "$debug_initramfs" = 1 ] && boot_args+=(--debug-initramfs)
    [ -n "$append" ] && boot_args+=(--append-bootargs "$append")

    cmd_boot "${boot_args[@]}"

    if [ "$push_mods" = 1 ]; then
        cmd_push_modules
    elif [ -f "$kout/kernel-modules.tar.gz" ]; then
        log "Kernel modules staged at $kout/kernel-modules.tar.gz (includes novatek-nvt-ts.ko)."
        log "Sync them to the tablet before rebooting: ./build.sh push-modules --host user@<tablet-ip>"
    fi
}

cmd_pull_boot() {
    local host=$TABLET_HOST
    local boot_args=()
    while [ $# -gt 0 ]; do
        case $1 in
            --host) host=$2; shift 2 ;;
            *) boot_args+=("$1"); shift ;;
        esac
    done
    [ -n "$host" ] || die "Set TABLET_HOST in build.conf or pass --host user@<tablet-ip>"

    local dest=$WORK_DIR/tablet-boot
    mkdir -p "$dest"
    log "Pulling /boot from $host -> $dest"
    if command -v rsync >/dev/null 2>&1; then
        rsync -av --delete "$host:/boot/" "$dest/"
    else
        rm -rf "$dest"
        scp -r "$host:/boot" "$dest"
    fi
    cmd_boot --boot "$dest" "${boot_args[@]}"
}

cmd_all() {
    log "Starting end-to-end SM-X700 postmarketOS build"
    local stock_ramdisk
    stock_ramdisk=$(resolve_stock_ramdisk)
    ok "Stock ramdisk ready: $stock_ramdisk"

    cmd_pmos_rootfs "$@"

    local boot_args=(--stock-ramdisk "$stock_ramdisk")
    if [ -d "$WORK_DIR/firmware/stage" ]; then
        log "Detected staged firmware at $WORK_DIR/firmware/stage; embedding in first-boot initramfs"
        boot_args+=(--firmware "$WORK_DIR/firmware/stage")
    elif [ -d "$WORK_DIR/firmware/apnhlos/image" ] && [ -n "$LINUX_FIRMWARE_DIR" ] && [ -d "$LINUX_FIRMWARE_DIR" ]; then
        cmd_stage_firmware
        boot_args+=(--firmware "$WORK_DIR/firmware/stage")
    fi

    cmd_boot "${boot_args[@]}"

    cat <<EOF

========================================================================
Build complete! Flashable artifacts:
  USERDATA: $WORK_DIR/out/userdata-sparse.img
  BOOT:     $WORK_DIR/out/boot/boot.img

Next steps (in Samsung Download Mode):
  heimdall flash --USERDATA "$WORK_DIR/out/userdata-sparse.img"
  # Re-enter Download Mode (or usbreset 04e8:685d), then:
  heimdall flash --BOOT "$WORK_DIR/out/boot/boot.img"

After first boot on the tablet:
  sudo gts8wifi-firmware-setup
Then pull the updated /boot and rebuild boot.img:
  ./build.sh pull-boot --host user@<tablet-ip>
========================================================================
EOF
}

cmd_clean() {
    log "Cleaning build outputs (keeping work/cache and extracted firmware)"
    rm -rf "$WORK_DIR/out" "$REPO_ROOT/kernel/work/out"
    ok "Clean complete"
}

cmd_distclean() {
    log "Removing all work directories ($WORK_DIR and $REPO_ROOT/kernel/work)"
    rm -rf "$WORK_DIR" "$REPO_ROOT/kernel/work"
    ok "Distclean complete"
}

# ---- Dispatch ----
cmd=${1:-help}
[ $# -gt 0 ] && shift || true

case $cmd in
    help|-h|--help)   cmd_help ;;
    init-config)      cmd_init_config "$@" ;;
    doctor)           cmd_doctor "$@" ;;
    extract-ramdisk)  cmd_extract_ramdisk "$@" ;;
    extract-firmware) cmd_extract_firmware "$@" ;;
    stage-firmware)   cmd_stage_firmware "$@" ;;
    kernel)           cmd_kernel "$@" ;;
    modules)          cmd_modules "$@" ;;
    push-modules)     cmd_push_modules "$@" ;;
    touch-diag)       cmd_touch_diag "$@" ;;
    pmos-setup)       cmd_pmos_setup "$@" ;;
    pmos-packages)    cmd_pmos_packages "$@" ;;
    pmos-rootfs)      cmd_pmos_rootfs "$@" ;;
    boot)             cmd_boot "$@" ;;
    dev-boot)         cmd_dev_boot "$@" ;;
    pull-boot)        cmd_pull_boot "$@" ;;
    all)              cmd_all "$@" ;;
    clean)            cmd_clean "$@" ;;
    distclean)        cmd_distclean "$@" ;;
    *)                err "Unknown command: $cmd"; echo ""; cmd_help; exit 2 ;;
esac
