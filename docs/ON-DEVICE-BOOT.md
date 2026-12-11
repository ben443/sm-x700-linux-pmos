# On-device `uniLoader` rebuilds and `boot-deploy` integration

Today, `apk upgrade` updates `/boot/vmlinuz`, `/boot/dtbs/...`, and `/boot/initramfs` on the
tablet, but Samsung's ABL boots the `BOOT` partition (`/dev/disk/by-partlabel/boot`), which must
contain **uniLoader** (with `Image`, DTB, and `initramfs` compiled directly into it) wrapped in an
Android v4 boot image carrying Samsung's stock ramdisk.

This document covers:
1. How to rebuild (and optionally flash) `boot.img` directly on the tablet today with
   [`tools/gts8wifi-boot-update`](../tools/gts8wifi-boot-update).
2. How to package `uniLoader` for postmarketOS and integrate it with `mkinitfs` / `boot-deploy`
   for automatic updates.

---

## Why standard `boot-deploy` is not enough

postmarketOS's `boot-deploy` knows how to run `mkbootimg` on a kernel + initramfs + DTB, but on
the Galaxy Tab S8 (SM-X700):

- ABL overlays and corrupts any DTB passed via Android boot headers, so the kernel cannot be
  booted directly as an Android boot image payload.
- Instead, `uniLoader` compiles `blob/Image`, `blob/dtb`, and `blob/ramdisk` directly into its
  binary (`.incbin`) at link time, and `mkbootimg` wraps `uniLoader` as `--kernel` alongside
  Samsung's unmodified stock ramdisk as `--ramdisk`.
- Because `uniLoader` relocates itself to `0xb2400000`, places the kernel at `0x80ba00000`, and
  places the initramfs at `0xb6915000`, any growth in kernel or initramfs size must be checked by
  `boot/audit-boot-layout.py` against DT memory reservations **before** flashing.

---

## 1. Rebuilding `boot.img` on the tablet today

[`tools/gts8wifi-boot-update`](../tools/gts8wifi-boot-update) runs natively on `aarch64`
postmarketOS (no cross-compiler needed).

### One-time prerequisites on the tablet

```sh
sudo apk add build-base dtc mkbootimg python3 git patch file bash
```

Clone this repository onto the tablet (e.g., `/opt/sm-x700-linux-pmos`), or copy `boot/`,
`kernel/versions.env`, and `tools/{gts8wifi-boot-update,unpack-boot-ramdisk.py}` to the tablet.

### Build & audit only (safe dry run — default)

```sh
sudo /opt/sm-x700-linux-pmos/tools/gts8wifi-boot-update
```

What it does:
1. On first run, automatically extracts Samsung's stock ramdisk straight from the currently flashed
   `/dev/disk/by-partlabel/boot` into `/var/lib/gts8wifi/stock-boot-ramdisk` (using
   `tools/unpack-boot-ramdisk.py`). You do not need to copy `AP_*.tar.md5` onto the tablet.
2. Builds `uniLoader` natively (`CROSS_COMPILE=""`) from `/boot/vmlinuz`,
   `/boot/dtbs/qcom/sm8450-samsung-gts8wifi.dtb`, and `/boot/initramfs`, caching the upstream
   `uniLoader` git repo in `/var/lib/gts8wifi/cache/uniLoader.git`.
3. Runs `boot/audit-boot-layout.py` using native `nm` and aborts if any overlap or alignment
   violation is found.
4. Writes `/var/lib/gts8wifi/boot-out/boot.img` and verifies the `ANDROID!` magic.

### Build, audit, back up, and flash to `BOOT`

```sh
sudo /opt/sm-x700-linux-pmos/tools/gts8wifi-boot-update --flash
```

Before overwriting `/dev/disk/by-partlabel/boot`, it:
- Verifies `boot.img` size fits inside the `boot` partition (`blockdev --getsize64`).
- Backs up the existing `boot` partition to `/var/lib/gts8wifi/boot-backup-<timestamp>.img`.
- Prompts you to type `FLASH` (skip with `--yes`).
- Writes with `dd ... conv=fsync` and reads back the written bytes to verify the SHA-256 hash.

> **Safety warning:** The SM-X700 has a single `boot` partition (no A/B `boot_a`/`boot_b` slots).
> Always keep a known-good `boot.img` on your PC so you can recover via Samsung Download Mode
> (`Volume Up + Volume Down` while plugging in USB) and `heimdall flash --BOOT good-boot.img`.

---

## 2. Roadmap: packaging & `boot-deploy` / `mkinitfs` integration

To make `apk upgrade` update the `BOOT` partition automatically without a git checkout on the
tablet, three small pieces are needed in `device/pmaports/`:

### A. Package pre-patched `uniLoader` source (`uniloader-samsung-gts8wifi`)

Create a small aport in `device/pmaports/uniloader-samsung-gts8wifi/APKBUILD` that fetches
upstream `uniLoader` at `UNILOADER_COMMIT` (`a3933a2`), applies
`boot/uniloader/0001-add-samsung-gts8wifi.patch`, and installs the patched source tree to
`/usr/src/uniloader/` (and `boot/audit-boot-layout.py` + `tools/unpack-boot-ramdisk.py` +
`tools/gts8wifi-boot-update` under `/usr/libexec/gts8wifi/`).

Why ship the patched source instead of a prebuilt binary? Because `uniLoader` embeds `blob/Image`,
`blob/dtb`, and `blob/ramdisk` at compile/link time — every kernel or initramfs change requires
re-linking `uniLoader` (which takes ~2 seconds natively on the Snapdragon 8 Gen 1).

### B. Preserve the stock ramdisk during `gts8wifi-firmware-setup`

In `device/pmaports/device-samsung-gts8wifi/gts8wifi-firmware-setup`, add a one-time extraction
of `/var/lib/gts8wifi/stock-boot-ramdisk` from `/dev/disk/by-partlabel/boot` (using
`unpack-boot-ramdisk.py`), so the stock ramdisk is cached right alongside the DSP/GPU/Wi-Fi
firmware.

### C. Hook into `mkinitfs` / `boot-deploy`

postmarketOS runs `mkinitfs` -> `boot-deploy` on every kernel/initramfs package trigger. Two
clean integration options exist:

1. **Opt-in `boot-deploy` post-hook (recommended first step):**
   Install a hook script (or `apk` trigger / `mkinitfs` post-hook) that calls:
   ```sh
   /usr/libexec/gts8wifi/gts8wifi-boot-update \
       --uniloader-src /usr/src/uniloader \
       --boot /boot \
       --out /boot/uniloader
   ```
   - Initially run **without `--flash`** (or gated behind `AUTO_FLASH_BOOT=1` in
     `/etc/gts8wifi-boot.conf`), printing a reminder to run `sudo gts8wifi-boot-update --flash`
     or flashing automatically only after the user opts in.
   - Keep `deviceinfo_generate_bootimg="false"` once the hook owns `boot.img` generation so
     `boot-deploy` doesn't waste time generating an unusable raw boot image.
2. **Upstream `boot-deploy` `uniLoader` support:**
   Extend `boot-deploy` with a `deviceinfo_generate_uniloader="true"` path (or custom
   `boot-deploy` hook) that invokes `uniloader` + `audit-boot-layout.py` + `mkbootimg` and
   flashes `deviceinfo_flash_heimdall_partition_kernel` only when running on-device (not inside
   `pmbootstrap install` chroots, where `/dev/disk/by-partlabel/boot` does not exist).
