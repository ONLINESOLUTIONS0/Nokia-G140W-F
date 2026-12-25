# Nokia G-140W-F Hardware Notes & Safe Setup Guide

## 1. Critical Warning: G-140W-F vs G-2425G-A

| Feature | Nokia G-2425G-A (`Nokia-OpenWrt`) | Nokia G-140W-F (`Nokia-G140W-F`) |
|---|---|---|
| SoC | EcoNet `EN7528` (MIPS 1004Kc) | EcoNet `EN751221` / `EN7526G` (MIPS 34Kc/24Kc) |
| CPU Architecture | **`mipsel`** (Little-Endian) | **`mips`** (Big-Endian) |
| TRX Header / Endian | `0x118` header, LE | Standard `tclinux-trx` (`TRX_ENDIAN := be`) |
| Bootloader Helpers | `g2425g-bootflag` (`mipsel` ELF) | Must NOT use `mipsel` binaries; use `en75_chboot` (`mips`) / serial |
| GPON / FXS in OpenWrt | Vendor/out-of-tree modules in Nokia-OpenWrt | **NOT supported in upstream OpenWrt `econet/en751221` yet** |

**Never flash any `.bin`, `.trx`, or binary tool from `Nokia-OpenWrt` (`en7528`) onto a Nokia G-140W-F (`en751221`).**

---

## 2. Verified Hardware Baseline (OpenWrt PR #24825)

- **SoC**: EcoNet `EN751221` (`EN7526G`)
- **RAM**: 256 MiB DDR3 (`0x00000000` - `0x10000000`, usable range `0x00020000` - `0x0ffe0000`)
- **Flash**: 256 MiB SPI NAND (`Micron MT29F2G01` on reference unit; identical layout to `Nokia G-240G-E`)
  - `bootloader`: `0x0000000` (`256 KiB`, read-only)
  - `romfile`: `0x0040000` (`256 KiB`)
  - `tclinux`: `0x0080000` (`34 MiB`)
  - `rootfs`: `0x0480000` (`30 MiB`)
  - `kernel_slave`: `0x2280000` (`3 MiB`) / `rootfs_slave`: `0x2580000` (`31 MiB`)
  - `config`: `0x5380000` (`8 MiB`)
  - `bosa`, `flag`, `flagback`, `ri` (`0x6e40000`, MAC base at offset `0x3e`), `riback`
- **Wi-Fi**: `MT7603E` (2.4 GHz on `pcie0`) + `MT7662` (5 GHz on `pcie1`), calibrated from eFuse
- **Ethernet**: 4x GbE RJ45 ports aggregated behind the on-die switch (`eth0` — no mainline DSA driver on `en751221` yet)
- **USB**: 1x USB 3.0 (`kmod-usb3`)
- **GPON & FXS**: Physically present on PCB, **no open-source OpenWrt driver in tree yet**

---

## 3. Pre-Flash Verification Checklist (Mandatory for Each Hardware Batch)

Because telecom ISPs (Airtel, etc.) shipped multiple `G-140W-F` hardware revisions (some potentially sharing `G-140W-C` traits like `UBIFS` Wi-Fi EEPROM files or `bootram` inside `tclinux_kernel`), verify your physical unit **before** touching flash:

1. Access stock shell via Telnet/SSH/config unlock OR connect **3.3V UART (`115200 8n1`)** to the internal serial header (`GND`, `TX`, `RX` — never connect `3.3V VCC`).
2. Run our read-only probe script on the router:
   ```sh
   sh probe-stock-ont.sh --backup
   ```
3. Confirm in `/tmp/g140wf-probe.txt`:
   - `/proc/mtd` matches the offsets in [dts/en751221_nokia_g140w-f.dts](../dts/en751221_nokia_g140w-f.dts) (`tclinux` at `0x80000`, `flag` at `0x6dc0000`, `ri` at `0x6e40000`).
   - PCIe devices show `14c3:7603` (MT7603) and `14c3:7662` (MT7662) / check if `RT30xxEEPROM.bin` exists in `config`.
   - Save `/tmp/g140wf-backup/*` (`bootloader`, `romfile`, `bosa`, `flag`, `ri`, `config`) safely off the router!

---

## 4. Safe RAM-Boot Testing (`initramfs` via UART + `tcboot` TFTP)

1. Connect UART (`115200 8n1`) and interrupt `tcboot` during power-on.
2. Start a TFTP server on your PC holding the compiled OpenWrt `initramfs` image using a filename **other than** `tcboot.bin` or `tclinux.bin`.
3. Load and boot the `initramfs` image in **RAM only** (zero flash writes) to confirm Ethernet, Wi-Fi radios, USB, and memory size work cleanly on your exact unit before writing `tclinux.trx`.

---

## 5. Production Note on GPON Fiber Lines

Since upstream OpenWrt `econet/en751221` has **no open-source GPON optics/OMCI driver yet**:
- **Use case A (OpenWrt AP / Ethernet Router)**: Keep ISP GPON OLT termination on a stock ONT in **Bridge Mode** (or external SFP ONT), and route PPPoE/DHCP Ethernet WAN + Dual-Band ABSNet Wi-Fi + SQM + VPN through G-140W-F.
- **Use case B (Single-box FTTH ONT + Router)**: Keep stock Nokia firmware until an open-source `en751221` xPON/OMCI driver is integrated and verified.
