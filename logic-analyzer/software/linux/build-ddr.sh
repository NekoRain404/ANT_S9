#!/usr/bin/env bash
# Local only. Hash-pin the reviewed internal image and cross-build for NAND.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
linux="$root/logic-analyzer/software/linux"
kobj="$root/build/linux-nand"
ksrc="$root/build/src/linux-6.18.64-nand"
work="$root/build/logic-analyzer/linux/ddr-hp32"
bootgen=${BOOTGEN:-/opt/Xilinx/2025.1/Vivado/bin/bootgen}
cross=${CROSS_COMPILE:-arm-linux-gnueabihf-}
expected_bit=30555f886b12e69e196069a0802746d14e70c781192f2d840131413f53e4ffe2
expected_pcap=41ecd47ca32048cf8a5a04ec959c0c8eb4484ebf6f24f3c68865f7a06a90ebdd

mkdir -p -- "$work"
cd -- "$work"
rm -f -- package/SHA256SUMS # Never recognize a stale or partially rebuilt bundle.
[[ -s "$kobj/Module.symvers" && $(cat "$kobj/include/config/kernel.release") == 6.18.64 ]]
python3 "$root/logic-analyzer/tests/verify_ddr_xsa.py" --hp-width 32
grep -qx '# CONFIG_MODULE_UNLOAD is not set' "$kobj/.config"
printf '%s  ddr.bit\n' "$expected_bit" | sha256sum -c --strict -
printf 'all: { ddr.bit }\n' > ddr.bif
"$bootgen" -arch zynq -image ddr.bif -process_bitstream bin -w
printf '%s  ddr.bit.bin\n' "$expected_pcap" | sha256sum -c --strict -
mkdir -p -- module package
cp -- ddr.bit.bin module/ddr.pcap.bin
cp -- "$linux/device/Kbuild.ddr" module/Kbuild
cp -- "$linux"/device/{ddr.c,ddr_image.S,s9_ddr_transaction.c,s9_ddr_transaction.h,s9_ddr_profile.h,s9_la_uapi.h,s9_la_validate.h} module/
cp -- "$linux/../common/la_mmio.h" module/
make -C "$ksrc" O="$kobj" ARCH=arm CROSS_COMPILE="$cross" M="$work/module" W=1 modules
install -m 0600 -- module/s9_la_ddr.ko package/
"${cross}gcc" -std=c11 -O2 -Wall -Wextra -Werror -fstack-protector-strong \
    -D_FORTIFY_SOURCE=2 -Wl,--as-needed,-z,relro,-z,now \
    -I"$linux/../common" "$linux/device/ddr_smoke.c" -o package/ddr-smoke
"${cross}objcopy" --dump-section .notes="$work/kernel.notes" "$kobj/vmlinux" "$work/vmlinux.notes-copy"
rm -- "$work/vmlinux.notes-copy"
sha256sum "$work/kernel.notes" | cut -d' ' -f1 > package/kernel-notes.sha256
(cd package && sha256sum s9_la_ddr.ko ddr-smoke kernel-notes.sha256 > SHA256SUMS && sha256sum -c --strict SHA256SUMS)
