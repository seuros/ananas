# ananas

A WiFi reference peer for bringing up WiFi drivers, built on the Hak5 WiFi Pineapple TETRA (AR9344,
ath9k 2.4 + 5 GHz, 2 GB NAND). Not a hacking device.

Started four years ago as an attempt to upgrade the TETRA. *Ananas* is pineapple in most languages
other than English. Used to understand Broadcom WiFi chips while bringing them to FreeBSD.

## Install

New kernels will not boot from the legacy U-Boot, and there is no sane in-place upgrade. So:

1. Dump the 1 MiB SPI NOR with an SPI programmer (CH347 here) and keep that file safe. It holds the
   `art` partition: the per-board WiFi calibration. It cannot be regenerated.
2. Flash the TETRA U-Boot (`uboot-ananas/`) to the `u-boot` partition only.
3. Boot the OS from it: OpenWrt with an upgraded kernel (`openwrt-ananas/`, `linux-ananas/`), over
   TFTP or from NAND. See `docs/RUNBOOK.md`.

| Dir | Upstream |
|-----|----------|
| `uboot-ananas/` | u-boot `main` |
| `openwrt-ananas/` | openwrt `main` |
| `linux-ananas/` | linux 7.4-rc4 |
| `refbox/` | lab tooling, see `docs/RUNBOOK.md` |

Each has `UPSTREAM_BASE`, `patches/`, `apply.sh`.

## Status

- Only tested on the TETRA. Other OpenWrt platforms should work but haven't been tried.
- More tools are being sorted and pushed: some outdated, some drafts. About 1 GB of tests from the
  board's NAND will follow, with docs.

Contributions welcome.

## License

New files: GPL-2.0-or-later. Patches keep the license of the file they touch.
