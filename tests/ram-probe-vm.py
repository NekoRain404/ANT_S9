#!/usr/bin/env python3
"""Exercise the RAM-only probe and its serial commands under QEMU virt."""
import os
from pathlib import Path
import subprocess

import pexpect

root = Path(__file__).resolve().parents[1]
name = f's9-ram-probe-qa-{os.getpid()}'
args = ['run', '--rm', '-i', '--name', name,
        '-v', f'{root}/build/linux-vm/arch/arm/boot/zImage:/zImage:ro',
        '-v', f'{root}/build/ram-probe/initramfs.cpio:/initramfs:ro',
        os.environ.get('S9_BUILDER_IMAGE', 'ant-s9-rootfs-builder:trixie'),
        'qemu-system-arm', '-M', 'virt', '-cpu', 'cortex-a15', '-smp', '2',
        '-m', '512', '-nographic', '-monitor', 'none', '-nic', 'none', '-no-reboot',
        '-kernel', '/zImage', '-initrd', '/initramfs',
        '-append', 'console=ttyAMA0,115200 rdinit=/init loglevel=5']
with (root / 'build/logs/ram-probe-vm.log').open('w') as log:
    child = pexpect.spawn('docker', args, encoding='utf-8', timeout=12)
    child.logfile_read = log
    try:
        child.expect_exact('S9 RAM probe: complete; safe to power-cycle')
        child.sendline('ping')
        child.expect_exact('S9 RAM probe: pong')
        print('RAM probe boot and interactive serial round trip: OK')
    finally:
        child.close(force=True)
        subprocess.run(['docker', 'rm', '-f', name], check=False, capture_output=True)
