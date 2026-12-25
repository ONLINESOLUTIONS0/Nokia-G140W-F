#!/usr/bin/env bash
# ABSNet OpenWrt build script for Nokia G-140W-F (EcoNet EN751221, 256 MiB DDR3, bootram + MCM MT7530)
# Stage A builds the full ABSNet SquashFS+UBI sysupgrade image (fits inside 27 MiB UBI).
# Stage B builds the lean RAM-boot initramfs image (< 10.8 MiB) plus bootable LZMA payload,
# static Go g140wf-flash utility, and pinned stock->ABSNet installer/install.sh.

set -euo pipefail

TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$TOP/openwrt}"
OPENWRT_URL="${OPENWRT_URL:-https://github.com/openwrt/openwrt.git}"
OPENWRT_REF="${OPENWRT_REF:-22c74e201ccc80bcf1d97237185a3e982830a864}"
CORTEX_REPO="${CORTEX_REPO:-https://github.com/ONLINESOLUTIONS0/Nokia-OpenWrt.git}"
DIST_DIR="${DIST_DIR:-$TOP/dist}"
BUILD_STAGE="${BUILD_STAGE:-all}" # all | a | b
RELEASE_TAG="${RELEASE_TAG:-local}"
BASE_URL="${BASE_URL:-https://github.com/ONLINESOLUTIONS0/Nokia-G140W-F/releases/download/$RELEASE_TAG}"
BRANCH_NAME="absnet-g140wf"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'build-g140wf.sh: %s\n' "$*" >&2; exit 1; }

case "$BUILD_STAGE" in
all|a|b) ;;
*) die "invalid BUILD_STAGE='$BUILD_STAGE' (use all, a, or b)" ;;
esac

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
elif [ "$BUILD_STAGE" != "b" ]; then
	log "Fetching ABSNet luci-cortex packages from $CORTEX_REPO"
	mkdir -p "$TOP/build"
	git clone --depth 1 --filter=blob:none --sparse "$CORTEX_REPO" "$TOP/build/Nokia-OpenWrt"
	git -C "$TOP/build/Nokia-OpenWrt" sparse-checkout set luci-cortex
	CORTEX_DIR="$TOP/build/Nokia-OpenWrt/luci-cortex/packages"
fi

cp "$TOP/configs/feeds.conf" "$OPENWRT_DIR/feeds.conf"
if [ -n "$CORTEX_DIR" ]; then
	printf 'src-link cortex %s\n' "$CORTEX_DIR" >> "$OPENWRT_DIR/feeds.conf"
fi

log "Updating and installing feeds"
(cd "$OPENWRT_DIR" && ./scripts/feeds update -a && ./scripts/feeds install -a >/dev/null)

