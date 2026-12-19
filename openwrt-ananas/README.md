# openwrt-ananas

Squashed TETRA diff against `UPSTREAM_BASE` (openwrt `main`, `ath79_nand`).

- `files/`, `config.seed`: refbox overlay and package seed, copied by `apply.sh`.
- ath9k `557`: AR9340 RTC-domain reset; without it loading ath9k locks AHB and the watchdog fires.
- USB: ChipIdea (`ci_hdrc_usb2` + `phy-ath79-usb`), patches `705`-`707`.

```bash
./apply.sh [tree]          # default ../openwrt, branch tetra
cat config.seed >> ../openwrt/.config && make defconfig
env -u STAGING_DIR make -j$(nproc)
```

Rebase / export:

```bash
git fetch origin && git rebase origin/main
git rev-parse origin/main > ../openwrt-ananas/UPSTREAM_BASE
git diff origin/main..tetra > ../openwrt-ananas/patches/0001-tetra-support.patch
```

`linux-ananas/build.sh` picks up the OpenWrt kernel version itself.
