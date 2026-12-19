#!/bin/bash
# Build the TETRA 7.4 uImage (vmlinux + appended DTB, OpenWrt initramfs).
# Env: LINUX (kernel tree), OPENWRT (built openwrt tree), O (out dir), TFTP (stage dir, optional).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
LINUX=$(realpath "${LINUX:-$here/../../linux}")
OPENWRT=$(realpath "${OPENWRT:-$here/../../openwrt}")
O=$(realpath -m "${O:-$LINUX/out-tetra}")
TFTP=${TFTP:-}

toolchain=$(echo "$OPENWRT"/staging_dir/toolchain-mips_24kc_gcc-*_musl)
export PATH=$toolchain/bin:$PATH STAGING_DIR=$OPENWRT/staging_dir
tgt=$OPENWRT/build_dir/target-mips_24kc_musl
cpio_list=$(ls "$tgt"/linux-ath79_nand/linux-*.init-cpio-list | tail -1)

mkdir -p "$O"
[ -f "$O/.config" ] || cp "$here/config/tetra-7.4.config" "$O/.config"
"$LINUX/scripts/config" --file "$O/.config" --set-str INITRAMFS_SOURCE \
  "$tgt/root-ath79 $cpio_list $OPENWRT/target/linux/generic/image/initramfs-base-files.txt"

make -C "$LINUX" -j"$(nproc)" ARCH=mips CROSS_COMPILE=mips-openwrt-linux-musl- O="$O" olddefconfig vmlinux dtbs

mips-openwrt-linux-musl-objcopy -O binary -R .reginfo -R .notes -R .note -R .comment -R .mdebug -S "$O/vmlinux" "$O/vmlinux.bin"
cat "$O/vmlinux.bin" "$O/arch/mips/boot/dts/qca/ar9344_hak5_pineapple-tetra.dtb" > "$O/vmlinux-dtb.bin"
entry=$(readelf -h "$O/vmlinux" | awk '/Entry/{print $4}')
mkimage -A mips -O linux -T kernel -C none -a 0x80060000 -e "$entry" -n "7.4-rc4 TETRA" \
  -d "$O/vmlinux-dtb.bin" "$O/tetra-74.bin" >/dev/null
echo "built $O/tetra-74.bin entry=$entry"
[ -z "$TFTP" ] || { cp "$O/tetra-74.bin" "$TFTP/tetra-74.bin" 2>/dev/null || sudo cp "$O/tetra-74.bin" "$TFTP/tetra-74.bin"; echo "staged $TFTP/tetra-74.bin"; }
