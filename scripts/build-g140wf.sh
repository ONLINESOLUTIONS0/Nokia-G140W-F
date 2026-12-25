#!/usr/bin/env bash
# ABSNet OpenWrt build script for Nokia G-140W-F (EcoNet EN751221 / MIPS 24Kc)
# Builds an initramfs RAM-boot test image and/or sysupgrade/tclinux.trx image on Linux/WSL2.
#
# Usage:
#   ./scripts/build-g140wf.sh                  # Prepare + build image
#   OPENWRT_DIR=/path/to/openwrt ./scripts/build-g140wf.sh

set -euo pipefail

TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$TOP/openwrt}"
OPENWRT_URL="${OPENWRT_URL:-https://github.com/openwrt/openwrt.git}"
OPENWRT_REF="${OPENWRT_REF:-dad8b7a1014e362f79dc80c8f76438d6b224a28b}"
CORTEX_REPO="${CORTEX_REPO:-https://github.com/ONLINESOLUTIONS0/Nokia-OpenWrt.git}"
BRANCH_NAME="absnet-g140wf"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'build-g140wf.sh: %s\n' "$*" >&2; exit 1; }

# 1. Prepare OpenWrt source tree and apply G-140W-F board patch
if [ ! -d "$OPENWRT_DIR/.git" ]; then
	log "Cloning OpenWrt at $OPENWRT_REF into $OPENWRT_DIR"
	git init -q "$OPENWRT_DIR"
	git -C "$OPENWRT_DIR" fetch -q --depth 1 "$OPENWRT_URL" "$OPENWRT_REF"
	git -C "$OPENWRT_DIR" checkout -q -b "$BRANCH_NAME" FETCH_HEAD
	log "Applying G-140W-F patches"
	git -C "$OPENWRT_DIR" -c user.name="ABSNet CI" -c user.email="ci@absnet.local" \
		am -q "$TOP"/openwrt-patches/*.patch
else
	log "Using existing OpenWrt tree at $OPENWRT_DIR"
fi

# 2. Prepare feeds (upstream pinned feeds + ABSNet luci-cortex feed)
CORTEX_DIR=""
if [ -d "$TOP/../Nokia-OpenWrt/luci-cortex/packages" ]; then
	CORTEX_DIR="$(cd "$TOP/../Nokia-OpenWrt/luci-cortex/packages" && pwd)"
elif [ -d "$TOP/build/Nokia-OpenWrt/luci-cortex/packages" ]; then
	CORTEX_DIR="$(cd "$TOP/build/Nokia-OpenWrt/luci-cortex/packages" && pwd)"
else
	log "Fetching ABSNet luci-cortex packages from $CORTEX_REPO"
	mkdir -p "$TOP/build"
	git clone --depth 1 --filter=blob:none --sparse "$CORTEX_REPO" "$TOP/build/Nokia-OpenWrt"
	git -C "$TOP/build/Nokia-OpenWrt" sparse-checkout set luci-cortex
	CORTEX_DIR="$TOP/build/Nokia-OpenWrt/luci-cortex/packages"
fi

cp "$TOP/configs/feeds.conf" "$OPENWRT_DIR/feeds.conf"
printf 'src-link cortex %s\n' "$CORTEX_DIR" >> "$OPENWRT_DIR/feeds.conf"

log "Updating and installing feeds"
(cd "$OPENWRT_DIR" && ./scripts/feeds update -a && ./scripts/feeds install -a >/dev/null)

# 3. Install ABSNet first-boot overlay files
log "Installing rootfs overlay files/"
rm -rf "$OPENWRT_DIR/files"
cp -a "$TOP/files" "$OPENWRT_DIR/files"

# 4. Apply G-140W-F diffconfig (with optional initramfs toggle)
log "Applying configs/g140wf.diffconfig"
cp "$TOP/configs/g140wf.diffconfig" "$OPENWRT_DIR/.config"
if [ "${BUILD_INITRAMFS:-1}" = "1" ]; then
	echo 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' >> "$OPENWRT_DIR/.config"
fi
make -C "$OPENWRT_DIR" defconfig

grep -q '^CONFIG_TARGET_econet_en751221_DEVICE_nokia_g140w-f=y$' "$OPENWRT_DIR/.config" ||
	die "nokia_g140w-f device was dropped by defconfig (check openwrt-patches and target/linux/econet)"

# 5. Compile tools, toolchain, kernel, and firmware images
log "Building firmware with -j$JOBS"
make -C "$OPENWRT_DIR" -j"$JOBS"

OUT_DIR="$OPENWRT_DIR/bin/targets/econet/en751221"
log "Build complete. Outputs in $OUT_DIR:"
ls -lh "$OUT_DIR"/*g140w-f* 2>/dev/null || ls -lh "$OUT_DIR"
