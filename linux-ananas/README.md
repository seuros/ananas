# linux-ananas

41-patch series against `UPSTREAM_BASE` (7.4-rc4). Not for upstream: includes OpenWrt's ath79 stack.

- `0001-0005`: AR7200 USB PHY, ci-hdrc-usb2 big-endian + optional reset.
- `0006-`: ath79 overlay, swconfig/ar8216, TETRA DTS, ath9k stack, MIPS FORTIFY fix.
- `config/tetra-7.4.config`: no nftables. Initramfs comes from a built OpenWrt tree.
- `build.sh`: vmlinux + DTB -> uImage. `LINUX=.. OPENWRT=.. [O=..] [TFTP=/srv/tftp] ./build.sh`; sets `INITRAMFS_SOURCE`.

```bash
git checkout $(cut -d' ' -f1 UPSTREAM_BASE)
../ananas/linux-ananas/apply.sh .
```
