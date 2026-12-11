#!/usr/bin/env bash
# Run build commands inside the sm-x700-linux-pmos Docker/Podman container.
#   ./docker/run.sh [--build-only] [--rebuild] [command...]
#
# Preserves host UID:GID so build artifacts in work/ and kernel/work/ are owned by you.
# External paths set in build.conf (FIRMWARE_DIR, STOCK_RAMDISK, STOCK_FDT, LINUX_FIRMWARE_DIR)
# are automatically bind-mounted read-only at the same path inside the container.
# Set DOCKER_PRIVILEGED=1 if running pmbootstrap chroots inside the container.
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)

ENGINE=${CONTAINER_ENGINE:-}
if [ -z "$ENGINE" ]; then
    if command -v docker >/dev/null 2>&1; then
        ENGINE=docker
    elif command -v podman >/dev/null 2>&1; then
        ENGINE=podman
    else
        echo "error: neither docker nor podman found in PATH" >&2
        exit 1
    fi
fi

IMAGE=${DOCKER_IMAGE:-sm-x700-linux-pmos-builder:latest}
BUILD_ONLY=0
REBUILD=0

while [ $# -gt 0 ]; do
    case $1 in
        --build-only) BUILD_ONLY=1; shift ;;
        --rebuild) REBUILD=1; shift ;;
        -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
        *) break ;;
    esac
done

if [ "$BUILD_ONLY" = 1 ] || [ "$REBUILD" = 1 ] || ! "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "==> Building container image $IMAGE ($ENGINE)"
    "$ENGINE" build -t "$IMAGE" -f "$HERE/Dockerfile" "$REPO_ROOT"
    [ "$BUILD_ONLY" = 1 ] && exit 0
fi

# Collect external paths from build.conf and environment so they are visible inside the container
declare -A MOUNTED=()
MOUNTS=(-v "$REPO_ROOT:/workspace")

maybe_mount_ro() {
    local p=$1
    [ -n "$p" ] || return 0
    [ -e "$p" ] || return 0
    local abs
    if [ -d "$p" ]; then
        abs=$(cd "$p" && pwd)
    else
        abs="$(cd "$(dirname "$p")" && pwd)/$(basename "$p")"
    fi
    # Skip paths already inside the repo mount
    case $abs in
        "$REPO_ROOT"|"$REPO_ROOT"/*) return 0 ;;
    esac
    if [ -z "${MOUNTED[$abs]:-}" ]; then
        MOUNTS+=(-v "$abs:$abs:ro")
        MOUNTED[$abs]=1
    fi
}

BUILD_CONF=${BUILD_CONF:-$REPO_ROOT/build.conf}
if [ -f "$BUILD_CONF" ]; then
    # Read paths in a subshell to avoid polluting this script's env
    while IFS= read -r ext_path; do
        maybe_mount_ro "$ext_path"
    done < <(
        bash -c '
            source "$1" 2>/dev/null || true
            for v in FIRMWARE_DIR STOCK_RAMDISK STOCK_FDT LINUX_FIRMWARE_DIR; do
                printf "%s\n" "${!v:-}"
            done
        ' _ "$BUILD_CONF"
    )
fi

for v in FIRMWARE_DIR STOCK_RAMDISK STOCK_FDT LINUX_FIRMWARE_DIR; do
    maybe_mount_ro "${!v:-}"
done

RUN_ARGS=(run --rm --init)
if [ -t 0 ] && [ -t 1 ]; then
    RUN_ARGS+=(-it)
fi

if [ "${DOCKER_PRIVILEGED:-0}" = 1 ]; then
    RUN_ARGS+=(--privileged)
else
    RUN_ARGS+=(--user "$(id -u):$(id -g)")
fi

RUN_ARGS+=(
    -w /workspace
    -e HOME=/tmp
    "${MOUNTS[@]}"
)

# Forward common build overrides if set in the host environment
for v in DEBUG DEBUG_INITRAMFS APPEND_BOOTARGS FIRMWARE_DIR STOCK_RAMDISK \
         STOCK_FDT LINUX_FIRMWARE_DIR TABLET_HOST BUILD_DATE CACHE_DIR \
         WORK_DIR CROSS_COMPILE KEEP_SRC RECONFIG CLEAN DTB_ONLY MODULES \
         PMOS_CHANNEL PMOS_UI PMOS_INIT PMOS_USER PMOS_HOSTNAME PMOS_PASSWORD; do
    if [ "${!v+x}" = x ]; then
        RUN_ARGS+=(-e "$v")
    fi
done

if [ $# -eq 0 ]; then
    set -- bash
fi

exec "$ENGINE" "${RUN_ARGS[@]}" "$IMAGE" "$@"
