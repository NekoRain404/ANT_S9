#!/usr/bin/env bash
# Keep all NAND-specific source, build and output files separate from SD/JTAG.
set -euo pipefail
cd "$(dirname "$0")/.."
base=$PWD/build/src/linux-6.18.64
src=$PWD/build/src/linux-6.18.64-nand
obj=$PWD/build/linux-nand
out=$PWD/out/nand
cc=${CROSS_COMPILE:-arm-linux-gnueabihf-}
test -f "$base/drivers/mtd/nand/raw/pl35x-nand-controller.c" || {
    echo 'Run scripts/build-linux.sh to prepare the protected base source.' >&2; exit 1;
}
if [[ ! -d $src ]]; then
    cp -a --reflink=auto "$base" "$src.tmp"
    mv "$src.tmp" "$src"
fi
p=$PWD/linux/patches/0002-s9-nand-runtime.patch
if patch -fs --dry-run -d "$src" -p1 <"$p"; then
    patch -fs -d "$src" -p1 <"$p"
else
    patch -Rfs --dry-run -d "$src" -p1 <"$p"
fi
mkdir -p "$obj" "$out"
cat linux/{kernel,nand}.config >"$obj/nand.config"
make_linux() { make -C "$src" O="$obj" ARCH=arm CROSS_COMPILE="$cc" "$@"; }
make_linux KCONFIG_ALLCONFIG="$obj/nand.config" allnoconfig
for symbol in MTD_UBI UBIFS_FS UBIFS_FS_ZSTD MTD_NAND_PL35X MTD_OF_PARTS; do
    grep -qx "CONFIG_${symbol}=y" "$obj/.config"
done
grep -qx '# CONFIG_MTD_PARTITIONED_MASTER is not set' "$obj/.config"
make_linux -j"${JOBS:-$(nproc)}" zImage
"${cc}gcc" -E -P -x assembler-with-cpp -nostdinc -undef -D__DTS__ \
    -I "$src/include" -I "$src/arch/arm/boot/dts/xilinx" \
    linux/antminer-s9-512-nand.dts | dtc -I dts -O dtb -o "$out/antminer-s9-512-nand.dtb"
mkimage -A arm -O linux -T kernel -C none -a 0x8000 -e 0x8000 -n 'S9 Debian NAND Linux 6.18.64' \
    -d "$obj/arch/arm/boot/zImage" "$out/uImage"
bash tests/check.sh nand-runtime
