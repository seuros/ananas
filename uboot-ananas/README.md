# uboot-ananas

Squashed TETRA diff against `UPSTREAM_BASE` (u-boot `main`; `master` is dead since v2026.07).

- `u-boot.bin` must fit 655360 bytes (SPI `u-boot`). 647568 at current pin.
- ag7xxx switch/PHY reset waits are bounded; unbounded hangs `Net:` after a kernel crash.

```bash
./apply.sh [tree]          # default ../u-boot, branch tetra
make hak5_tetra_defconfig CROSS_COMPILE=mips-openwrt-linux-musl-
make -j$(nproc) CROSS_COMPILE=mips-openwrt-linux-musl-
```

Rebase / export:

```bash
git fetch origin && git rebase origin/main
git rev-parse origin/main > ../uboot-ananas/UPSTREAM_BASE
git diff origin/main..tetra > ../uboot-ananas/patches/0001-tetra-support.patch
```
