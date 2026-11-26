#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-linux}" in
  linux)
    dt=out/boot/antminer-s9-512.dtb
    test -s out/boot/zImage && test -s "$dt" || { echo 'Linux zImage/DTB missing' >&2; exit 1; }
    [[ $(fdtget -tx "$dt" /memory@0 reg) == '0 20000000' ]]
    [[ $(fdtget -ts "$dt" /chosen stdout-path) == 'serial0:115200n8' ]]
    for alias in mmc0 ethernet0 serial0 nand0; do
        [[ $(fdtget -ts "$dt" "$(fdtget -ts "$dt" /aliases "$alias")" status) == okay ]]
    done
    fdtget "$dt" "$(fdtget -ts "$dt" /aliases mmc0)" disable-wp >/dev/null
    fdtget "$dt" "$(fdtget -ts "$dt" /aliases nand0)/nand@0/partitions/partition@0" read-only >/dev/null
    ;;
  uboot)
    for f in BOOT.bin u-boot.img u-boot-spl jtag.tcl boot.scr; do test -s "out/boot/$f" || { echo "Missing $f"; exit 1; }; done
    [[ $(grep -c '^CONFIG_ENV_IS_NOWHERE=y$' build/uboot/.config) == 1 ]]
    [[ $(grep -c '^CONFIG_SPL_RAM_DEVICE=y$' build/uboot/.config) == 1 ]]
    dumpimage -l out/boot/u-boot.img | grep -E '^Load Address: 04000000$'
    ;;
  nand-inspect)
    profile=out/nand-inspect
    dt=$profile/antminer-s9-512-nand-inspect.dtb
    test -s "$dt" || { echo 'NAND inspect DTB missing' >&2; exit 1; }
    chip="$(fdtget -ts "$dt" /aliases nand0)/nand@0"
    [[ $(fdtget -tx "$dt" "$chip" nand-ecc-engine) == "$(fdtget -tx "$dt" "$chip" phandle)" ]]
    [[ $(fdtget -tx "$dt" "$chip/partitions/partition@0" reg) == '0 10000000' ]]
    fdtget "$dt" "$chip/partitions/partition@0" read-only >/dev/null
    dumpimage -l "$profile/uImage" | grep -E '^Load Address: 00008000$'
    dumpimage -l "$profile/uInitrd" | grep -F '(uncompressed)' >/dev/null
    dumpimage -l "$profile/uInitrd" | grep -E '^Image Type:.*Linux RAMDisk Image'
    ;;
  nand-runtime)
    profile=out/nand
    dt=$profile/antminer-s9-512-nand.dtb
    test -s "$dt" || { echo 'NAND runtime DTB missing' >&2; exit 1; }
    chip="$(fdtget -ts "$dt" /aliases nand0)/nand@0"
    [[ $(fdtget -ts "$dt" / compatible) == 'bitmain,antminer-s9-debian-nand bitmain,antminer-s9 xlnx,zynq-7000' ]]
    [[ $(fdtget -tx "$dt" "$chip" nand-ecc-engine) == "$(fdtget -tx "$dt" "$chip" phandle)" ]]
    [[ $(fdtget -tx "$dt" "$chip" nand-ecc-strength) == 4 ]]
    [[ $(fdtget -tx "$dt" "$chip" nand-ecc-step-size) == 200 ]]
    parts=$chip/partitions
    [[ $(fdtget -l "$dt" "$parts" | xargs) == 'partition@0 partition@2000000 partition@b000000' ]]
    [[ $(fdtget -tx "$dt" "$parts/partition@0" reg) == '0 2000000' ]]
    [[ $(fdtget -tx "$dt" "$parts/partition@2000000" reg) == '2000000 9000000' ]]
    [[ $(fdtget -tx "$dt" "$parts/partition@b000000" reg) == 'b000000 5000000' ]]
    fdtget "$dt" "$parts/partition@0" read-only >/dev/null
    fdtget "$dt" "$parts/partition@b000000" read-only >/dev/null
    ! fdtget "$dt" "$parts/partition@2000000" read-only >/dev/null 2>&1 || exit 1
    for symbol in MTD_UBI UBIFS_FS UBIFS_FS_ZSTD; do
        grep -qx "CONFIG_${symbol}=y" build/linux-nand/.config
    done
    grep -qx '# CONFIG_MTD_PARTITIONED_MASTER is not set' build/linux-nand/.config
    (($(stat -c %s "$dt") <= 0x20000))
    (($(stat -c %s "$profile/uImage") <= 0x800000))
    dumpimage -l "$profile/uImage" | grep -E '^Load Address: 00008000$'
    dumpimage -l "$profile/uImage" | grep -E '^Entry Point:  00008000$'
    ;;
  nand-rootfs)
    python3 tests/check-ubi.py out/nand/rootfs.ubi
    (cd out/nand && sha256sum -c rootfs.ubi.sha256)
    ;;
  image)
    test -s out/ant-s9-debian.img && test -s out/rootfs.ext4 || { echo 'Image artifacts missing' >&2; exit 1; }
    debugfs -R 'cat /etc/debian_version' out/rootfs.ext4 2>/dev/null | grep -E '^13\.'
    debugfs -R 'cat /var/www/html/index.html' out/rootfs.ext4 2>/dev/null | grep '设备总览' >/dev/null
    debugfs -R 'stat /usr/local/sbin/s9-board-api' out/rootfs.ext4 2>/dev/null | grep -E 'Type: regular.*Mode:  0755' >/dev/null
    debugfs -R 'cat /etc/systemd/system/s9-board-api.service' out/rootfs.ext4 2>/dev/null | grep 'ExecStart=/usr/local/sbin/s9-board-api' >/dev/null
    debugfs -R 'cat /etc/shadow' out/rootfs.ext4 2>/dev/null | grep -E '^root:[!*][^:]*:' >/dev/null
    sfdisk --verify out/ant-s9-debian.img
    ;;
  fpga)
    for f in out/fpga/s9_pl.bit out/fpga/s9_pl.xsa build/vivado/s9_pl.xpr out/fpga/timing_summary.rpt; do
      test -s "$f" || { echo "Missing $f"; exit 1; }
    done
    grep -Fq 'PASS: independent oscillator counters' build/logs/xsim.log
    grep -Fq 'All user specified timing constraints are met.' out/fpga/timing_summary.rpt
    [[ $(fdtget -tx out/boot/antminer-s9-512-pl.dtb /axi/gpio@41200000 reg) == '41200000 10000' ]]
    ! fdtget -tx out/boot/antminer-s9-512.dtb /axi/gpio@41200000 reg >/dev/null 2>&1 || exit 1
    unzip -Z1 out/fpga/s9_pl.xsa | grep -q '\.bit$'
    ;;
  *) exit 2;;
esac
