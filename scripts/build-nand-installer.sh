#!/usr/bin/env bash
# Build the temporary RAM disk; this does not access the board.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
bash tests/check.sh nand-rootfs
: "${NAND_DEBS:=$PWD/build/nand-install/verified-debs}"
work=$(mktemp -d "$PWD/build/nand-install.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/extract" "$work/root"/{bin,dev,lib/arm-linux-gnueabihf,payload,proc,sbin,sys,target}
(
    cd "$NAND_DEBS"
    sha256sum -c <<'SUMS'
8b35210e08d559ecc0ddb660dd96f6f9694f69eb27f1dc608f5eeda56d94509e  busybox-static_1.37.0-6+b9_armhf.deb
133608a767419805308915d2ff1fce3c498aef7d6c485f86b506e19c581a395e  mtd-utils_2.3.0-1_armhf.deb
SUMS
    for f in busybox-static_1.37.0-6+b9_armhf.deb mtd-utils_2.3.0-1_armhf.deb; do
        bsdtar -xOf "$f" data.tar.xz | bsdtar -xf - -C "$work/extract"
    done
)
install -m755 boot/nand-install-init.sh "$work/root/init"
install -m755 "$work/extract/usr/bin/busybox" "$work/root/bin/busybox"
install -m755 "$work/extract/usr/sbin/"{ubiformat,ubiattach,ubidetach} "$work/root/sbin"
for f in ld-linux-armhf.so.3 libc.so.6; do
    debugfs -R "dump /usr/lib/arm-linux-gnueabihf/$f $work/root/lib/arm-linux-gnueabihf/$f" out/rootfs.ext4 >/dev/null
    test -s "$work/root/lib/arm-linux-gnueabihf/$f"
    chmod 0755 "$work/root/lib/arm-linux-gnueabihf/$f"
done
ln -s arm-linux-gnueabihf/ld-linux-armhf.so.3 "$work/root/lib/ld-linux-armhf.so.3"
cp out/nand/rootfs.ubi "$work/root/payload/"
cp out/nand/rootfs.ubi.sha256 "$work/root/payload/image.sha256"
# Hash the full logical data area of the written UBI volume, excluding EC/VID headers.
python3 - "$work/root/payload" <<'PY'
from hashlib import sha256
from pathlib import Path
from struct import unpack_from
from sys import argv
p = Path(argv[1]); lebs = {}
with (p / 'rootfs.ubi').open('rb') as f:
    while peb := f.read(131072):
        vol, leb = unpack_from('>II', peb, 2048 + 8)
        if vol == 0:
            lebs[leb] = peb[4096:]
h = sha256()
for i in range(len(lebs)):
    h.update(lebs[i])
(p / 'volume.check').write_text(f'{len(lebs) * 126976} {h.hexdigest()}\n')
PY
(cd "$work/root" && find . -print0 | sort -z | cpio -o --quiet -0 -H newc --owner=0:0) >"$work/initramfs.cpio"
mkimage -A arm -O linux -T ramdisk -C none -n 'S9 Debian NAND RAM installer' \
    -d "$work/initramfs.cpio" "$work/uInstallrd"
install -m600 "$work/uInstallrd" out/nand/uInstallrd
