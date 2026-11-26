#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/ram-probe/root/{proc,sys,dev} out/boot
cc=${CROSS_COMPILE:-arm-linux-gnueabihf-}gcc
link_flags=()
if "$cc" -Q --help=common | grep -- -flink-libatomic >/dev/null; then
    link_flags+=(-fno-link-libatomic)
fi
"$cc" -Os -Wall -Wextra -Werror -static -s "${link_flags[@]}" \
    boot/ram-probe.c -o build/ram-probe/root/init
(cd build/ram-probe/root && find . -print0 | sort -z | cpio -o --null -H newc --quiet --owner=0:0) \
    > build/ram-probe/initramfs.cpio
# U-Boot's legacy ramdisk wrapper is used rather than enabling raw initrds.
mkimage -A arm -O linux -T ramdisk -C none -n 'S9 RAM-only smoke-test initramfs' \
    -d build/ram-probe/initramfs.cpio out/boot/s9-ram-probe.uimg
install -m644 boot/load-ram-probe.tcl out/boot/load-ram-probe.tcl
