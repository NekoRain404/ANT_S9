#!/bin/bash
# Runs as PID 1 inside the isolated ARMv7 build VM, not on the host.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive
finish() {
    rc=$?
    trap - EXIT
    if ((rc)); then echo "S9 VM provisioning failed ($rc)"; fi
    sync
    mount -n -o remount,ro /dev/vdb / || true
    echo o >/proc/sysrq-trigger
    while :; do sleep 5; done
}
trap finish EXIT
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t tmpfs tmpfs /run
mkdir -p /dev/pts
mount -t devpts devpts /dev/pts
[[ $(dpkg --print-architecture) == armhf ]]
[[ $(cat /sys/class/block/vda/ro) == 1 && $(cat /sys/class/block/vda/size) == 1 ]]
[[ $(blkid -s LABEL -o value /dev/vdb) == s9-root ]]
# QEMU user networking with Linux IP autoconfiguration (ip=dhcp).
printf 'nameserver 10.0.2.3\n' >/etc/resolv.conf
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
apt-get upgrade -y --no-install-recommends
apt-get install -y --no-install-recommends \
    systemd-sysv systemd-resolved udev iproute2 iputils-ping ca-certificates \
    nginx-light sudo passwd login kmod libpam-systemd ethtool procps e2fsprogs gpiod
useradd -m -s /bin/bash -G sudo s9
tr -d '\000' </dev/vda | chpasswd -e
passwd -l root
apt-get clean
cp -a /s9-overlay/. /
printf 'antminer-s9\n' >/etc/hostname
printf '127.0.0.1 localhost\n127.0.1.1 antminer-s9\n::1 localhost ip6-localhost ip6-loopback\n' >/etc/hosts
printf 'PARTUUID=5310a950-02 / ext4 defaults,noatime 0 1\nPARTUUID=5310a950-01 /boot/sd vfat ro,umask=0077,nofail 0 0\n' >/etc/fstab
mkdir -p /boot/sd
rm -f /usr/sbin/policy-rc.d /etc/resolv.conf
ln -s /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
for service in serial-getty@ttyPS0.service systemd-networkd.service systemd-resolved.service s9-board-api.service nginx.service; do
    systemctl --root=/ enable "$service"
done
# Keep ttyPS0 as the sole serial login on the S9.
systemctl --root=/ mask console-getty.service
: >/etc/machine-id
nginx -t
dpkg-query -W -f='${Package}\t${Version}\n' >/usr/share/s9-debian-packages.tsv
rm -rf /s9-overlay /var/lib/apt/lists/*
# Drop the open script descriptor before deleting it. Specify the actual VM
# device for remount: fstab already names the final SD's PARTUUID.
exec /bin/bash -c '
    set -e
    rm -f /s9-provision.sh
    sync
    mount -n -o remount,ro /dev/vdb /
    echo "S9 ARMHF VM provisioning passed"
    echo o >/proc/sysrq-trigger
    while :; do sleep 5; done
'
