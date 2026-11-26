#!/usr/bin/env python3
"""Validate Debian NAND root and nginx without using JTAG or writing flash directly."""
import argparse
import ipaddress
from pathlib import Path
import os
import re
import subprocess
import time

import serial

ROOT = Path(__file__).resolve().parents[1]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--serial', default='/dev/ttyUSB0')
    p.add_argument('--wait-for-cold-boot', action='store_true',
                   help='start capturing before a physical power cycle')
    a = p.parse_args()
    os.umask(0o077)
    password = (ROOT / 'out/serial-password.txt').read_bytes().strip()
    output = bytearray()
    log = ROOT / 'build/logs' / f's9-debian-nand-acceptance-{int(time.time())}.log'
    try:
        with serial.Serial(a.serial, 115200, timeout=.2, exclusive=True) as port:
            def wait(start, pattern, seconds):
                end = time.monotonic() + seconds
                while time.monotonic() < end:
                    if match := re.search(pattern, output[start:]):
                        return start + match.end()
                    output.extend(port.read(port.in_waiting or 1))
                raise RuntimeError(f'Serial timeout waiting for {pattern!r}; see {log.relative_to(ROOT)}')

            if a.wait_for_cold_boot:
                print('UART capture ready; power the NAND-mode board off/on with no SD/JTAG.', flush=True)
                end = wait(0, rb'Boot mode is NAND', 300)
                end = wait(end, rb'VFS: Mounted root \(ubifs filesystem\)', 180)
            else:
                port.write(b'\r')
                end = 0
            end = wait(end, rb'antminer-s9 login:', 120)
            port.write(b's9\r')
            end = wait(end, rb'Password:', 10)
            port.write(password + b'\r')
            end = wait(end, rb's9@antminer-s9:[^\r\n]*\$', 30)
            port.write(b'printf "\\nS9%s\\n" CHECK_BEGIN; uname -r; cat /etc/debian_version; '
                       b'findmnt -n -o SOURCE,FSTYPE /; cat /sys/class/ubi/ubi0/mtd_num; '
                       b'ip -o -4 addr show scope global; systemctl is-active nginx; '
                       b'printf "S9%s\\n" CHECK_END\r')
            begin = wait(end, rb'\nS9CHECK_BEGIN\r?\n', 20)
            end = wait(begin, rb'\nS9CHECK_END\r?\n', 25)
            result = bytes(output[begin:end]).decode(errors='replace')
            # iproute2 may color addresses on the serial console; strip ANSI before parsing.
            result = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', result)
            if not re.search(r'^6\.18\.64\s*$', result, re.M) or not re.search(r'^13\.\S+\s*$', result, re.M):
                raise RuntimeError(f'Wrong kernel or Debian release: {result!r}')
            if not re.search(r'^ubi0:rootfs[ \t]+ubifs\r?\n1\r?\n', result, re.M):
                raise RuntimeError(f'Root filesystem not on NAND mtd1: {result!r}')
            if not re.search(r'^active\s*$', result, re.M):
                raise RuntimeError(f'nginx not active: {result!r}')
            print(result.split('S9CHECK_END')[0].strip(), flush=True)
            port.write(b'exit\r')
        match = re.search(r'\binet ([0-9.]+)/\d+.*\bdynamic\b', result)
        if not match:
            raise RuntimeError('No dynamic IPv4 address found')
        addr = ipaddress.IPv4Address(match.group(1))
        page = subprocess.check_output(['curl', '--ipv4', '--noproxy', '*', '--fail', '--silent',
                                        '--show-error', '--retry', '2', '--max-time', '10',
                                        '--write-out', '\nHTTP:%{http_code}\n', f'http://{addr}/'])
        if b'Antminer S9' not in page or not page.endswith(b'\nHTTP:200\n'):
            raise RuntimeError('Wrong HTTP response from the board')
        output.extend(f'\nHTTP 200 via {addr}: Antminer S9 page verified.\n'.encode())
        print(f'Serial login, Debian NAND UBIFS root, DHCP and HTTP 200 OK ({addr})')
    finally:
        log.write_bytes(output.replace(password, b'[redacted]'))
        print(f'UART and HTTP log: {log.relative_to(ROOT)}')


if __name__ == '__main__':
    main()
