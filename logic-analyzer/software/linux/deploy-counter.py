#!/usr/bin/env python3
"""Preflight, activate the pinned counter, or manage its volatile web service."""
import argparse
import hashlib
import io
from ipaddress import IPv4Address
from pathlib import Path
import re
import shlex
import socket
import tarfile
import threading
import time
import json
import urllib.request
from urllib.error import URLError

import serial

ROOT = Path(__file__).resolve().parents[3]
PACKAGE = ROOT / 'build/logic-analyzer/linux/counter/package'
WEB = PACKAGE.parent / 'web'
WEB_STAGE = '/run/s9-la-web'
WEB_UNIT = 's9-la-web.service'
# Explicit allowlist; never infer capture type from FPGA-manager state.
WEB_BACKENDS = {
    'fifo': ('s9_la_counter', '/dev/s9-la-counter', 'capture', 'fpga-counter'),
    'ddr': ('s9_la_ddr', '/dev/s9-la-ddr', 'capture-ddr', 'fpga-counter-ddr'),
}
PAYLOAD = ('s9_la_counter.ko', 'counter-smoke', 'kernel-notes.sha256', 'SHA256SUMS')
# Covers the full boot image and the alignment padding immediately after it.
# Offline Bootgen -read on this backed-up prefix identified bm_btccv_fpga.bit.
FACTORY_PREFIX_SHA256 = '66d5be194477b69f78d720829e030da2fe671409b6b87ee8aea3b2f528c983a2'


class UARTTimeout(RuntimeError):
    pass


