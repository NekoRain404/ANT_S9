#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=2026.10
archive=build/downloads/u-boot-$version.tar.gz
mkdir -p build/{downloads,src,uboot} out/boot
if [[ ! -s $archive ]]; then
  curl -fL --retry 3 "https://ftp.denx.de/pub/u-boot/u-boot-$version.tar.gz" -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
printf '%s  %s\n' f943a88389c8fd70a6b0d061a88267465e143c7ca6ea2b75837ab20f5b60c739 "$archive" | sha256sum -c -
src=$PWD/build/src/u-boot-$version
out=$PWD/build/uboot
cross=${CROSS_COMPILE:-arm-linux-gnueabihf-}
[[ -f $src/configs/bitmain_antminer_s9_defconfig ]] || tar -xf "$archive" -C build/src
make_uboot() { make -C "$src" O="$out" ARCH=arm CROSS_COMPILE="$cross" "$@"; }
make_uboot bitmain_antminer_s9_defconfig
bootcmd='if fatload mmc 0:1 0x03000000 boot.scr; then source 0x03000000; fi'
"$src/scripts/config" --file "$out/.config" \
  -e ENV_IS_NOWHERE -d ENV_IS_IN_FAT -d ENV_IS_IN_NAND -d USE_PREBOOT -d BOOTCOUNT_LIMIT \
  -d CMD_NAND -d MTD_RAW_NAND -d SPL_NAND_SUPPORT -d WATCHDOG_AUTOSTART \
  -d TOOLS_MKEFICAPSULE -d TOOLS_KWBIMAGE -d TOOLS_LIBCRYPTO -d SPL_FIT -d SPL_LOAD_FIT -e SPL_LEGACY_IMAGE_FORMAT \
  -e SPL_RAM_DEVICE -e SPL_MMC -e SPL_FS_FAT -d SPL_SYS_MMCSD_RAW_MODE -e SPL_LEGACY_IMAGE_CRC_CHECK -d SPL_RAW_IMAGE_SUPPORT \
  --set-str SPL_FS_LOAD_PAYLOAD_NAME u-boot.img \
  -e USE_BOOTCOMMAND -e CMD_SOURCE -e LEGACY_IMAGE_FORMAT -e CMD_FPGA_LOADB \
  --set-str BOOTCOMMAND "$bootcmd" --set-val BOOTDELAY 3
make_uboot olddefconfig
for s in ENV_IS_NOWHERE SPL_RAM_DEVICE SPL_MMC SPL_FS_FAT SPL_LEGACY_IMAGE_FORMAT CMD_SOURCE CMD_FPGA_LOADB; do
  grep -qx "CONFIG_$s=y" "$out/.config" || { echo "Missing CONFIG_$s" >&2; exit 1; }
done
! grep -Eq '^CONFIG_(MTD_RAW_NAND|CMD_NAND|SPL_NAND_SUPPORT|ENV_IS_IN_NAND|ENV_IS_IN_FAT|USE_PREBOOT|SPL_LOAD_FIT)=y$' "$out/.config" || exit 1
make_uboot -j"${JOBS:-$(nproc)}"
strings "$out/u-boot.img" >"$out/u-boot.strings"
grep -Fxq "bootcmd=$bootcmd" "$out/u-boot.strings"
for name in boot boot-pl; do
  "$out/tools/mkimage" -A arm -O u-boot -T script -C none -n "S9 $name" -d "boot/$name.cmd" "out/boot/$name.scr"
done
install -m644 "$out/spl/boot.bin" out/boot/BOOT.bin
install -m644 "$out/spl/u-boot-spl" "$out/spl/u-boot-spl.bin" "$out/u-boot.img" out/boot/
"${cross}nm" -n "$out/spl/u-boot-spl" > "$out/spl-symbols.txt"
entry=$(awk '$3=="_start" {print "0x"$1}' "$out/spl-symbols.txt")
break_at=$(awk '$3=="spl_boot_device" {print "0x"$1}' "$out/spl-symbols.txt")
[[ $entry =~ ^0x[0-9a-f]+$ && $break_at =~ ^0x[0-9a-f]+$ ]]
python3 - "$out/u-boot.img" "$entry" "$break_at" <<'PY'
import pathlib, struct, sys, zlib
p, spl, bp = sys.argv[1:]
b = pathlib.Path(p).read_bytes()
magic, hcrc, _, size, load, entry, dcrc = struct.unpack('>7I', b[:28])
assert magic == 0x27051956 and load == entry == 0x04000000
assert len(b) == size + 64 and zlib.crc32(b[64:]) == dcrc
assert zlib.crc32(b[:4] + bytes(4) + b[8:64]) == hcrc
assert (int(bp, 16) & ~1) in range(int(spl, 16), int(spl, 16) + pathlib.Path('out/boot/u-boot-spl.bin').stat().st_size)
pathlib.Path('out/boot/jtag-addresses.tcl').write_text(
    f'set spl_base {spl}\nset spl_break {int(bp,16) & ~1:#010x}\nset uboot_header {load-64:#010x}\n')
PY
install -m644 boot/jtag.tcl out/boot/jtag.tcl
