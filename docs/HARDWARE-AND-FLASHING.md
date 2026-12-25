# Nokia G-140W-F Hardware Notes & Safe Setup Guide

## 1. Live Hardware Verification (`HW: 3FE47779ABAA`, `SW: 3FE47150DGAB52`)

Live inspection on a physical Airtel Nokia G-140W-F unit confirmed the exact hardware and bootloader architecture:

| Component | Live Verified Value |
|---|---|
| **SoC** | EcoNet `EN751221` / `EN7526G` (`MIPS 34Kc V5.8`, Big-Endian `mips`) |
| **RAM** | `256 MiB` DDR3 (`MemTotal: 249572 kB`, DTS `0x00000000 0x10000000`) |
| **Stock Build ID** | `ONT_TYPE=g140wc`, `SOFTWAREVERSION=DGA.B52p01` (`3FE47150DGAB52`) |
| **Ethernet Switch** | On-die `MCM MT7530` (`en751221g.dtsi`, LAN1-LAN3 = LAN, LAN4 = WAN) |
| **Wi-Fi Radios** | `MT7603E` (`0x14c3:0x7603`) + `MT7612E` (`0x14c3:0x7662`) |
| **Wi-Fi Calibration** | `/configs/RT30xxEEPROM.bin` (`0x9275`, 512 B) & `/configs/bin_ac/RT30xxEEPROM.bin` (`0x6276`, 512 B) |
| **Bootloader & TRX** | `HDR2` `"2RDH"`, `TRX_LOADADDR=0x80002000` (`free bootbase` jump), `58,471` B LZMA `bootram` (`0xe467`) |
| **Dual-Boot `flag` (`mtd10`)** | 24-byte `tcboot` flag (`en75_chboot openwrt` / `en75_chboot factory`), Slot A = `linux`, Slot B = `image1` |
| **GPON / FXS in OpenWrt** | **Not yet supported in upstream OpenWrt `econet/en751221`** |

> **WARNING:** Never flash `Nokia-OpenWrt` (`G-2425G-A`, `econet/en7528`, `mipsel` Little-Endian) images or tools onto G-140W-F.

---

## 2. Why `bootram` + `RT30xxEEPROM.bin` Preservation Is Mandatory

Unlike stock G-240G-E (PR #24825), this G-140W-F hardware loads a second-stage **`bootram`** (`bldr>` prompt, `58,471` bytes) from the end of the active TRX slot, and stores Wi-Fi EEPROM calibration files inside the `config` UBIFS partition (`RT30xxEEPROM.bin` and `bin_ac/RT30xxEEPROM.bin`).
Our `openwrt-patches/0001..0008` incorporate PR #26932 (`nokia.sh`, `platform.sh`, `en75_chboot`, `bootcount`, `en751221g.dtsi`) adapted to **`nokia,g140w-f` (`256 MiB` DDR3)** so `sysupgrade` automatically preserves `bootram`, creates the static `calibration` UBI volume, and resets `boot_fail_num` on every flash boot.

---

## 3. Pre-Flash Verification & Backup

If running on another batch of G-140W-F, capture and verify your unit first:
1. Run `sh scripts/probe-stock-ont.sh --backup` (or use `Probe Box` in `ABSNet-Router-Installer.exe`).
2. Confirm `/proc/mtd` matches `dts/en751221_nokia_g140w-f.dts` (`tclinux` at `0x80000`, `flag` at `0x6dc0000`, `ri` at `0x6e40000`).

---

## 4. Network-Only Two-Stage Flashing (No UART Cable Required)

When Stock Telnet/SSH (`ONTUSER`) is enabled (for example via unlocked `.cfg`), you can install ABSNet OS over Ethernet without opening the router:

1. **Phase 1 (Stock `192.168.1.1` -> Slot B `initramfs`):**
   Run `sh install.sh -y --base-url http://<PC_LAN_IP>:<PORT>` (or click **Start Installation** in `ABSNet-Router-Installer.exe`):
   - Extracts your router's own stock `bootram` from `/dev/mtd2` (`"linux"`) cleanly on the device.
   - Composes a `2RDH` + `bootram` RAM-boot `initramfs` image (`g140wf-flash compose`) and flashes unused Slot B (`/dev/mtd4` `"image1"`) with read-back SHA-256 verification.
   - Arms a **one-shot trial boot** (`commit=0, next_active=1`) so Slot A stock firmware remains 100% untouched (power-cycling automatically restores Slot A stock if needed).
2. **Phase 2 (RAM-booted `initramfs` `192.168.1.254` -> Slot A `sysupgrade`):**
   - Wait ~90 seconds for `initramfs` to come up on `192.168.1.254` (`lan1`-`lan3`, SSH `root` / temporary password `absnet`).
   - Upload `openwrt-econet-en751221-nokia_g140w-f-squashfs-sysupgrade.bin` to `/tmp` and run:
     ```sh
     sysupgrade -n /tmp/openwrt-econet-en751221-nokia_g140w-f-squashfs-sysupgrade.bin
     ```
   - `nokia.sh` preserves `bootram`, creates the `calibration` UBI volume from `config` (`mtd6`), installs full **ABSNet OS** into Slot A (`tclinux_kernel` + `ubi`), and commits Slot A (`en75_chboot openwrt`).

---

## 5. Alternative: UART `initramfs` -> `sysupgrade`

1. Connect 3.3V UART (`115200 8n1` TX/RX/GND only) to interrupt `tcboot` (`bldr>`).
2. Load `openwrt-econet-en751221-nokia_g140w-f-initramfs-kernel.bin` into RAM at `0x80020000` (`xmdm 80020000 <hex_size>` or TFTP) and `jump 80020000`.
3. From RAM-booted OpenWrt (`192.168.1.254`), upload `openwrt-econet-en751221-nokia_g140w-f-squashfs-sysupgrade.bin` to `/tmp` and run:
   ```sh
   sysupgrade -n /tmp/openwrt-econet-en751221-nokia_g140w-f-squashfs-sysupgrade.bin
   ```
   `nokia.sh` copies `bootram` and `RT30xxEEPROM.bin` automatically and updates `flag` via `en75_chboot openwrt`, leaving stock intact in Slot B (`image1`).
4. To revert back to stock firmware at any time from OpenWrt:
   ```sh
   en75_chboot factory && reboot
   ```
