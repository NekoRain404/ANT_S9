#!/usr/bin/env python3
"""Read the live PS through the audit-only branch of the DDR kernel module.

No FPGA configuration, NAND writes, or PL MMIO. The audit module remains
loaded under CONFIG_MODULE_UNLOAD=n. A fresh NAND boot is needed to test
activation later; the running FIFO kernel device and service are untouched.
"""
import argparse
import hashlib
import importlib.util
from ipaddress import IPv4Address
from pathlib import Path
import re
import socket


def counter_helpers():
    path = Path(__file__).with_name('deploy-counter.py')
    spec = importlib.util.spec_from_file_location('deploy_counter', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--board', type=IPv4Address, default=IPv4Address('192.168.1.95'))
    parser.add_argument('--serial', default='/dev/ttyUSB0')
    args = parser.parse_args()
    helpers = counter_helpers()
    package = helpers.ROOT / 'build/logic-analyzer/linux/ddr-hp32/package'
    notes_file = (package / 'kernel-notes.sha256').read_bytes()
    expected_notes = notes_file.decode('ascii').strip()
    notes_digest = hashlib.sha256(notes_file).hexdigest()
    password = (helpers.ROOT / 'out/serial-password.txt').read_bytes().strip()
    payload = (package / 's9_la_ddr.ko').read_bytes()
    digest = hashlib.sha256(payload).hexdigest()
    manifest = (package / 'SHA256SUMS').read_text().splitlines()
    if (not password or not re.fullmatch(r'[a-f0-9]{64}', expected_notes) or
            f'{digest}  s9_la_ddr.ko' not in manifest or
            f'{notes_digest}  kernel-notes.sha256' not in manifest):
        parser.error('Invalid credentials or local build metadata; run build-ddr.sh')
    board = str(args.board)
    with socket.socket(type=socket.SOCK_DGRAM) as route:
        route.connect((board, 80))
        host = route.getsockname()[0]
    with helpers.serial.Serial(args.serial, 115200, timeout=.15, exclusive=True) as tty:
        shell = helpers.Console(tty, password)
        shell.login()
        try:
            helpers.preflight(shell, expected_notes)
            shell.run('test ! -e /sys/module/s9_la_ddr && test ! -e /dev/s9-la-ddr')
            print(shell.run("grep -E 'System RAM|43c00000|43d00000' /proc/iomem"), flush=True)
            stage = shell.run('mktemp -d /run/s9-la-ddr-ps.XXXXXXXX')
            if not re.fullmatch(r'/run/s9-la-ddr-ps\.[a-zA-Z0-9]{8}', stage):
                raise RuntimeError(f'Unexpected tmpfs path: {stage!r}')
            try:
                target = f'{stage}/s9_la_ddr.ko'
                helpers.push_blob(shell, board, host, payload, target)
                print(shell.run(f'printf "%s  %s\\n" {digest} {target} | sha256sum -c --strict && '
                                f'insmod {target} replace_factory=0', 20), flush=True)
                print(shell.run('test "$(cat /sys/module/s9_la_ddr/parameters/replace_factory)" = N && '
                                'test ! -e /dev/s9-la-ddr && '
                                "(set -o pipefail; dmesg | grep 's9-la-ddr: PS audit' | tail -1)"), flush=True)
            finally:
                if shell.available:
                    shell.run(f'rm -r -- {stage}')
        finally:
            if shell.available:
                shell.logout()


if __name__ == '__main__':
    main()
