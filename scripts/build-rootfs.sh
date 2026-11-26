#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build out
scripts/build-vm-kernel.sh
builder=${S9_BUILDER_IMAGE:-ant-s9-rootfs-builder:trixie}
if [[ -z ${S9_BUILDER_IMAGE:-} ]]; then docker build -t "$builder" -f rootfs/Dockerfile rootfs; fi
base=debian@sha256:48eaa9c0eb1539be4b068b8239f1c938bd929066f4a7e62f912357f8bd4e915b
docker pull --platform linux/arm/v7 "$base"
ctr=$(docker create --platform linux/arm/v7 "$base" /bin/true)
trap 'docker rm "$ctr" >/dev/null' EXIT
docker export "$ctr" >build/debian-armhf-base.tar
# The image ships with unique local serial credentials, never a shared default.
# Keep the plaintext outside the SD image; make-image never copies this file.
umask 077
[[ -s out/serial-password.txt ]] || openssl rand -hex 12 >out/serial-password.txt
hash=$(openssl passwd -6 -stdin <out/serial-password.txt)
printf 's9:%s\n' "$hash" | docker run --rm -i \
  -e "HOST_UID=$(id -u)" -e "HOST_GID=$(id -g)" \
  -v "$PWD/build/linux-vm/arch/arm/boot/zImage:/qemu-zImage:ro" \
  -v "$PWD/build/debian-armhf-base.tar:/base.tar:ro" -v "$PWD/rootfs:/project:ro" \
  -v "$PWD/out:/out" "$builder" /bin/bash /project/install.sh
# The API is a tiny native ARMHF daemon; compile on the host so the target
# rootfs does not need a compiler or interpreter installed.
api=$(mktemp "$PWD/build/s9-board-api.XXXXXXXX")
arm-linux-gnueabihf-gcc -std=c11 -O2 -Wall -Wextra -Werror \
  -fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wl,--as-needed,-z,relro,-z,now \
  web/board-api.c -o "$api"
debugfs -w -R "write $api /usr/local/sbin/s9-board-api" out/rootfs.ext4 >/dev/null
debugfs -w -R 'set_inode_field /usr/local/sbin/s9-board-api mode 0100755' out/rootfs.ext4 >/dev/null
rm -f "$api"
e2fsck -fn out/rootfs.ext4
