#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
src=$PWD/build/src/linux-6.18.64
out=$PWD/out/nand-inspect
cc=${CROSS_COMPILE:-arm-linux-gnueabihf-}gcc
if [[ ! -s out/boot/zImage || ! -f $src/arch/arm/boot/dts/xilinx/zynq-7000.dtsi ]] ||
   ! grep -Fq 'mtd->flags &= ~MTD_WRITEABLE' "$src/drivers/mtd/nand/raw/pl35x-nand-controller.c"; then
    echo 'Build the factory-protected Linux profile with scripts/build-linux.sh first.' >&2
    exit 1
fi
mkdir -p "$out" build/nand-inspect/root/{dev,sys}
"$cc" -E -P -x assembler-with-cpp -nostdinc -undef -D__DTS__ \
    -I "$src/include" -I "$src/arch/arm/boot/dts/xilinx" \
    linux/antminer-s9-512-nand-inspect.dts |
    dtc -I dts -O dtb -o "$out/antminer-s9-512-nand-inspect.dtb"
flags=()
if "$cc" -Q --help=common | grep -- -flink-libatomic >/dev/null; then
    flags+=(-fno-link-libatomic)
fi
"$cc" -Os -Wall -Wextra -Werror -static -s "${flags[@]}" \
    boot/nand-inspect.c -o build/nand-inspect/root/init
(cd build/nand-inspect/root && printf './dev\n./sys\n./init\n' | cpio -o -H newc --quiet --owner=0:0) \
    >build/nand-inspect/initramfs.cpio
mkimage -A arm -O linux -T kernel -C none -a 0x8000 -e 0x8000 \
    -n 'S9 read-only NAND inspection' -d out/boot/zImage "$out/uImage"
mkimage -A arm -O linux -T ramdisk -C none -n 'S9 NAND RAM probe' \
    -d build/nand-inspect/initramfs.cpio "$out/uInitrd"
