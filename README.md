# ABSNet OpenWrt — Nokia G-140W-F (`econet/en751221`)

Dedicated repository for bringing **ABSNet OS (OpenWrt + Cortex Portal)** to the **Nokia G-140W-F** router hardware platform.

> **WARNING:** Do **NOT** flash firmware or binaries from [`ONLINESOLUTIONS0/Nokia-OpenWrt`](https://github.com/ONLINESOLUTIONS0/Nokia-OpenWrt) (`Nokia G-2425G-A`).
> `G-2425G-A` is **`econet/en7528` (`mipsel` Little-Endian)** whereas `G-140W-F` is **`econet/en751221` (`mips` Big-Endian)** with a completely different SoC subtarget, TRX format, and flash layout.

---

## Hardware Target Overview

| Component | Nokia G-140W-F Specification |
|---|---|
| **SoC** | EcoNet `EN751221` (`EN7526G`), `mips_24kc` (**Big-Endian**) |
| **RAM** | 256 MiB DDR3 |
| **Flash** | 256 MiB SPI NAND (`Micron MT29F2G01` reference board) |
| **Wi-Fi** | `MT7603E` (2.4 GHz, PCIe0) + `MT7662` (5 GHz, PCIe1) |
| **Ethernet** | 4x 10/100/1000 LAN behind on-die switch (`eth0`) |
| **USB** | 1x USB 3.0 |
| **Serial Console** | 3.3V UART `115200 8n1` |
| **Stock Optical / Voice** | GPON & 1x FXS RJ11 (no mainline OpenWrt drivers yet) |

---

## Repository Structure

```text
Nokia-G140W-F/
├── .github/workflows/
│   └── ci-check-and-build.yml              # Fast config/shell/patch CI + manual OpenWrt build
├── configs/
│   ├── feeds.conf                          # Pinned upstream OpenWrt feeds
│   └── g140wf.diffconfig                   # EN751221 + MT76 + Cortex ABSNet UI package set
├── device/
│   └── device.sh                           # Model & target metadata (econet/en751221, mips_24kc)
├── docs/
│   └── HARDWARE-AND-FLASHING.md            # Pre-flash checklist, UART TFTP RAM-boot & GPON limits
├── dts/
│   └── en751221_nokia_g140w-f.dts          # Reference Device Tree (from OpenWrt PR #24825)
├── files/                                  # ABSNet first-boot defaults (192.168.1.254, Wi-Fi ON, Customer UI)
├── openwrt-patches/
│   └── 0001-econet-en751221-add-Nokia-G-140W-F.patch
└── scripts/
    ├── probe-stock-ont.sh                  # Read-only hardware & /proc/mtd probe + MTD backup tool
    └── build-g140wf.sh                     # Linux/WSL2 OpenWrt + Cortex UI build script
```

---

## Quick Start Workflow (Before Flashing Any Unit)

1. **Probe a physical G-140W-F first** (UART/Telnet/SSH) to verify `/proc/mtd`, Wi-Fi PCI IDs (`14c3:7603`, `14c3:7662`), calibration mode (eFuse vs `RT30xxEEPROM.bin`), and back up critical partitions (`bootloader`, `romfile`, `bosa`, `flag`, `ri`, `config`):
   ```sh
   sh scripts/probe-stock-ont.sh --backup
   ```
2. **Test in RAM (`initramfs`) first via UART (`115200 8n1`) + `tcboot` TFTP** before touching SPI NAND flash.
3. **Build on Linux / WSL2 / GitHub Actions (`workflow_dispatch`)**:
   ```bash
   ./scripts/build-g140wf.sh
   ```

See [docs/HARDWARE-AND-FLASHING.md](docs/HARDWARE-AND-FLASHING.md) for full details and safety rules.
