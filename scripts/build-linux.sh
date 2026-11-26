#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=6.18.64
archive=build/downloads/linux-$version.tar.xz
mkdir -p build/{downloads,src,linux} out/boot
if [[ ! -s $archive ]]; then
  curl -fL --retry 3 "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$version.tar.xz" -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
printf '%s  %s\n' 020d45510c539972e6f14c5c71566878d3b7ef56fb082b3e09134f2ebaade562 "$archive" | sha256sum -c -
src=$PWD/build/src/linux-$version
out=$PWD/build/linux
[[ -f $src/drivers/mtd/nand/raw/pl35x-nand-controller.c ]] || tar -xf "$archive" -C build/src
patchfile=$PWD/linux/patches/0001-s9-protect-factory-nand.patch
if patch --dry-run -fs -d "$src" -p1 < "$patchfile"; then
  patch -fs -d "$src" -p1 < "$patchfile"
else
  patch --dry-run -Rfs -d "$src" -p1 < "$patchfile"
fi
cp linux/{antminer-s9-512.dts,antminer-s9-512-pl.dts,s9-base.dtsi} "$src/arch/arm/boot/dts/xilinx/"
make_linux() { make -C "$src" O="$out" ARCH=arm CROSS_COMPILE="${CROSS_COMPILE:-arm-linux-gnueabihf-}" "$@"; }
make_linux KCONFIG_ALLCONFIG="$PWD/linux/kernel.config" allnoconfig
for symbol in ARCH_ZYNQ SMP VFP BINFMT_ELF DEVTMPFS EXT4_FS MSDOS_PARTITION \
  SERIAL_XILINX_PS_UART_CONSOLE MMC_BLOCK MMC_SDHCI_OF_ARASAN MACB PINCTRL_ZYNQ \
  MTD_OF_PARTS MTD_NAND_PL35X GPIO_XILINX CGROUPS INOTIFY_USER COMPAT_32BIT_TIME FILE_LOCKING KUSER_HELPERS; do
  grep -qx "CONFIG_${symbol}=y" "$out/.config" || { echo "Required kernel option $symbol unavailable" >&2; exit 1; }
done
grep -qx '# CONFIG_MTD_PARTITIONED_MASTER is not set' "$out/.config"
make_linux -j"${JOBS:-$(nproc)}" zImage xilinx/antminer-s9-512.dtb xilinx/antminer-s9-512-pl.dtb
cp "$out/arch/arm/boot/zImage" out/boot/
cp "$out/arch/arm/boot/dts/xilinx/"antminer-s9-512{,-pl}.dtb out/boot/
