#!/usr/bin/env bash
set -euo pipefail
stage=$(mktemp -d)
tar -xf /base.tar -C "$stage"
# Container export includes a marker that makes systemd generate a second getty.
rm -f -- "$stage/.dockerenv"
cp -a /project/overlay "$stage/s9-overlay"
install -m755 /project/provision-guest.sh "$stage/s9-provision.sh"
# Pass the salted hash using a disposable separate read-only drive, not in
# the kernel command line, console, or ext4 journal.
secret=$(mktemp)
dd of="$secret" bs=512 count=1 iflag=fullblock conv=sync status=none
img=$(mktemp /out/.s9-rootfs.XXXXXXXX)
trap 'rm -f "$img" "$secret"' EXIT
truncate -s 1024M "$img"
mkfs.ext4 -q -F -L s9-root -d "$stage" "$img"
# With these devices attached in this order, QEMU virt probes the
# read-only credential disk before the root disk. The guest checks both.
timeout 20m qemu-system-arm -M virt -cpu cortex-a15 -smp 2 -m 768 -nographic -monitor none -no-reboot \
    -kernel /qemu-zImage -append 'console=ttyAMA0 root=/dev/vdb rw rootwait panic=-1 ip=dhcp init=/s9-provision.sh' \
    -drive "if=none,id=root,format=raw,file=$img" -device virtio-blk-device,drive=root \
    -drive "if=none,id=secret,readonly=on,format=raw,file=$secret" -device virtio-blk-device,drive=secret \
    -netdev user,id=net -device virtio-net-device,netdev=net | tee /tmp/qemu-console.log
grep -Fq 'S9 ARMHF VM provisioning passed' /tmp/qemu-console.log
e2fsck -fn "$img"
debugfs -R 'cat /usr/share/s9-debian-packages.tsv' "$img" > /out/debian-packages.tsv.tmp
chown "$HOST_UID:$HOST_GID" "$img" /out/debian-packages.tsv.tmp
chmod 0644 "$img" /out/debian-packages.tsv.tmp
mv -f "$img" /out/rootfs.ext4
mv -f /out/debian-packages.tsv.tmp /out/debian-packages.tsv
