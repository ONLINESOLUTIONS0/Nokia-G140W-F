#!/bin/sh
# installer/install.sh - Phase-1 stock flasher for Nokia G-140W-F (EcoNet EN751221, Big-Endian MIPS).
# Flashes OpenWrt RAM-boot initramfs into unused Slot B (mtd4 "image1"), leaves running Slot A
# stock firmware completely untouched, and arms ONE safe trial boot of Slot B.
#
# Usage: sh install.sh [-y] [--dry-run] [--base-url URL] [--bundle DIR] [--work DIR]

set -u
umask 022
PATH="/sbin:/usr/sbin:/bin:/usr/bin:/userfs/bin:${PATH:-/bin:/usr/bin}"
export PATH

# ---- pinned during CI build/release --------------------------------------
RELEASE='@RELEASE@'
BASE_URL='@BASE_URL@'
INITRAMFS_LZMA='@INITRAMFS_LZMA@'
SYSUPGRADE='@SYSUPGRADE@'
PIN_tool='@SHA256_tool@'
PIN_initramfs='@SHA256_initramfs@'
PIN_sysupgrade='@SHA256_sysupgrade@'
# --------------------------------------------------------------------------

YES=0
DRY_RUN=0
BUNDLE=''
WORK='/tmp/g140wf'
WROTE=0

say()  { printf '%s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
die() {
	printf '\nERROR: %s\n' "$*" >&2
	if [ "$WROTE" = 0 ]; then
		printf 'Nothing was written to flash. Stock firmware in Slot A is untouched.\n' >&2
	else
		printf 'Slot B write did not complete; boot flags were not switched — stock Slot A stays active.\n' >&2
	fi
	exit 1
}

while [ $# -gt 0 ]; do
	case "$1" in
	-y|--yes) YES=1 ;;
	--dry-run) DRY_RUN=1 ;;
	--base-url) [ $# -ge 2 ] || die "--base-url requires URL"; BASE_URL=$2; shift ;;
	--bundle) [ $# -ge 2 ] || die "--bundle requires DIR"; BUNDLE=$2; shift ;;
	--work) [ $# -ge 2 ] || die "--work requires DIR"; WORK=$2; shift ;;
	-h|--help)
		say "Usage: sh install.sh [-y] [--dry-run] [--base-url URL] [--bundle DIR] [--work DIR]"
		exit 0 ;;
	*) die "unknown option: $1" ;;
	esac
	shift
done

case "$RELEASE$INITRAMFS_LZMA$PIN_tool$PIN_initramfs" in
*@*)
	if [ -z "$BUNDLE" ] && [ -z "$BASE_URL" ]; then
		die "unpinned template — pass --bundle DIR or download release install.sh"
	fi ;;
esac

sha256_of() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }

ask() {
	[ "$YES" = 1 ] && return 0
	while :; do
		printf '\n%s [y/n] ' "$1"
		read -r ans || return 1
		ans=$(printf '%s' "$ans" | tr -d '\r ')
		case "$ans" in
		y|Y|yes|YES|Yes) return 0 ;;
		n|N|no|NO|No) return 1 ;;
		'') ;;
		*) printf 'Please answer y or n.' ;;
		esac
	done
}

step "Checking Nokia G-140W-F stock environment"
uid=$(id -u 2>/dev/null)
if [ -n "$uid" ] && [ "$uid" != 0 ]; then
	die "run as root (current uid=$uid)"
fi
if [ -e /etc/openwrt_release ] || grep -q '"ubi"$' /proc/mtd 2>/dev/null; then
	die "router already runs OpenWrt/ABSNet OS — use sysupgrade instead"
fi
grep -q 'EN751221' /proc/cpuinfo 2>/dev/null ||
	die "/proc/cpuinfo does not report EcoNet EN751221"

model=$(dd if=/dev/mtd12 bs=1 skip=48 count=8 2>/dev/null)
[ "$model" = "G-140W-F" ] || die "RI partition reports model '$model', expected 'G-140W-F'"

# Verify running Slot A layout and unmounted Slot B ("image1")
grep -q '^mtd2: 02200000 00020000 "linux"$' /proc/mtd || die "mtd2 is not Slot A stock 'linux' (0x2200000)"
grep -q '^mtd4: 02200000 00020000 "image1"$' /proc/mtd || die "mtd4 is not unused Slot B 'image1' (0x2200000)"
grep -q '^mtd10: 00040000 00020000 "flag"$' /proc/mtd || die "mtd10 is not 'flag'"
grep -q '^mtd11: 00040000 00020000 "flagback"$' /proc/mtd || die "mtd11 is not 'flagback'"
grep -q ' /dev/mtd' /proc/mounts && die "unexpected /dev/mtd* mount present"

