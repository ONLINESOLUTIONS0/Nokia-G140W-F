# ABSNet OpenWrt — Nokia G-140W-F (`econet/en751221`)

Dedicated repository for bringing **ABSNet OS (OpenWrt + Cortex Portal)** to the **Nokia G-140W-F** (`3FE47779ABAA`, `ONT_TYPE=g140wc` hardware variant).

> **WARNING:** Do **NOT** flash firmware or binaries from [`ONLINESOLUTIONS0/Nokia-OpenWrt`](https://github.com/ONLINESOLUTIONS0/Nokia-OpenWrt) (`Nokia G-2425G-A`).
> `G-2425G-A` is **`econet/en7528` (`mipsel` Little-Endian)** whereas `G-140W-F` is **`econet/en751221` (`mips` Big-Endian)**.

---

## Live-Verified Hardware Overview

| Component | Verified Nokia G-140W-F Hardware |
|---|---|
| **SoC** | EcoNet `EN751221` (`EN7526G`), `MIPS 34Kc` (**Big-Endian**) |
| **RAM** | `256 MiB` DDR3 (`0x10000000`, `0x0ffe0000` usable) |
| **Flash** | `256 MiB` SPI NAND (`tclinux` `0x80000`, `ubi` `0x760000`, Slot B `image1` `0x2280000`) |
| **Switch** | `MCM MT7530` (`en751221g.dtsi`: `lan1`-`lan3` LAN, `lan4` Ethernet WAN) |
| **Wi-Fi** | `MT7603E` (`0x14c3:0x7603`) + `MT7612E` (`0x14c3:0x7662`), `config` UBIFS EEPROM |
| **Bootloader** | `HDR2` `"2RDH"`, `0x80002000` (`free bootbase`), second-stage `bootram` (`0x3e0000`) |
| **GPON / FXS** | No upstream OpenWrt driver yet — works over Ethernet WAN/LAN, Wi-Fi & USB |

---

## Build & Workflow

- **Patch base:** `openwrt/openwrt@22c74e201ccc80bcf1d97237185a3e982830a864` + `openwrt-patches/0001..0008` (PR `#26932` `EN751221` DSA + `bootram` + `RT30xxEEPROM` + G-140W-F `256 MiB` board support).
- **Stage A:** Builds full ABSNet SquashFS+UBI `sysupgrade.bin` (`luci-app-cortex`, `luci-theme-cortex`, `wpad-mbedtls`, `usteer`, WireGuard, SQM, USB/SMB, Tailscale).
- **Stage B:** Builds lean RAM-boot `initramfs` image (`< 10.8 MiB`) for UART TFTP / XMODEM initial install.

Run locally on Linux/WSL2:
```bash
./scripts/build-g140wf.sh
```
Or trigger the **Build OpenWrt EN751221 Image (Manual)** workflow in GitHub Actions (`build_firmware=true`). See [docs/HARDWARE-AND-FLASHING.md](docs/HARDWARE-AND-FLASHING.md) for flashing & reverting to stock.
