#!/usr/bin/env python3
"""Boot the actual SD image under the separate virt kernel; keep image read-only."""
import os
import pathlib
import subprocess
import time
import urllib.error
import urllib.request

import pexpect

os.chdir(pathlib.Path(__file__).resolve().parents[1])
root = pathlib.Path.cwd()
image = root / 'out/ant-s9-debian.img'
kernel = root / 'build/linux-vm/arch/arm/boot/zImage'
password_path = root / 'out/serial-password.txt'
if not all(p.is_file() for p in (image, kernel, password_path)):
    raise SystemExit('Build the SD image and VM kernel first')
name = f'ant-s9-debian-qa-{os.getpid()}'
args = [
    'run', '--rm', '-i', '--name', name, '-p', '127.0.0.1::8080',
    '-v', f'{image}:/sd.img:ro', '-v', f'{kernel}:/kernel:ro',
    os.environ.get('S9_BUILDER_IMAGE', 'ant-s9-rootfs-builder:trixie'),
    'qemu-system-arm', '-M', 'virt', '-cpu', 'cortex-a15', '-smp', '2',
    '-m', '512', '-nographic', '-monitor', 'none', '-snapshot', '-no-reboot',
    '-kernel', '/kernel', '-append',
    'console=ttyAMA0 root=PARTUUID=5310a950-02 rw rootwait panic=-1 loglevel=5',
    '-drive', 'if=none,id=sd,format=raw,file=/sd.img', '-device', 'virtio-blk-device,drive=sd',
    '-netdev', 'user,id=net,hostfwd=tcp:0.0.0.0:8080-:80', '-device', 'virtio-net-device,netdev=net',
]
pathlib.Path('build/logs').mkdir(parents=True, exist_ok=True)
with open('build/logs/debian-vm-qa.log', 'w', encoding='utf-8') as log:
    child = pexpect.spawn('docker', args, encoding='utf-8', codec_errors='replace', timeout=120)
    child.logfile_read = log  # Never record credential input.
    try:
        child.expect_exact('antminer-s9 login:')
        child.sendline('s9')
        child.expect_exact('Password:')
        child.logfile_read = None
        child.sendline(password_path.read_text().strip())
        child.expect(r's9@antminer-s9:[^\r\n]*\$ ')
        child.logfile_read = log
        # Split the marker so the shell's command echo cannot satisfy the check.
        child.sendline('test "$(id -un)" = s9 && test "$(dpkg --print-architecture)" = armhf '
                       '&& systemctl is-active --quiet nginx && echo S9_VM_"LOGIN_OK"')
        child.expect_exact('S9_VM_LOGIN_OK')
        print('Debian armhf boot, serial login, and nginx service: OK')
        binding = subprocess.check_output(['docker', 'port', name, '8080/tcp'], text=True).strip()
        if not binding.startswith('127.0.0.1:'):
            raise RuntimeError(f'unexpected port binding: {binding}')
        deadline = time.monotonic() + 55
        while True:
            try:
                with urllib.request.urlopen(f'http://{binding}/', timeout=3) as response:
                    if response.status == 200 and b'Antminer S9' in response.read():
                        break
            except (TimeoutError, OSError, urllib.error.URLError):
                if time.monotonic() >= deadline:
                    raise
            if time.monotonic() >= deadline:
                raise RuntimeError('unexpected HTTP response from the image')
            time.sleep(1)
        print('DHCP and forwarded HTTP 200 with S9 page: OK')
    finally:
        child.close(force=True)
        subprocess.run(['docker', 'rm', '-f', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
