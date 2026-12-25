#!/usr/bin/env bash
# ABSNet OpenWrt build script for Nokia G-140W-F (EcoNet EN751221, 256 MiB DDR3, bootram + MCM MT7530)
# Stage A builds the full ABSNet SquashFS+UBI sysupgrade image (fits inside 27 MiB UBI).
# Stage B builds the lean RAM-boot initramfs recovery/installer image (< 10.8 MiB check-size).

set -euo pipefail

TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$TOP/openwrt}"
OPENWRT_URL="${OPENWRT_URL:-https://github.com/openwrt/openwrt.git}"
OPENWRT_REF="${OPENWRT_REF:-22c74e201ccc80bcf1d97237185a3e982830a864}"
CORTEX_REPO="${CORTEX_REPO:-https://github.com/ONLINESOLUTIONS0/Nokia-OpenWrt.git}"
DIST_DIR="${DIST_DIR:-$TOP/dist}"
BRANCH_NAME="absnet-g140wf"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'build-g140wf.sh: %s\n' "$*" >&2; exit 1; }

# 1. Prepare OpenWrt source tree at exact PR #26932 base commit + apply patches 0001..0008
if [ ! -d "$OPENWRT_DIR/.git" ]; then
	log "Cloning OpenWrt at $OPENWRT_REF into $OPENWRT_DIR"
	git init -q "$OPENWRT_DIR"
	git -C "$OPENWRT_DIR" fetch -q --depth 1 "$OPENWRT_URL" "$OPENWRT_REF"
	git -C "$OPENWRT_DIR" checkout -q -b "$BRANCH_NAME" FETCH_HEAD
	log "Applying G-140W-C/F OpenWrt patches (0001..0008)"
	git -C "$OPENWRT_DIR" -c user.name="ABSNet CI" -c user.email="ci@absnet.local" \
		am -q --committer-date-is-author-date "$TOP"/openwrt-patches/*.patch
else
	log "Using existing OpenWrt tree at $OPENWRT_DIR"
fi

# 2. Prepare feeds (2026-12-03 pinned OpenWrt feeds + ABSNet luci-cortex feed)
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

mkdir -p "$DIST_DIR"
OUT_DIR="$OPENWRT_DIR/bin/targets/econet/en751221"

# 4. Stage A: Build Full ABSNet SquashFS+UBI sysupgrade image
log "Stage A: Applying configs/g140wf.diffconfig (full sysupgrade)"
cp "$TOP/configs/g140wf.diffconfig" "$OPENWRT_DIR/.config"
make -C "$OPENWRT_DIR" defconfig >/dev/null

grep -q '^CONFIG_TARGET_econet_en751221_DEVICE_nokia_g140w-f=y$' "$OPENWRT_DIR/.config" ||
	die "nokia_g140w-f device was dropped by defconfig"
grep -q '^CONFIG_PACKAGE_luci-app-cortex=y$' "$OPENWRT_DIR/.config" ||
	die "luci-app-cortex was dropped by defconfig (check cortex feed dependencies)"

log "Building Stage A (sysupgrade.bin) with -j$JOBS"
make -C "$OPENWRT_DIR" -j"$JOBS"
cp -f "$OUT_DIR"/*g140w-f*squashfs-sysupgrade* "$DIST_DIR/"

# 5. Stage B: Build Lean RAM-boot initramfs image (< 10.8 MiB check-size)
log "Stage B: Applying configs/g140wf-initramfs.diffconfig (RAM-boot initramfs)"
cp "$TOP/configs/g140wf-initramfs.diffconfig" "$OPENWRT_DIR/.config"
make -C "$OPENWRT_DIR" defconfig >/dev/null

grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y$' "$OPENWRT_DIR/.config" ||
	die "CONFIG_TARGET_ROOTFS_INITRAMFS missing after defconfig"

log "Building Stage B (initramfs) with -j$JOBS"
make -C "$OPENWRT_DIR" -j"$JOBS"
cp -f "$OUT_DIR"/*g140w-f*initramfs* "$DIST_DIR/"

# 6. Checksums
(cd "$DIST_DIR" && sha256sum ./* > SHA256SUMS.tmp && mv SHA256SUMS.tmp SHA256SUMS)
log "Build complete. Outputs in $DIST_DIR:"
ls -lh "$DIST_DIR"
cat "$DIST_DIR/SHA256SUMS"
