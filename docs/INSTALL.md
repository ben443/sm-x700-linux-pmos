# Installing

The tablet boots Samsung's bootloader (ABL) -> **uniLoader** in the BOOT partition (carrying
our kernel, DTB and initramfs) -> postmarketOS on the USERDATA partition. Android, recovery
and the stock firmware partitions are not touched; flashing stock firmware with Odin brings
Android back.

**Warning:** writing USERDATA erases all Android data. The bootloader must be unlocked
(OEM unlock), which also wipes the device.

## What you need

- A Linux PC with `pmbootstrap` (3.x), `heimdall`, an aarch64 cross compiler
  (`aarch64-linux-gnu-gcc`), `git`, `python3`, `mtools`, `lz4`, `dtc`/`fdtput`/`fdtget`,
  `mkbootimg`, and `img2simg` (`android-sdk-libsparse-utils` / `android-tools`).
  Run `make doctor` to check what is installed and get copy-pasteable install commands for
  your distro.
  - Alternatively, build the kernel, `boot.img`, and ramdisk extraction inside Docker with
    zero host toolchain setup (`make docker-image && make docker-doctor`; see
    [Containerized builds](#containerized-builds) below).
- Samsung's firmware for your tablet (unzipped `AP_*.tar.md5` / `BL_*.tar.md5`, e.g. from
  samfw.com), for the stock boot ramdisk that ABL insists on.

## Streamlined build (recommended)

Configure local paths once, verify dependencies, and run the end-to-end build:

```sh
make init-config          # creates build.conf (gitignored); set FIRMWARE_DIR=...
make doctor               # checks toolchain, pmbootstrap 3.x, and inputs
make all                  # extracts stock ramdisk -> pmOS rootfs -> audited boot.img
```

This produces:
- `work/out/userdata-sparse.img` (already converted with `img2simg` for Heimdall)
- `work/out/boot/boot.img` (statically audited with `boot/audit-boot-layout.py`)

You can also run each stage individually:
- `make extract-ramdisk` — fast (~2 s) extraction of `work/firmware/stock-boot/ramdisk` only
- `make pmos-setup` — clones pmaports (if needed), installs the 3 overlay packages, runs
  `pmbootstrap checksum`, and configures `samsung-gts8wifi` (no double `pmbootstrap init`)
- `make pmos-rootfs` — runs `pmbootstrap install`, `pmbootstrap export`, and `img2simg`
- `make boot` — assembles and audits `work/out/boot/boot.img` (caching upstream `uniLoader`)

With the Plasma UI, `device-samsung-gts8wifi-plasma` comes along automatically: on-screen
keyboard (Plasma Keyboard, enabled in `/etc/xdg/kwinrc`), Dolphin, Ark, Konsole, Kate,
Okular, Gwenview, Spectacle, KCalc, Haruna, Elisa, Chromium, Discover + Flatpak, System
Monitor, Filelight, Partition Manager, KDE Connect, file thumbnailers, exFAT/NTFS tools. To
drop them, run `sudo apk del device-samsung-gts8wifi-plasma` on the tablet (apps you also
added yourself stay).

## Manual build steps (under the hood)

If you prefer running the underlying tools directly instead of `make all`:

```sh
tools/extract-firmware.sh --ramdisk-only /path/to/firmware work/firmware

pmbootstrap init                                  # channel edge; any device for now
device/pmaports/install-to-pmaports.sh "$(pmbootstrap config aports)"
pmbootstrap checksum hexagonrpcd linux-postmarketos-qcom-sm8450 device-samsung-gts8wifi
pmbootstrap init                                  # vendor samsung, device gts8wifi,
                                                  # init systemd, UI plasma-desktop
pmbootstrap install --password <pw>               # NOT --split: pmOS_boot and pmOS_root
                                                  # both live inside USERDATA
pmbootstrap export                                # -> /tmp/postmarketOS-export/
img2simg /tmp/postmarketOS-export/samsung-gts8wifi.img work/out/userdata-sparse.img

boot/build-from-pmos.sh \
    --boot "$(pmbootstrap config work)/chroot_rootfs_samsung-gts8wifi/boot" \
    --stock-ramdisk work/firmware/stock-boot/ramdisk --out work/out/boot
```

The DTS finds the root filesystem by its `pmOS_root` label. To pin this install's UUIDs
instead, pass `APPEND_BOOTARGS="pmos_boot_uuid=... pmos_root_uuid=..."` to `make boot`
(or `--append-bootargs` to `boot/build-from-pmos.sh`).

## Flash

Enter Download Mode (power off; hold Volume Up + Volume Down while plugging in USB), then:

```sh
heimdall flash --USERDATA work/out/userdata-sparse.img
# re-enter Download Mode, then
heimdall flash --BOOT work/out/boot/boot.img
```

If heimdall fails to authenticate, reset the USB device first (`usbreset 04e8:685d`) or
re-enter Download Mode; each flash needs a fresh session.

## First boot: device firmware

The first boot has display, touch, Wi-Fi (2.4 GHz), USB and charging, but no GPU
acceleration, audio or sensors: those need firmware signed for this device. Connect to Wi-Fi,
then on the tablet:

```sh
sudo gts8wifi-firmware-setup
```

It copies the GPU zap shader and the audio/sensor DSP images from the `apnhlos` partition,
Samsung's Wi-Fi firmware and board data (5 GHz) and the sensor configuration from `vendor`
(inside `super`: mapped read-only with device-mapper and read by `f2fs_extract.py`, since
Samsung's F2FS uses compression), seeds the sensor registry from `persist`, and rebuilds the
initramfs. Nothing on those partitions is modified.

The initramfs lives inside the boot image, so pull `/boot` from the tablet, rebuild `boot.img`,
and flash it once more:

```sh
make pull-boot TABLET_HOST=user@<tablet>
heimdall flash --BOOT work/out/boot/boot.img
```

Alternative without the round trip: extract and stage firmware on the PC before running
`make all` (`make extract-firmware && make stage-firmware` with `LINUX_FIRMWARE_DIR` set in
`build.conf`). `make all` automatically embeds `work/firmware/stage` when present. Wi-Fi
5 GHz and sensors still need `gts8wifi-firmware-setup --apnhlos ... --vendor ...` on the
tablet.

## Updating & fast development loops

- **After `apk upgrade` on the tablet (from PC):**
  `make pull-boot TABLET_HOST=user@<tablet>` pulls `/boot` over SSH and rebuilds
  `work/out/boot/boot.img`.
- **On the tablet itself (no PC needed):**
  See [docs/ON-DEVICE-BOOT.md](ON-DEVICE-BOOT.md) for `tools/gts8wifi-boot-update` and the
  `boot-deploy` / `mkinitfs` integration design.
- **Fast kernel + modules + DTB iteration (skips `pmbootstrap`):**
  `make dev-boot` incrementally rebuilds the kernel **and its loadable modules** (including
  `novatek-nvt-ts.ko` for the NT36523 touchscreen), stages them into
  `kernel/work/out/modules/` + `kernel/work/out/kernel-modules.tar.gz`, and packs
  `work/out/boot/boot.img` with your existing `work/tablet-boot/initramfs` (or pmbootstrap's
  chroot initramfs). Sync the matching modules to the tablet with:
  ```sh
  make push-modules TABLET_HOST=user@<tablet>
  ```
  (or pass `--push-modules` directly to `./build.sh dev-boot`). Pass `MODULES=0` / `--no-modules`
  for Image-only compiles, `make modules` to build/stage only modules, or `make dtb` for DTB-only
  checks.
- **Touchscreen troubleshooting:**
  Run `make touch-diag TABLET_HOST=user@<tablet>` (or `sudo gts8wifi-touch-diag --reload` on the
  tablet) to verify `novatek-nvt-ts.ko`, `modules.alias`, I2C `8-0001` binding, IRQ 46, and
  `dmesg` probe logs.

## Containerized builds

To build without installing the cross-compiler, `dtc`, `mkbootimg`, or `mtools` on your host:

```sh
make docker-image             # builds Ubuntu 24.04 image with toolchain + tools + pmbootstrap 3.x
make docker-doctor            # verify container environment
make docker-extract-ramdisk   # auto-mounts FIRMWARE_DIR from build.conf read-only
make docker-kernel            # builds Image, DTB, and kernel-modules.tar.gz
make docker-modules           # builds & stages only kernel modules
make docker-dev-boot          # fast kernel + modules + boot.img rebuild inside container
make docker-shell             # interactive shell with repo at /workspace
```

Containers run with your host `UID:GID` so generated files in `work/` stay owned by you. For
running `pmbootstrap` chroots inside Docker, pass `DOCKER_PRIVILEGED=1 ./docker/run.sh ./build.sh pmos-rootfs`
(or run `pmbootstrap` natively on Linux, since it already isolates builds in Alpine chroots).

## pmbootstrap: "umount: ... target is busy"

Sandboxed desktop apps (browsers, Discord, Signal, Flatpak) copy pmbootstrap's chroot mounts
into their own namespaces when they start, so pmbootstrap's unmount fails. Close them during
pmbootstrap runs, or detach everything and retry:

```sh
grep -o " $(pmbootstrap config work)[^ ]*" /proc/mounts | sort -r | xargs -r -n1 sudo umount -l
pmbootstrap shutdown
```

## Debugging

- `APPEND_BOOTARGS="earlycon=qcom_geni,0x0099c000 loglevel=7 ignore_loglevel" make boot`
  for a verbose boot, plus `oops=panic panic=0 nokaslr` to freeze on the first oops with a
  decodable trace.
- `make kernel-debug` (or `DEBUG=1 make dev-boot`) adds hung-task/lockup detectors and the
  DRM panic screen.
- `DEBUG_INITRAMFS=1 make boot` appends `boot/initramfs-extras/usb-debug-tree` (USB network
  + sshd at `user@172.16.42.1` inside the initramfs) for when the rootfs does not come up.
- `tools/sys-pm-vx`: names the RPMh voters that keep the SoC out of CX collapse in suspend.
