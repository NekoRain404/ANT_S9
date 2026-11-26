#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  '') with_pl=0;;
  --with-pl) with_pl=1;;
  *) echo "Usage: $0 [--with-pl]" >&2; exit 2;;
esac
files=(BOOT.bin u-boot.img boot.scr zImage antminer-s9-512.dtb)
if ((with_pl)); then files+=(boot-pl.scr s9_pl.bit antminer-s9-512-pl.dtb); fi
for file in "${files[@]}"; do test -s "out/boot/$file" || { echo "Missing out/boot/$file" >&2; exit 1; }; done
root=out/rootfs.ext4
test -f "$root" && test ! -L "$root"
root_bytes=$(stat -c %s "$root")
((root_bytes > 0 && root_bytes % 512 == 0))
start_boot=8192 # 4 MiB alignment, 512-byte sectors
boot_sectors=131072 # 64 MiB FAT32
start_root=$((start_boot + boot_sectors))
root_sectors=$((root_bytes / 512))
image=$(mktemp "$PWD/out/.ant-s9-image.XXXXXXXX")
work=$(mktemp -d "$PWD/build/.image.XXXXXXXX")
trap 'rm -f "$image" "$work/boot.fat"; rmdir "$work"' EXIT
truncate -s "$(((start_root + root_sectors) * 512))" "$image"
sfdisk --no-reread --no-tell-kernel "$image" <<PARTITIONS
label: dos
label-id: 0x5310a950
unit: sectors

start=$start_boot, size=$boot_sectors, type=c, bootable
start=$start_root, size=$root_sectors, type=83
PARTITIONS
truncate -s "$((boot_sectors * 512))" "$work/boot.fat"
# Always operate on ordinary build files; never require loop/mount privileges.
docker run --rm --user "$(id -u):$(id -g)" \
  -v "$work:/work" -v "$PWD/out/boot:/bootfiles:ro" \
  "${S9_BUILDER_IMAGE:-ant-s9-rootfs-builder:trixie}" bash -euc '
    mkfs.vfat -F 32 -n S9BOOT /work/boot.fat
    for file in "$@"; do mcopy -i /work/boot.fat "/bootfiles/$file" ::; done
    fsck.vfat -n /work/boot.fat
    mdir -i /work/boot.fat ::
' builder "${files[@]}"
dd if="$work/boot.fat" of="$image" bs=1M seek=$((start_boot / 2048)) conv=notrunc,sparse status=none
dd if="$root" of="$image" bs=1M seek=$((start_root / 2048)) conv=notrunc,sparse status=none
cmp --ignore-initial="0:$((start_boot * 512))" --bytes="$((boot_sectors * 512))" "$work/boot.fat" "$image"
cmp --ignore-initial="0:$((start_root * 512))" --bytes="$root_bytes" "$root" "$image"
sfdisk --verify "$image"
chmod 0644 "$image"
mv "$image" out/ant-s9-debian.img
(cd out && sha256sum ant-s9-debian.img > ant-s9-debian.img.sha256)
