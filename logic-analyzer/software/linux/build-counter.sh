#!/usr/bin/env bash
# Build the RAM-only Linux internal-counter driver for the existing NAND kernel.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
linux="$root/logic-analyzer/software/linux"
kobj="$root/build/linux-nand"
ksrc="$root/build/src/linux-6.18.64-nand"
work="$root/build/logic-analyzer/linux/counter"
bootgen=${BOOTGEN:-/opt/Xilinx/2025.1/Vivado/bin/bootgen}
cross=${CROSS_COMPILE:-arm-linux-gnueabihf-}
design="$root/logic-analyzer/hardware/vivado/ant_s9_logic_analyzer_test"
bit=${1:-"$design/ant_s9_logic_analyzer_test.runs/impl_1/system_wrapper.bit"}
expected_bit=285cb8c4058183cfde26b961b0a5e9f02ea4d9d298b6d19800acd50e160c04c0
expected_pcap=9fcf19876d5d082967d91e138f329c0b42bda807312701e2b7c1f13989be72cd

[[ -s "$kobj/Module.symvers" && $(cat "$kobj/include/config/kernel.release") == 6.18.64 ]]
grep -qx '# CONFIG_MODULE_UNLOAD is not set' "$kobj/.config"
mkdir -p -- "$work/module" "$work/package"
rm -f -- "$work/package/SHA256SUMS" # Do not expose a stale bundle after a failed rebuild.
cp -- "$bit" "$work/counter.bit"
printf '%s  %s\n' "$expected_bit" "$work/counter.bit" | sha256sum -c --strict -
cd -- "$work"
printf 'all: { counter.bit }\n' > counter.bif
"$bootgen" -arch zynq -image counter.bif -process_bitstream bin -w
printf '%s  %s\n' "$expected_pcap" counter.bit.bin | sha256sum -c --strict -
cp -- counter.bit.bin module/counter.pcap.bin
cp -- "$linux"/device/{Kbuild,counter.c,counter_image.S,s9_la_uapi.h,s9_la_validate.h} module/
cp -- "$linux"/../common/la_mmio.{c,h} module/
make -C "$ksrc" O="$kobj" ARCH=arm CROSS_COMPILE="$cross" M="$work/module" W=1 modules
install -m 0600 -- module/s9_la_counter.ko package/
"${cross}gcc" -std=c11 -O2 -Wall -Wextra -Werror -fstack-protector-strong \
    -D_FORTIFY_SOURCE=2 -Wl,--as-needed,-z,relro,-z,now \
    -I"$linux/device" "$linux/device/counter_smoke.c" -o package/counter-smoke
"${cross}objcopy" --dump-section .notes="$work/kernel.notes" "$kobj/vmlinux" "$work/vmlinux.notes-copy"
rm -- "$work/vmlinux.notes-copy"
sha256sum "$work/kernel.notes" | cut -d' ' -f1 > package/kernel-notes.sha256
(cd package && sha256sum s9_la_counter.ko counter-smoke kernel-notes.sha256 > SHA256SUMS)
