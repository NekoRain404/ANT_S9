#!/usr/bin/env python3
"""Cold JTAG boot and serial smoke test; never write SD or NAND."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import time

import serial


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('profile', choices=['base', 'pl'])
    parser.add_argument('--serial', default='/dev/serial/by-id/usb-1a86_USB_Serial-if00-port0')
    parser.add_argument('--xsdb', default=os.environ.get('XSDB', '/opt/Xilinx/2025.1/Vivado/bin/xsdb'))
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parents[1])
    Path('build/logs').mkdir(parents=True, exist_ok=True)
    log_path = Path(f'build/logs/s9-jtag-smoke-{args.profile}-{time.monotonic_ns()}.log')
    print(f'Log: {log_path}', flush=True)
    with serial.Serial(args.serial, 115200, timeout=0.1, exclusive=True) as port, log_path.open('wb') as log:
        pending = bytearray()

        def xsdb(*tcl_args):
            proc = subprocess.run([args.xsdb, *tcl_args], timeout=90, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, check=False)
            log.write(proc.stdout)
            log.flush()
            if proc.returncode:
                raise RuntimeError(proc.stdout.decode(errors='replace'))
            return proc.stdout

        def read_until(marker, seconds):
            deadline = time.monotonic() + seconds
            while True:
                cut = pending.find(marker)
                if cut >= 0:
                    end = cut + len(marker)
                    result = bytes(pending[:end])
                    del pending[:end]
                    return result
                if time.monotonic() >= deadline:
                    raise RuntimeError(f'Timed out waiting for {marker!r}; tail: {pending[-1000:]!r}')
                data = port.read(port.in_waiting or 1)
                if data:
                    log.write(data)
                    log.flush()
                    pending.extend(data)

        def command(data):
            port.write(data + b'\r')
            return read_until(b'antminer> ', 15)

        port.reset_input_buffer()
        xsdb('out/boot/jtag.tcl')
        banner = read_until(b'Hit any key to stop autoboot', 15)
        port.write(b' ')
        banner += read_until(b'antminer> ', 12)
        if b'512 MiB' not in banner:
            raise RuntimeError('U-Boot did not report 512 MiB')
        if b'U-Boot 2026.10' not in command(b'version'):
            raise RuntimeError('Unexpected U-Boot build')
        command(b'dcache off')
        if b'S9 RAM downloads complete' not in xsdb('out/boot/load-ram-probe.tcl', args.profile):
            raise RuntimeError('JTAG RAM download not confirmed')
        if args.profile == 'pl':
            size = Path('out/boot/s9_pl.bit').stat().st_size
            result = command(f'if fpga loadb 0 0x08000000 0x{size:x}; then echo S9_PL_CONFIG_OK; fi'.encode())
            if not re.search(rb'\r?\nS9_PL_CONFIG_OK\r?\n', result):
                raise RuntimeError(f'Bitstream load not confirmed: {result!r}')
        command(b'setenv bootargs console=ttyPS0,115200n8 rdinit=/init loglevel=5')
        port.write(b'bootz 0x02000000 0x06000000 0x01f00000\r')
        # On the board, reaching PID 1 has taken over 40 seconds.
        boot = read_until(b'S9 RAM probe: complete; safe to power-cycle', 100)
        for marker in [b'userspace reached; no disks mounted', b'Linux version', b'factory-nand-inspect', b'eth0:']:
            if marker not in boot:
                raise RuntimeError(f'RAM probe missing {marker!r}')
        port.write(b'ping\r')
        read_until(b'S9 RAM probe: pong', 8)
        print(f'JTAG, 512 MiB DDR, Linux RAM userspace, and UART round trip ({args.profile}): OK')
        if args.profile == 'pl':
            pairs = [tuple(map(int, p)) for p in re.findall(rb'PL counters: Y2=(\d+) Y3=(\d+)', boot)]
            if len(pairs) != 4 or any(not 1 <= b - a <= 3 for prev, cur in zip(pairs, pairs[1:])
                                      for a, b in zip(prev, cur)):
                raise RuntimeError(f'Expected both counters to advance ~2 per sample: {pairs}')
            print(f'Y2/Y3 1 Hz counters via AXI GPIO: {pairs}')


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        raise SystemExit(str(error)) from error
