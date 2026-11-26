#!/usr/bin/env bash
# Build and inspect an offline external-profile module, never program or deploy.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
la="$root/logic-analyzer"
ksrc="$root/build/src/linux-6.18.64-nand"
kobj="$root/build/linux-nand"
work="$root/build/logic-analyzer/linux/external-hp32-audit"
cross=${CROSS_COMPILE:-arm-linux-gnueabihf-}
# Notes measured on the deployed Debian NAND kernel. This is not the SD/JTAG build.
expected_notes=3391f8569a7425359a21bc52c1da6167eb832ec71649d7876d8e944d0a954b35
expected_symvers=8a16c09205aee722101f56d647e19b32b6150c82e16bfef352a1312e149ca23a

fail() { echo "external HP32 audit: $*" >&2; exit 1; }
if (( $# )); then
    fail 'no arguments accepted (no image input)'
fi
mkdir -p -- "$work"
cd -- "$work"
rm -f -- SHA256SUMS # Never certify stale output after a failed run.
[[ -s "$kobj/Module.symvers" && -s "$kobj/vmlinux" && -f "$ksrc/Makefile" &&
   $(cat "$kobj/include/config/kernel.release") == 6.18.64 &&
   $(realpath -e -- "$kobj/source") == "$ksrc" ]] || fail 'exact NAND kernel tree is required'
grep -qx 'CONFIG_ARCH_ZYNQ=y' "$kobj/.config"
grep -qx '# CONFIG_MODULE_UNLOAD is not set' "$kobj/.config"
printf '%s  %s\n' "$expected_symvers" "$kobj/Module.symvers" | sha256sum -c --strict -
python3 "$la/tests/verify_ddr_xsa.py" --external --hp-width 32

stage=$(mktemp -d "$work/.audit.XXXXXXXX")
trap 'rm -r -- "$stage"' EXIT
"${cross}objcopy" --dump-section .notes="$stage/kernel.notes" "$kobj/vmlinux" "$stage/vmlinux.copy"
printf '%s  %s\n' "$expected_notes" "$stage/kernel.notes" | sha256sum -c --strict -
module="$stage/module"
mkdir -- "$module"
device="$la/software/linux/device"
cp -- "$device/Kbuild.external" "$module/Kbuild"
cp -- "$device"/{ddr.c,ddr_image.S,s9_ddr_transaction.c,s9_ddr_transaction.h,s9_ddr_profile.h,s9_la_uapi.h,s9_la_validate.h} "$module/"
cp -- "$la/software/common/la_mmio.h" "$module/"
make -C "$ksrc" O="$kobj" ARCH=arm CROSS_COMPILE="$cross" M="$module" W=1 modules

ko="$module/s9_la_external.ko"
header=$(LC_ALL=C "${cross}readelf" -h "$ko")
grep -Eq 'Class:[[:space:]]+ELF32$' <<< "$header"
grep -Eq 'Data:[[:space:]]+.*little endian$' <<< "$header"
grep -Eq 'Type:[[:space:]]+REL \(Relocatable file\)$' <<< "$header"
grep -Eq 'Machine:[[:space:]]+ARM$' <<< "$header"
[[ $(modinfo -F name "$ko") == s9_la_external ]] || fail 'wrong module name'
[[ $(modinfo -F s9_pcap "$ko") == 'audit-only; no PCAP image' ]] || fail 'missing audit-only metadata'
[[ $(modinfo -F vermagic "$ko") == '6.18.64 SMP ARMv7 p2v8 ' ]] || fail 'wrong NAND kernel vermagic'
relocs=$("${cross}objdump" -r "$module/ddr.o")
grep -Eq 'R_ARM_[^[:space:]]+[[:space:]]+s9_ddr_capture_external$' <<< "$relocs" || fail 'missing external capture call'
if grep -Eq 'R_ARM_[^[:space:]]+[[:space:]]+s9_ddr_capture$' <<< "$relocs"; then
    fail 'internal capture call in external driver'
fi
# Check both the assembly input and the final linked positions. The assembly
# object must contain no loadable payload in .rodata or any other section.
for object in "$module/ddr_image.o" "$ko"; do
    symbols=$("${cross}nm" -P "$object")
    start=$(awk '$1=="s9_ddr_pcap_start" && $2=="R" { print $3 }' <<< "$symbols")
    end=$(awk '$1=="s9_ddr_pcap_end" && $2=="R" { print $3 }' <<< "$symbols")
    [[ -n "$start" && "$start" == "$end" ]] || fail "nonzero PCAP span in $object"
done
"${cross}objdump" -h "$module/ddr_image.o" | awk '
    $1 ~ /^[0-9]+$/ { size=$3; if ($2 == ".rodata") rodata=1; next }
    /ALLOC/ && size ~ /[^0]/ { data=1 }
    END { exit (!rodata || data) }' || fail 'unexpected loadable data in ddr_image.o'

install -m 0600 -- "$ko" "$module/ddr.o" "$module/ddr_image.o" .
printf '%s\n' "$expected_notes" > kernel-notes.sha256
sha256sum s9_la_external.ko ddr.o ddr_image.o kernel-notes.sha256 > "$stage/SHA256SUMS"
sha256sum -c --strict "$stage/SHA256SUMS"
mv -T -- "$stage/SHA256SUMS" SHA256SUMS
printf 'PASS: external HP32 audit-only ARM module; exact NAND kernel, external-only call, zero PCAP bytes.\n%s\n' "$work/s9_la_external.ko"