# 3. Install ABSNet first-boot overlay files
log "Installing rootfs overlay files/"
rm -rf "$OPENWRT_DIR/files"
cp -a "$TOP/files" "$OPENWRT_DIR/files"
chmod +x "$OPENWRT_DIR"/files/etc/uci-defaults/*

mkdir -p "$DIST_DIR"
OUT_DIR="$OPENWRT_DIR/bin/targets/econet/en751221"

# 4. Stage A: Build Full ABSNet SquashFS+UBI sysupgrade image
if [ "$BUILD_STAGE" = "all" ] || [ "$BUILD_STAGE" = "a" ]; then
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
fi

# 5. Stage B: Build Lean RAM-boot initramfs image + bootable Slot-B LZMA payload
if [ "$BUILD_STAGE" = "all" ] || [ "$BUILD_STAGE" = "b" ]; then
	log "Stage B: Applying configs/g140wf-initramfs.diffconfig (RAM-boot initramfs)"
	cp "$TOP/configs/g140wf-initramfs.diffconfig" "$OPENWRT_DIR/.config"
	make -C "$OPENWRT_DIR" defconfig >/dev/null

	grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y$' "$OPENWRT_DIR/.config" ||
		die "CONFIG_TARGET_ROOTFS_INITRAMFS missing after defconfig"

	log "Building Stage B (initramfs) with -j$JOBS"
	make -C "$OPENWRT_DIR" -j"$JOBS"
	cp -f "$OUT_DIR"/*g140w-f*initramfs* "$DIST_DIR/"

	INITRAMFS_BIN="$(ls "$DIST_DIR"/*g140w-f*initramfs-kernel.bin | head -n1)"
	[ -f "$INITRAMFS_BIN" ] || die "missing built initramfs-kernel.bin"
	LZMA_BIN="$DIST_DIR/openwrt-econet-en751221-nokia_g140w-f-initramfs-lzma.bin"
	HOST_LZMA="$OPENWRT_DIR/staging_dir/host/bin/lzma"
	[ -x "$HOST_LZMA" ] || HOST_LZMA="$(command -v lzma || true)"
	[ -x "$HOST_LZMA" ] || die "OpenWrt host lzma tool missing"

	# Prepend 122,880-byte tclinux-free-bootbase-jump (j 0x80020000 at 0x80002000)
	# matching target/linux/econet/image/en751221.mk and compress for Nokia bootram.
	JUMP_TMP="$TOP/build/initramfs-jump.tmp"
	mkdir -p "$TOP/build"
	python3 - "$INITRAMFS_BIN" "$JUMP_TMP" <<'PY'
import sys, struct
ir = open(sys.argv[1], 'rb').read()
stub = bytearray(0x1e000)
struct.pack_into('>I', stub, 0, 0x08008000) # j 0x80020000
raw = bytes(stub) + ir
assert len(raw) <= 0x830000, f"uncompressed size 0x{len(raw):x} exceeds bootram 0x830000 limit"
open(sys.argv[2], 'wb').write(raw)
PY
	log "Compressing bootable initramfs LZMA payload via $HOST_LZMA"
	rm -f "$LZMA_BIN"
	if ! "$HOST_LZMA" e "$JUMP_TMP" "$LZMA_BIN" -lc1 -lp2 -pb2 -d23 2>/dev/null; then
		"$HOST_LZMA" e "$JUMP_TMP" "$LZMA_BIN"
	fi
	python3 - "$JUMP_TMP" "$LZMA_BIN" <<'PY'
import lzma, struct, sys
raw = open(sys.argv[1], 'rb').read()
lz = open(sys.argv[2], 'rb').read()
assert len(lz) >= 16 and len(lz) < 0x2000000, f"unexpected lzma size {len(lz)}"
uncomp = struct.unpack('<Q', lz[5:13])[0]
assert uncomp == len(raw), f"LZMA header size {uncomp} != {len(raw)}"
assert lzma.decompress(lz, format=lzma.FORMAT_ALONE) == raw, "LZMA round-trip mismatch"
print(f"Verified initramfs-lzma: {len(lz)} bytes (raw {len(raw)} bytes, uncomp fits below 0x80850000)")
PY
	rm -f "$JUMP_TMP"
fi

# 6. Build static MIPS32 Big-Endian g140wf-flash binary (zero external deps)
if command -v go >/dev/null 2>&1 && [ -f "$TOP/tools/g140wf-flash/main.go" ]; then
	log "Building static MIPS Big-Endian tools/g140wf-flash"
	(cd "$TOP/tools/g140wf-flash" && GOOS=linux GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0 \
		go build -trimpath -ldflags="-s -w" -o "$DIST_DIR/g140wf-flash" .)
fi

# 7. Pin installer/install.sh and generate final SHA256SUMS
if [ -f "$TOP/installer/install.sh" ]; then
	TOOL_SHA="$(sha256sum "$DIST_DIR/g140wf-flash" 2>/dev/null | awk '{print $1}' || true)"
	LZMA_SHA="$(sha256sum "$DIST_DIR/openwrt-econet-en751221-nokia_g140w-f-initramfs-lzma.bin" 2>/dev/null | awk '{print $1}' || true)"
	SYS_FILE="$(basename "$(ls "$DIST_DIR"/*g140w-f*squashfs-sysupgrade* 2>/dev/null | head -n1)" 2>/dev/null || true)"
	SYS_SHA="$(sha256sum "$DIST_DIR/$SYS_FILE" 2>/dev/null | awk '{print $1}' || true)"
	python3 - "$TOP/installer/install.sh" "$DIST_DIR/install.sh" \
		"$RELEASE_TAG" "$BASE_URL" \
		"openwrt-econet-en751221-nokia_g140w-f-initramfs-lzma.bin" "$SYS_FILE" \
		"$TOOL_SHA" "$LZMA_SHA" "$SYS_SHA" <<'PY'
import sys
src, dst, rel, url, lzf, sysf, sh_t, sh_l, sh_s = sys.argv[1:]
txt = open(src, 'r', newline='\n').read()
for k, v in {
    '@RELEASE@': rel,
    '@BASE_URL@': url,
    '@INITRAMFS_LZMA@': lzf,
    '@SYSUPGRADE@': sysf,
    '@SHA256_tool@': sh_t,
    '@SHA256_initramfs@': sh_l,
    '@SHA256_sysupgrade@': sh_s,
}.items():
    txt = txt.replace(k, v)
open(dst, 'w', newline='\n').write(txt)
PY
	chmod 755 "$DIST_DIR/install.sh"
fi

# 8. Checksums (remove stale SHA256SUMS first)
rm -f "$DIST_DIR/SHA256SUMS" "$DIST_DIR/SHA256SUMS.tmp"
(cd "$DIST_DIR" && sha256sum ./* > SHA256SUMS.tmp && mv SHA256SUMS.tmp SHA256SUMS)
log "Build complete. Outputs in $DIST_DIR:"
ls -lh "$DIST_DIR"
cat "$DIST_DIR/SHA256SUMS"
