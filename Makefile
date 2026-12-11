# Makefile for Linux (postmarketOS) on the Samsung Galaxy Tab S8 (SM-X700).
# Delegates build logic to ./build.sh and containerized runs to ./docker/run.sh.

SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help init-config doctor \
        extract-ramdisk extract-firmware stage-firmware \
        kernel kernel-debug dtb modules push-modules touch-diag \
        pmos-setup pmos-packages pmos-rootfs boot dev-boot pull-boot all \
        docker-image docker-shell docker-doctor docker-kernel docker-modules docker-boot \
        docker-dev-boot docker-extract-ramdisk docker-extract-firmware \
        clean distclean

help: ## Show this help message
	@printf '\033[1mSM-X700 (gts8wifi) postmarketOS Build System\033[0m\n\n'
	@printf 'Usage: make <target> [VAR=value ...]\n\n'
	@printf '\033[1mSetup & Diagnostics:\033[0m\n'
	@printf '  %-24s %s\n' 'init-config' 'Create build.conf from build.conf.example'
	@printf '  %-24s %s\n' 'doctor' 'Verify host toolchain, versions.env, and inputs'
	@printf '\n\033[1mFirmware Extraction:\033[0m\n'
	@printf '  %-24s %s\n' 'extract-ramdisk' 'Fast extraction of stock-boot/ramdisk from FIRMWARE_DIR'
	@printf '  %-24s %s\n' 'extract-firmware' 'Full extraction (ramdisk + apnhlos + vendor) from FIRMWARE_DIR'
	@printf '  %-24s %s\n' 'stage-firmware' 'Stage GPU/audio/sensor initramfs trees (needs LINUX_FIRMWARE_DIR)'
	@printf '\n\033[1mKernel, Modules & Fast Dev Loops:\033[0m\n'
	@printf '  %-24s %s\n' 'kernel' 'Incremental, patch-aware build of Image + DTB + modules'
	@printf '  %-24s %s\n' 'kernel-debug' 'Build kernel + modules with x700-debug.config merged'
	@printf '  %-24s %s\n' 'modules' 'Build & stage kernel modules (including novatek-nvt-ts.ko)'
	@printf '  %-24s %s\n' 'push-modules' 'Push staged kernel modules to TABLET_HOST & run depmod'
	@printf '  %-24s %s\n' 'dtb' 'Rebuild only sm8450-samsung-gts8wifi.dtb'
	@printf '  %-24s %s\n' 'dev-boot' 'Rebuild kernel + modules + assemble boot.img with existing initramfs'
	@printf '  %-24s %s\n' 'pull-boot' 'Pull /boot from TABLET_HOST via SSH and rebuild boot.img'
	@printf '  %-24s %s\n' 'touch-diag' 'Run NT36523 touchscreen diagnostics on TABLET_HOST over SSH'
	@printf '\n\033[1mpostmarketOS Full Build:\033[0m\n'
	@printf '  %-24s %s\n' 'pmos-setup' 'Init pmaports, install overlay packages, checksum & configure'
	@printf '  %-24s %s\n' 'pmos-packages' 'Build hexagonrpcd, kernel, and device packages in pmbootstrap'
	@printf '  %-24s %s\n' 'pmos-rootfs' 'Build & export sparse work/out/userdata-sparse.img'
	@printf '  %-24s %s\n' 'boot' 'Assemble audited work/out/boot/boot.img'
	@printf '  %-24s %s\n' 'all' 'End-to-end build: extract-ramdisk -> pmos-rootfs -> boot'
	@printf '\n\033[1mDocker Containerized Builds:\033[0m\n'
	@printf '  %-24s %s\n' 'docker-image' 'Build the x700-builder container image'
	@printf '  %-24s %s\n' 'docker-doctor' 'Run doctor inside the build container'
	@printf '  %-24s %s\n' 'docker-kernel' 'Build kernel + DTB + modules inside the container'
	@printf '  %-24s %s\n' 'docker-modules' 'Build & stage kernel modules inside the container'
	@printf '  %-24s %s\n' 'docker-boot' 'Assemble boot.img inside the container'
	@printf '  %-24s %s\n' 'docker-dev-boot' 'Fast kernel + modules + boot.img dev loop inside container'
	@printf '  %-24s %s\n' 'docker-extract-ramdisk' 'Extract stock-boot/ramdisk inside the container'
	@printf '  %-24s %s\n' 'docker-extract-firmware' 'Full firmware extraction inside the container'
	@printf '  %-24s %s\n' 'docker-shell' 'Open an interactive shell inside the build container'
	@printf '\n\033[1mCleanup:\033[0m\n'
	@printf '  %-24s %s\n' 'clean' 'Remove build outputs (keeps caches & extracted firmware)'
	@printf '  %-24s %s\n' 'distclean' 'Remove all work/ and kernel/work/ directories'
	@printf '\n\033[1mCommon overrides:\033[0m\n'
	@printf '  DEBUG=1 MODULES=0 DEBUG_INITRAMFS=1 APPEND_BOOTARGS="..." FIRMWARE_DIR=... TABLET_HOST=...\n'

init-config:
	@./build.sh init-config

doctor:
	@./build.sh doctor

extract-ramdisk:
	@./build.sh extract-ramdisk

extract-firmware:
	@./build.sh extract-firmware

stage-firmware:
	@./build.sh stage-firmware

kernel:
	@./build.sh kernel

kernel-debug:
	@DEBUG=1 ./build.sh kernel

modules:
	@./build.sh modules

push-modules:
	@./build.sh push-modules

touch-diag:
	@./build.sh touch-diag

dtb:
	@./build.sh kernel --dtb-only

pmos-setup:
	@./build.sh pmos-setup

pmos-packages:
	@./build.sh pmos-packages

pmos-rootfs:
	@./build.sh pmos-rootfs

boot:
	@./build.sh boot

dev-boot:
	@./build.sh dev-boot

pull-boot:
	@./build.sh pull-boot

all:
	@./build.sh all

docker-image:
	@./docker/run.sh --build-only

docker-doctor:
	@./docker/run.sh ./build.sh doctor

docker-kernel:
	@./docker/run.sh ./build.sh kernel

docker-modules:
	@./docker/run.sh ./build.sh modules

docker-boot:
	@./docker/run.sh ./build.sh boot

docker-dev-boot:
	@./docker/run.sh ./build.sh dev-boot

docker-extract-ramdisk:
	@./docker/run.sh ./build.sh extract-ramdisk

docker-extract-firmware:
	@./docker/run.sh ./build.sh extract-firmware

docker-shell:
	@./docker/run.sh bash

clean:
	@./build.sh clean

distclean:
	@./build.sh distclean
