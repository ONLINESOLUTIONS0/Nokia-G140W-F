#!/bin/sh
# Safe, read-only hardware probe script for Nokia G-140W-F (stock firmware, Telnet/SSH, or UART).
# Verifies SoC, flash /proc/mtd partition layout, PCIe Wi-Fi radios, UBIFS calibration files,
# and stock TRX/bootram header BEFORE compiling or flashing any firmware image.
#
# Usage:
#   sh probe-stock-ont.sh              # Write report to /tmp/g140wf-probe.txt
#   sh probe-stock-ont.sh --backup     # Also dump critical read-only MTD partitions to /tmp/g140wf-backup

set -u

OUT="${1:-}"
BACKUP=0
if [ "$OUT" = "--backup" ]; then
	BACKUP=1
	REPORT="/tmp/g140wf-probe.txt"
else
	REPORT="${1:-/tmp/g140wf-probe.txt}"
fi

exec > "$REPORT" 2>&1

echo "=== Nokia G-140W-F Hardware Probe ==="
date 2>/dev/null || true
echo "uname: $(uname -a 2>/dev/null)"
echo "cmdline: $(cat /proc/cmdline 2>/dev/null)"

echo ""
echo "=== /proc/cpuinfo ==="
cat /proc/cpuinfo 2>/dev/null || true

echo ""
echo "=== /proc/meminfo (head) ==="
head -n 10 /proc/meminfo 2>/dev/null || true

echo ""
echo "=== /proc/mtd ==="
cat /proc/mtd 2>/dev/null || echo "(no /proc/mtd)"

echo ""
echo "=== PCIe / Wi-Fi devices ==="
if [ -d /sys/bus/pci/devices ]; then
	for d in /sys/bus/pci/devices/*; do
		[ -e "$d/vendor" ] || continue
		v=$(cat "$d/vendor" 2>/dev/null)
		dev=$(cat "$d/device" 2>/dev/null)
		cls=$(cat "$d/class" 2>/dev/null)
		echo "$(basename "$d"): vendor=$v device=$dev class=$cls"
	done
fi
lspci 2>/dev/null || true

echo ""
echo "=== MTD read-only TRX header & bootflag inspection ==="
for part_name in tclinux tclinux_kernel kernel_slave flag flagback; do
	mtd_dev=$(awk -F: -v p="\"$part_name\"" '$0 ~ p {print $1; exit}' /proc/mtd 2>/dev/null)
	if [ -n "$mtd_dev" ] && [ -e "/dev/$mtd_dev" ]; then
		echo "--- $part_name (/dev/$mtd_dev) first 256 bytes ---"
		dd if="/dev/$mtd_dev" bs=256 count=1 2>/dev/null | hexdump -C 2>/dev/null || true
	fi
done

echo ""
echo "=== Check mounted filesystems & calibration EEPROM files ==="
mount 2>/dev/null || true
find / -maxdepth 4 \( -name "*EEPROM*" -o -name "*ritool*" \) 2>/dev/null || true

echo ""
echo "=== Board / Device ID & Boot dmesg lines ==="
ritool dump 2>/dev/null | head -n 40 || true
tcapi get DeviceInfo 2>/dev/null || true
dmesg 2>/dev/null | grep -iE '7512|7526|7528|nand|mt29f|w25|bmt|pci|mt76|7603|7662|7612|7592|mac|switch|memory|boot' | head -n 120 || true

if [ "$BACKUP" = "1" ]; then
	BDIR="/tmp/g140wf-backup"
	mkdir -p "$BDIR"
	echo ""
	echo "=== Backing up critical partitions to $BDIR ==="
	for p in bootloader romfile bosa flag flagback ri riback config; do
		m=$(awk -F: -v name="\"$p\"" '$0 ~ name {print $1; exit}' /proc/mtd 2>/dev/null)
		if [ -n "$m" ] && [ -e "/dev/$m" ]; then
			echo "Dumping /dev/$m ($p) -> $BDIR/$p.bin"
			dd if="/dev/$m" of="$BDIR/$p.bin" bs=131072 2>/dev/null || echo "WARN: dump failed for $p"
		fi
	done
	ls -lh "$BDIR" 2>/dev/null || true
fi

echo ""
echo "Probe saved to $REPORT" >&2
cat "$REPORT"
