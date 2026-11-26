#!/bin/busybox sh
# RAM-only installer. Do not boot this image unattended on a production system.
set -eu
export PATH=/bin:/sbin
trap 'echo S9INSTALL_FAILED; while :; do busybox sleep 60; done' EXIT
busybox mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
busybox mount -t sysfs sysfs /sys
busybox mount -t proc proc /proc

check_partition() {
    local dir=$1 offset=$2 size=$3 label=$4 writable=$5 flags
    [ "$(busybox cat "$dir/offset")" = "$offset" ]
    [ "$(busybox cat "$dir/size")" = "$size" ]
    [ "$(busybox cat "$dir/name")" = "$label" ]
    flags=$(busybox cat "$dir/flags")
    [ "$(( (flags & 0x400) != 0 ))" = "$writable" ]
}
set -- /sys/class/mtd/mtd[0-9]*
[ "$#" = 6 ] # three MTD partitions and their three read-only character devices
check_partition /sys/class/mtd/mtd0 0 33554432 factory-boot 0
check_partition /sys/class/mtd/mtd1 33554432 150994944 rootfs 1
check_partition /sys/class/mtd/mtd2 184549376 83886080 factory-upgrade 0
mtd=/sys/class/mtd/mtd1
for pair in type:nand erasesize:131072 writesize:2048 subpagesize:2048 oobsize:64 ecc_strength:4 ecc_step_size:512; do
    [ "$(busybox cat "$mtd/${pair%:*}")" = "${pair#*:}" ]
done
[ ! -e /sys/class/ubi/ubi0 ]
cd /payload
busybox sha256sum -c image.sha256
# The host must explicitly arm this run after seeing the on-board preflight.
echo S9INSTALL_READY
IFS= read -r confirmation
[ "$confirmation" = 'INSTALL ROOTFS' ]
/sbin/ubiformat /dev/mtd1 -y -s 2048 -O 2048 -f rootfs.ubi
/sbin/ubiattach /dev/ubi_ctrl -m 1 -d 0 -O 2048
[ "$(busybox cat /sys/class/ubi/ubi0_0/name)" = rootfs ]
read -r length expected <volume.check
actual=$(busybox head -c "$length" /dev/ubi0_0 | busybox sha256sum)
[ "${actual%% *}" = "$expected" ]
busybox mount -t ubifs -o ro ubi0:rootfs /target
busybox grep -E '^13\.' /target/etc/debian_version
busybox test -x /target/sbin/init
busybox umount /target
/sbin/ubidetach /dev/ubi_ctrl -d 0
busybox sync
echo S9INSTALL_ROOTFS_VERIFIED
while :; do busybox sleep 60; done
