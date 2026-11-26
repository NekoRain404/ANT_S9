#!/usr/bin/env python3
"""Install Debian on the verified S9 board, retaining the factory NAND loader."""
import argparse
import hashlib
from pathlib import Path
import os
import re
import struct
import subprocess
import tempfile
import time
import zlib

import serial

ROOT = Path(__file__).resolve().parents[1]
NAND = ROOT / 'out/nand'
PROMPT = b'zynq-uboot> '
XSDB = os.getenv('XSDB', '/opt/Xilinx/2025.1/Vivado/bin/xsdb')
JTAG = 'connect -url tcp:127.0.0.1:3121\ntargets -set -filter {name == "APU"}\n'
JTAG += 'if {([mrd -force -value 0xf800025c] & 0xf) != 4} {error "not NAND mode"}\n'


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def slot(name, length):
    windows = {'dtb': (0x01020000, 0x20000), 'kernel': (0x01100000, 0x800000)}
    if name not in windows or not 0 < length <= windows[name][1]:
        raise ValueError(f'invalid {name} slot length: {length}')
    align = lambda n, size: (n + size - 1) // size * size
    return windows[name][0], align(length, 0x20000), align(length, 2048)


def file_hash(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def preflight(backup, probe_log):
    raw = backup / 'nand-raw-oob.bin'
    expected = (backup / 'SHA256SUMS').read_text().split()
    require(len(expected) == 2 and expected[1] == raw.name and raw.stat().st_size == 276824064,
            'Raw full-disk backup is missing or incomplete')
    require(expected[0] == file_hash(raw), 'Factory backup checksum mismatch')
    require(len((backup / 'chunks.tsv').read_text().splitlines()) == 17, 'Expected 16 verified chunks')
    proof = probe_log.read_bytes()
    for mark in [b'writable=0 ECC=4/512', b'dtb offset=01020000 length=7631 crc=8f14f052',
                 b'uImage offset=01100000 length=3779328 crc=69cf6b11',
                 b'ubi-ec offset=02000000 length=2048 crc=b69c7a75', b'S9NAND samples complete']:
        require(mark in proof, f'Missing live ECC qualification: {mark!r}')
    for mode in ['nand-runtime', 'nand-rootfs']:
        subprocess.run(['bash', 'tests/check.sh', mode], cwd=ROOT, check=True)
    # Verify that this temporary RAM disk contains exactly the rootfs checked above.
    data = (NAND / 'uInstallrd').read_bytes()
    require(struct.unpack_from('>I', data)[0] == 0x27051956 and data[30:32] == b'\x03\x00',
            'RAM installer must be an uncompressed legacy ramdisk')
    require(len(data) == 64 + struct.unpack_from('>I', data, 12)[0] and
            zlib.crc32(data[64:]) == struct.unpack_from('>I', data, 24)[0], 'RAM installer CRC mismatch')
    off = 64
    while data[off:off + 6] == b'070701':
        n = int(data[off + 94:off + 102], 16)
        size = int(data[off + 54:off + 62], 16)
        name = data[off + 110:off + 109 + n]
        off = (off + 110 + n + 3) & ~3
        if name in {b'payload/rootfs.ubi', b'./payload/rootfs.ubi'}:
            require(hashlib.sha256(data[off:off + size]).hexdigest() == file_hash(NAND / 'rootfs.ubi'),
                    'Temporary RAM disk has stale rootfs.ubi')
            break
        off = (off + size + 3) & ~3
    else:
        raise RuntimeError('RAM installer lacks payload/rootfs.ubi')


class Board:
    def __init__(self, port, log, stage):
        self.port, self.log, self.stage = port, log, stage
        self.buf = bytearray()

    def wait(self, marker, seconds, *, fail=None):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            if fail and fail in self.buf:
                raise RuntimeError(f'On-board install reported failure: {bytes(self.buf[-2000:])!r}')
            end = self.buf.find(marker)
            if end >= 0:
                end += len(marker)
                part = bytes(self.buf[:end]); del self.buf[:end]
                return part
            data = self.port.read(self.port.in_waiting or 1)
            self.log.write(data)
            self.buf.extend(data)
        raise RuntimeError(f'Timeout awaiting {marker!r}; tail={bytes(self.buf[-1600:])!r}')

    def send(self, command):
        self.port.write(command.encode() + b'\r')
        self.port.flush()

    def cmd(self, command, timeout=20):
        self.send(command)
        return self.wait(PROMPT, timeout)

    def jtag(self, body, timeout=240):
        tcl = self.stage / 'jtag.tcl'
        tcl.write_text(JTAG + body + '\nputs S9_JTAG_OK\n')
        proc = subprocess.run([XSDB, str(tcl)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        self.log.write(proc.stdout)
        require(proc.returncode == 0 and b'S9_JTAG_OK' in proc.stdout, f'XSDB failed: {proc.stdout[-1800:]!r}')

    def enter_factory(self):
        self.buf.clear()
        self.port.reset_input_buffer()
        self.jtag('rst -system', 45)
        self.wait(b'Boot mode is NAND', 15)
        self.wait(b'Hit any key to stop autoboot', 15)
        self.port.write(b' ')
        self.wait(PROMPT, 12)
        require(b'U-Boot 2014.01' in self.cmd('version'), 'Wrong U-Boot')
        geometry = self.cmd('nand info')
        for field, value in [(b'Page size', b'2048'), (b'OOB size', b'64'), (b'Erase size', b'131072')]:
            require(re.search(field + rb'\s+' + value + rb' b', geometry), 'Wrong NAND geometry')
        self.check_bad()

    def check_bad(self):
        result = self.cmd('nand bad')
        require(b'Device 0 bad blocks:' in result, 'Cannot read NAND bad-block list')
        bad = {int(x, 16) for x in re.findall(rb'^\s+([0-9a-fA-F]{8})\r?$', result, re.M)}
        require(bad == {0xff80000, 0xffa0000, 0xffc0000, 0xffe0000}, f'Unexpected bad blocks: {bad!r}')

    def crc(self, address, data):
        response = self.cmd(f'crc32 {address:#x} {len(data):#x}', 60)
        expected = f'{zlib.crc32(data):08x}'.encode()
        require(b'==> ' + expected in response.lower(), f'Board data CRC mismatch: {response!r}')

    def download(self, files):
        self.jtag('\n'.join(f'dow -data {{{path}}} {addr:#x}' for path, addr in files), 550)
        for path, addr in files:
            self.crc(addr, path.read_bytes())

    def install_root(self):
        print('Loading the installer to DDR; NAND still unchanged.', flush=True)
        self.download([(NAND / 'uImage', 0x02000000), (NAND / 'antminer-s9-512-nand.dtb', 0x03000000),
                       (NAND / 'uInstallrd', 0x06000000)])
        self.cmd('setenv bootargs console=ttyPS0,115200 earlycon rdinit=/init panic=15')
        self.send('bootm 0x02000000 0x06000000 0x03000000')
        self.wait(b'\nS9INSTALL_READY\r\n', 140, fail=b'\nS9INSTALL_FAILED\r\n')
        print('Preflight passed. Formatting only mtd1 and verifying its complete logical volume.', flush=True)
        self.send('INSTALL ROOTFS')
        self.wait(b'\nS9INSTALL_ROOTFS_VERIFIED\r\n', 1000, fail=b'\nS9INSTALL_FAILED\r\n')
        print('UBI logical data SHA-256 and read-only Debian mount verified.', flush=True)

    def install_boot(self):
        staged = []
        for name, file, addr in [('kernel', 'uImage', 0x02000000), ('dtb', 'antminer-s9-512-nand.dtb', 0x03000000)]:
            data = (NAND / file).read_bytes()
            start, erase, size = slot(name, len(data))
            path = self.stage / file
            path.write_bytes(data.ljust(size, b'\xff'))
            staged.append((name, path, addr, start, erase, size))
        self.download([(path, addr) for _, path, addr, *_ in staged])
        check = self.cmd('iminfo 0x02000000')
        require(re.search(rb'Verif(y|ying) Checksum\s+\.\.\. OK', check), f'Legacy image CRC not validated: {check!r}')
        for name, path, addr, start, erase, size in staged:
            self.check_bad()
            response = self.cmd(f'nand erase {start:#x} {erase:#x}', 120)
            require(b'\r\nOK\r\n' in response and not re.search(rb'error|fail|skip', response, re.I),
                    f'{name} erase failed: {response!r}')
            response = self.cmd(f'nand write {addr:#x} {start:#x} {size:#x}', 120)
            require(f'{size} bytes written: OK'.encode() in response, f'{name} write failed: {response!r}')
            response = self.cmd(f'nand read 0x10000000 {start:#x} {size:#x}', 120)
            require(f'{size} bytes read: OK'.encode() in response, f'{name} readback failed: {response!r}')
            self.crc(0x10000000, path.read_bytes())
            print(f'{name}: verified NAND write/readback at {start:#010x}', flush=True)
        self.check_bad()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--backup', required=True, type=Path)
    p.add_argument('--probe-log', required=True, type=Path)
    p.add_argument('--serial', default='/dev/ttyUSB0')
    p.add_argument('--program', action='store_true', help='erase the individual S9 boot slots and reformat mtd1')
    a = p.parse_args()
    preflight(a.backup, a.probe_log)
    if not a.program:
        print('Offline checks passed; not accessing the board.'); return
    os.umask(0o077)
    logs = ROOT / 'build/logs'
    log = logs / f's9-debian-nand-install-{int(time.time())}.log'
    print(f'UART log: {log.relative_to(ROOT)}', flush=True)
    with tempfile.TemporaryDirectory(prefix='nand-program-', dir=ROOT / 'build') as d, \
         log.open('xb', buffering=0) as f, serial.Serial(a.serial, 115200, exclusive=True, timeout=.2) as port:
        board = Board(port, f, Path(d))
        board.enter_factory()
        # Precheck the OEM command and image wrapper before we touch the flash.
        board.download([(NAND / 'uImage', 0x02000000)])
        check = board.cmd('iminfo 0x02000000')
        require(re.search(rb'Verif(y|ying) Checksum\s+\.\.\. OK', check), f'Factory image verification failed: {check!r}')
        board.install_root()
        board.enter_factory()
        board.install_boot()
        print('Resetting via the factory console, without loading anything over JTAG.', flush=True)
        board.send('reset')
        board.wait(b'Boot mode is NAND', 20)
        board.wait(b'VFS: Mounted root (ubifs filesystem)', 175)
        board.wait(b' login:', 150)
        print('Booted from NAND to the Debian login prompt. Physical cold boot is a separate check.', flush=True)


if __name__ == '__main__':
    main()
