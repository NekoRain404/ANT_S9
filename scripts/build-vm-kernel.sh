#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=6.18.64
src=$PWD/build/src/linux-$version
out=$PWD/build/linux-vm
[[ -d $src ]] || { echo 'Run scripts/build-linux.sh first' >&2; exit 1; }
mkdir -p "$out"
cat linux/kernel.config rootfs/qemu.config > "$out/qemu.config"
kmake() { make -C "$src" O="$out" ARCH=arm CROSS_COMPILE="${CROSS_COMPILE:-arm-linux-gnueabihf-}" "$@"; }
kmake KCONFIG_ALLCONFIG="$out/qemu.config" allnoconfig
for sym in ARCH_VIRT VIRTIO_MMIO VIRTIO_BLK VIRTIO_NET COMPAT_32BIT_TIME FILE_LOCKING MAGIC_SYSRQ IP_PNP_DHCP SERIAL_AMBA_PL011_CONSOLE; do
  grep -qx "CONFIG_$sym=y" "$out/.config" || { echo "Missing VM kernel option $sym" >&2; exit 1; }
done
kmake -j"${JOBS:-$(nproc)}" zImage
