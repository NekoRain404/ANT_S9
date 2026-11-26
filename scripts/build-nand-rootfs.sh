#!/usr/bin/env bash
# Host-side packaging only. This script never opens a board or an MTD device.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkfs=$(command -v "${MKFS_UBIFS:-mkfs.ubifs}")
ubinize=$(command -v "${UBINIZE:-ubinize}")
mkfs=$(realpath "$mkfs")
ubinize=$(realpath "$ubinize")
test -f out/rootfs.ext4
mkdir -p build out/nand
work=$(mktemp -d "$PWD/build/nand-rootfs.XXXXXXXX")
mounted=0
cleanup() {
    if ((mounted)); then sudo -n umount "$work/src" || return; fi
    sudo -n rm -r -- "$work"
}
trap cleanup EXIT
mkdir "$work/src" "$work/root"
sudo -n mount -t ext4 -o ro,noload,loop "$PWD/out/rootfs.ext4" "$work/src"
mounted=1
sudo -n cp -a "$work/src/." "$work/root/"
sudo -n umount "$work/src"
mounted=0
printf 'ubi0:rootfs / ubifs defaults,noatime 0 0\n' | sudo -n tee "$work/root/etc/fstab" >/dev/null
sudo -n "$mkfs" -r "$work/root" -m 2048 -e 126976 -c 1152 -x zstd -o "$work/rootfs.ubifs"
sudo -n chown -- "$(id -u):$(id -g)" "$work/rootfs.ubifs"
cat >"$work/ubinize.ini" <<EOF
[rootfs]
mode=ubi
image=$work/rootfs.ubifs
vol_id=0
vol_type=dynamic
vol_name=rootfs
vol_flags=autoresize
EOF
"$ubinize" -o "$work/rootfs.ubi" -p 131072 -m 2048 -s 2048 -O 2048 "$work/ubinize.ini"
python3 tests/check-ubi.py "$work/rootfs.ubi"
install -m600 "$work/rootfs.ubi" out/nand/rootfs.ubi
(cd out/nand && sha256sum rootfs.ubi >rootfs.ubi.sha256)