set -- $(df -k /tmp 2>/dev/null | tail -n +2)
free_kb=${4:-0}
[ "$free_kb" -ge 32768 ] || die "need at least 32 MiB free in /tmp (have ${free_kb} KiB)"
say "Verified G-140W-F (EN751221), running Stock Slot A, /tmp free ${free_kb} KiB"

mkdir -p "$WORK" && cd "$WORK" || die "cannot prepare $WORK"

fetch() {
	local name="$1" pin="$2" url got
	if [ -n "$BUNDLE" ]; then
		[ -f "$BUNDLE/$name" ] || die "$BUNDLE/$name missing"
		cp -f "$BUNDLE/$name" "$WORK/$name" || die "copy $name failed"
	elif [ -n "$pin" ] && [ -f "$WORK/$name" ] && [ "$(sha256_of "$WORK/$name")" = "$pin" ]; then
		say "$name: already verified in $WORK"
		return 0
	else
		url="${BASE_URL%/}/$name"
		say "Downloading $url ..."
		rm -f "$WORK/$name" "$WORK/$name.part"
		if ! wget -q -O "$WORK/$name.part" "$url" 2>/dev/null; then
			curl -kfsSL --connect-timeout 20 -o "$WORK/$name.part" "$url" ||
				die "download failed for $url"
		fi
		mv "$WORK/$name.part" "$WORK/$name"
	fi
	if [ -n "$pin" ] && [ "${pin#@*}" = "$pin" ]; then
		got=$(sha256_of "$WORK/$name")
		[ "$got" = "$pin" ] || { rm -f "$WORK/$name"; die "$name SHA-256 mismatch (got $got expected $pin)"; }
	fi
	say "$name: verified"
}

step "Fetching flash tool and initramfs payload"
fetch g140wf-flash "$PIN_tool"
fetch "$INITRAMFS_LZMA" "$PIN_initramfs"
chmod 755 "$WORK/g140wf-flash" || die "chmod g140wf-flash failed"
TOOL="$WORK/g140wf-flash"

step "Checking current boot flags and composing Slot B initramfs image"
"$TOOL" bootflag show || die "bootflag show failed"
"$TOOL" compose --lzma "$WORK/$INITRAMFS_LZMA" --stock-mtd /dev/mtd2 --out "$WORK/slotb-initramfs.bin" ||
	die "compose Slot B image failed"
rm -f "$WORK/$INITRAMFS_LZMA"

step "Slot B write dry-run & bootflag check"
"$TOOL" write-slot --mtd /dev/mtd4 --name image1 --file "$WORK/slotb-initramfs.bin" ||
	die "Slot B dry-run failed"
"$TOOL" bootflag oneshot-slot1 || die "bootflag oneshot-slot1 dry-run failed"

if [ "$DRY_RUN" = 1 ]; then
	say ""
	say "DRY-RUN COMPLETE (--dry-run specified): nothing written to flash."
	exit 0
fi

ask "Write initramfs RAM-boot image to Slot B (mtd4) and arm 1-shot trial boot?" ||
	die "cancelled by user"

trap '' INT HUP TERM
WROTE=1
step "Writing Slot B (mtd4) and verifying read-back"
"$TOOL" write-slot --mtd /dev/mtd4 --name image1 --file "$WORK/slotb-initramfs.bin" --write ||
	die "write-slot failed"

step "Backing up original boot flags and arming ONE trial boot of Slot B"
SAVE="$WORK/flag-save"
"$TOOL" bootflag oneshot-slot1 --write --save-dir "$SAVE" ||
	die "bootflag update failed"
trap - INT HUP TERM

say ""
say "PHASE 1 COMPLETE: Slot B armed for one trial boot into OpenWrt initramfs."
say "Stock Slot A firmware was NOT touched; a power cycle falls back to stock if needed."
if ask "Reboot into OpenWrt initramfs (192.168.1.254) now?"; then
	sync
	say "Rebooting..."
	(sleep 1; /sbin/reboot >/dev/null 2>&1 || reboot >/dev/null 2>&1; sleep 5; /sbin/reboot -f >/dev/null 2>&1 || reboot -f >/dev/null 2>&1) </dev/null >/dev/null 2>&1 &
fi
exit 0