class Console:
    def __init__(self, tty, password):
        self.tty = tty
        self.password = password
        self.sequence = 0
        self.pending = bytearray()
        self.available = True

    def send(self, line):
        if not self.available:
            raise UARTTimeout('UART stalled; not sending further commands')
        for b in line + b'\r':
            self.tty.write(bytes((b,)))
            time.sleep(.004)
        self.tty.flush()

    def wait(self, pattern, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            found = re.search(pattern, self.pending)
            if found:
                data = bytes(self.pending[:found.end()]).replace(self.password, b'[redacted]')
                del self.pending[:found.end()]
                return data
            self.pending.extend(self.tty.read(self.tty.in_waiting or 1))
        tail = bytes(self.pending[-900:]).replace(self.password, b'[redacted]')
        self.available = False
        raise UARTTimeout(f'UART wait failed at {pattern!r}: {tail!r}')

    def login(self):
        self.send(b'')
        self.wait(rb'antminer-s9 login: *', 10)
        self.send(b's9')
        self.wait(rb'Password:', 8)
        self.send(self.password)
        self.wait(rb's9@antminer-s9:[^\r\n]*\$ ', 20)
        self.send(b"sudo -S -p S9LAROOT: env 'PS1=S9LA# ' bash --noprofile --norc --noediting -i")
        self.wait(rb'(?:^|[\r\n])S9LAROOT:', 10)
        self.send(self.password)
        self.wait(rb'(?:^|\n)S9LA# ', 12)

    def logout(self):
        self.send(b'exit')
        self.wait(rb's9@antminer-s9:[^\r\n]*\$ ', 8)
        self.send(b'exit')
        self.wait(rb'antminer-s9 login: *', 8)

    def run(self, cmd, seconds=15):
        self.sequence += 1
        marker = f'S9LA_{self.sequence}'.encode()
        self.send(b"printf '\\n%s\\n' " + marker + b'_; ' + cmd.encode() +
                  b"; printf '\\n%s=%s\\n' " + marker + b' "$?"')
        data = self.wait(rb'(?:^|\n)' + marker + rb'=\d+\r?\nS9LA# ', seconds)
        start = re.search(rb'(?:^|\n)' + marker + rb'_\r?\n', data)
        status = re.search(rb'(?:^|\n)' + marker + rb'=(\d+)\r?\nS9LA# $', data)
        if not start:
            raise RuntimeError('UART command did not enter the root shell')
        output = data[start.end():status.start()].decode(errors='replace').strip()
        if int(status[1]):
            raise RuntimeError(f'Board command failed [{cmd}]: {output}')
        return output


def preflight(shell, expected_notes):
    info = shell.run("id -u; uname -rm; tr '\\000' '\\n' </proc/device-tree/compatible; "
                     'findmnt -n -T / -o SOURCE,FSTYPE; findmnt -n -T /run -o FSTYPE; '
                     'sha256sum /sys/kernel/notes')
    lines = info.splitlines()
    if (lines[:2] != ['0', '6.18.64 armv7l'] or
        'bitmain,antminer-s9-debian-nand' not in lines[2:-3] or
        lines[-3:-1] != ['ubi0:rootfs ubifs', 'tmpfs'] or
        lines[-1].split()[0] != expected_notes):
        raise RuntimeError(f'Board, kernel build or staging filesystem mismatch:\n{info}')
    print(f'Board, NAND root, kernel notes and /run tmpfs verified:\n{info}', flush=True)
    state = shell.run('cat /sys/class/fpga_manager/fpga0/name /sys/class/fpga_manager/fpga0/state')
    print(f'Existing FPGA manager:\n{state}', flush=True)
    return state.splitlines()


def make_bundle():
    stream = io.BytesIO()
    with tarfile.open(fileobj=stream, mode='w:gz') as archive:
        for name in PAYLOAD:
            data = (PACKAGE / name).read_bytes()
            entry = tarfile.TarInfo(name)
            entry.size = len(data)
            entry.mode = 0o700 if name == 'counter-smoke' else 0o600
            archive.addfile(entry, io.BytesIO(data))
    return stream.getvalue()


def serve(server, board, payload):
    deadline = time.monotonic() + 45
    try:
        while (remaining := deadline - time.monotonic()) > 0:
            server.settimeout(remaining)
            connection, peer = server.accept()
            with connection:
                if peer[0] != board:
                    continue
                connection.settimeout(15)
                connection.sendall(payload)
                return
    except OSError:
        pass  # Missing/partial payload will fail the staged SHA-256 check.


def push_blob(shell, board, host, payload, dest):
    with socket.socket() as server:
        server.bind((host, 0))
        server.listen(1)
        port = server.getsockname()[1]
        threading.Thread(target=serve, args=(server, board, payload), daemon=True).start()
        cmd = f'cat </dev/tcp/{host}/{port} >{shlex.quote(dest)}'
        shell.run(f'timeout 25 bash -c {shlex.quote(cmd)}', 31)


def activate(shell, state, board, host):
    # The supported NAND boot loads the factory bitstream before Debian.
    # Check its read-only boot partition plus absence of live PL consumers.
    # A boot hash is not a runtime identity measurement; do not run this if PL
    # was changed out of band or a PL peripheral is in use.
    if state != ['Xilinx Zynq FPGA Manager', 'operating']:
        raise RuntimeError(f'Refusing unexpected factory FPGA manager state: {state}')
    shell.run('test ! -e /sys/module/s9_la_counter && test ! -e /dev/s9-la-counter && '
              'test ! -e /sys/module/s9_la_ddr && test ! -e /dev/s9-la-ddr && command -v insmod')
    boot = shell.run("grep -q '^mtd0: .* \"factory-boot\"$' /proc/mtd && "
                     '(set -o pipefail; dd if=/dev/mtd0ro bs=2048 count=1266 status=none | sha256sum)')
    if boot.split() != [FACTORY_PREFIX_SHA256, '-']:
        raise RuntimeError(f'Unexpected factory boot prefix digest: {boot}')
    owners = shell.run("find /proc/[0-9]*/fd -lname /dev/mem 2>/dev/null; true")
    if owners:
        raise RuntimeError('A process owns /dev/mem; refuse PL replacement')
    payload = make_bundle()
    digest = hashlib.sha256(payload).hexdigest()
    stage = shell.run('mktemp -d /run/s9-la.XXXXXXXX')
    if not re.fullmatch(r'/run/s9-la\.[a-zA-Z0-9]{8}', stage):
        raise RuntimeError(f'Unexpected tmpfs path: {stage!r}')
    try:
        push_blob(shell, board, host, payload, f'{stage}/bundle')
        print(shell.run(f'cd {stage} && printf "%s  bundle\\n" {digest} | sha256sum -c && '
                        'tar -xzf bundle && sha256sum --strict -c SHA256SUMS'), flush=True)
        print('Loading known counter image via Debian FPGA manager', flush=True)
        shell.run(f'insmod {stage}/s9_la_counter.ko replace_factory=1', 20)
        print(shell.run("dmesg | grep 's9-la:' | tail -8"), flush=True)
        result = shell.run(f'timeout 12 {stage}/counter-smoke', 17)
        print(result, flush=True)
        if not result.endswith('\nS9_LA_HARDWARE_PASS'):
            raise RuntimeError('Counter smoke did not report hardware PASS')
    finally:
        if shell.available:
            shell.run(f'cd / && rm -r -- {stage}', 10)


def stop_web(shell):
    shell.run(f'test ! -L {WEB_STAGE} && test -d {WEB_STAGE} && '
              f'{{ [ "$(systemctl show -p LoadState --value {WEB_UNIT})" = not-found ] || '
              f'systemctl stop {WEB_UNIT}; }} && '
              f'rm -f -- {WEB_STAGE}/s9-la-web && rmdir -- {WEB_STAGE}')


def wait_web_info(net, url, source='fpga-counter'):
    # Type=exec confirms exec succeeded, not that the worker bound its socket.
    deadline = time.monotonic() + 4
    while True:
        try:
            with net.open(url + '/api/info', timeout=1) as response:
                if json.load(response) != {'source': source, 'clock_period_ns': 20}:
                    raise RuntimeError('Unexpected live capture backend')
                return
        except URLError as error:
            if not isinstance(error.reason, ConnectionRefusedError) or time.monotonic() >= deadline:
                raise
            time.sleep(.15)


def start_web(shell, state, board, host, port, backend='fifo'):
    module, device, fd_name, source = WEB_BACKENDS[backend]
    other_module, other_device, _, _ = WEB_BACKENDS['ddr' if backend == 'fifo' else 'fifo']
    if state != ['Xilinx Zynq FPGA Manager', 'operating']:
        raise RuntimeError('Counter FPGA manager not operating; run the smoke first')
    shell.run(f'test -d /sys/module/{module} && test -c {device} && test ! -L {device} && '
              f'test ! -e /sys/module/{other_module} && test ! -e {other_device} && '
              f'[ "$(stat -c %a:%u:%g {device})" = 600:0:0 ] && '
              f'[ "$(systemctl show -p LoadState --value {WEB_UNIT})" = not-found ] && '
              f'listeners=$(ss -H -ltn sport = :{port}) && test -z "$listeners"')
    payload = (WEB / 's9-la-web').read_bytes()
    digest = hashlib.sha256(payload).hexdigest()
    if (WEB / 'SHA256SUMS').read_text().split() != [digest, 's9-la-web']:
        raise RuntimeError('Host web binary digest mismatch; rebuild it')
    shell.run(f'mkdir -m 0755 -- {WEB_STAGE}')
    try:
        binary = f'{WEB_STAGE}/s9-la-web'
        push_blob(shell, board, host, payload, binary)
        # Let the manager open exactly one fd before dropping credentials.
        # The web worker cannot change the firmware, node, or board filesystem.
        props = ('Type=exec', f'OpenFile={device}:{fd_name}', 'DynamicUser=yes',
                 'NoNewPrivileges=yes', 'CapabilityBoundingSet=', 'ProtectSystem=strict',
                 'ProtectHome=yes', 'ProtectKernelTunables=yes', 'ProtectKernelModules=yes',
                 'ProtectControlGroups=yes', 'RestrictAddressFamilies=AF_INET',
                 'TasksMax=32', 'MemoryMax=64M', 'LimitNOFILE=128')
        prop_args = ' '.join(f'-p {shlex.quote(prop)}' for prop in props)
        target = f'{board}:{port}'
        shell.run(f'printf "%s  %s\\n" {digest} {binary} | sha256sum -c --strict && '
                  f'chmod 0555 {binary} && '
                  f'systemd-run --collect --unit={WEB_UNIT} --setenv=GOMEMLIMIT=32MiB '
                  f'{prop_args} {binary} --listen={target} --client={host} --backend={backend}', 20)
        url = f'http://{target}'
        net = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        wait_web_info(net, url, source)
        print(shell.run(f'systemctl show -p ActiveState -p MainPID -p DynamicUser {WEB_UNIT}'), flush=True)
        print(f'{source}: {url}/ (workstation only, RAM only)', flush=True)
    except Exception:
        if shell.available:
            try:
                print(shell.run(f'journalctl --no-pager -n 15 -u {WEB_UNIT}'), flush=True)
            except RuntimeError as error:
                print(f'Web log unavailable: {error}', flush=True)
            if shell.available:
                try:
                    stop_web(shell)
                except RuntimeError as error:
                    print(f'Web cleanup failed: {error}', flush=True)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', default='/dev/ttyUSB0')
    parser.add_argument('--board', default='192.168.1.95', type=IPv4Address)
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument('--activate', action='store_true', help='load module in RAM after preflight')
    actions.add_argument('--start-web', action='store_true', help='start HTTP using an already loaded capture backend')
    actions.add_argument('--stop-web', action='store_true', help='stop HTTP and remove its RAM copy')
    parser.add_argument('--backend', choices=WEB_BACKENDS, default='fifo',
                        help='already loaded capture backend for web management (default: fifo)')
    parser.add_argument('--port', default=8091, type=int, help='board web port (default: 8091)')
    args = parser.parse_args()
    if not 1024 <= args.port <= 65535:
        parser.error('--port must be in [1024, 65535]')
    if args.backend != 'fifo' and not (args.start_web or args.stop_web):
        parser.error('--backend=ddr is only for web management; it never activates PL')
    board = str(args.board)
    with socket.socket(type=socket.SOCK_DGRAM) as route:
        route.connect((board, 80))
        host = route.getsockname()[0]
    package = PACKAGE.parent.parent / 'ddr-hp32/package' if args.backend == 'ddr' else PACKAGE
    expected_notes = (package / 'kernel-notes.sha256').read_text().strip()
    password = (ROOT / 'out/serial-password.txt').read_bytes().strip()
    if not re.fullmatch(r'[0-9a-f]{64}', expected_notes) or not password:
        parser.error('Build hash invalid or UART credential not installed')
    with serial.Serial(args.serial, 115200, timeout=.15, exclusive=True) as tty:
        shell = Console(tty, password)
        shell.login()
        try:
            state = preflight(shell, expected_notes)
            if args.activate:
                activate(shell, state, board, host)
            elif args.start_web:
                start_web(shell, state, board, host, args.port, args.backend)
            elif args.stop_web:
                stop_web(shell)
        finally:
            if shell.available:
                shell.logout()


if __name__ == '__main__':
    main()
