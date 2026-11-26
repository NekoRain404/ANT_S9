#!/usr/bin/env python3
"""Stage the pinned internal HP32 counter and smoke test it, in RAM only.

Without --activate-boot this only inventories the current boot and JTAG.
Before activation, verify the board is dedicated to this controlled test,
reboot normally from NAND, observe the new boot ID over UART, and keep an
independent XSDB recovery path. Do not let another programmer, FPGA client,
or privileged service change PL, clocks, resets, or DevCfg bindings.
"""
import argparse
import hashlib
import importlib.util
import io
from ipaddress import IPv4Address
from pathlib import Path
import re
import socket
import subprocess
import tarfile
import tempfile
from uuid import UUID


def counter_helpers():
    spec = importlib.util.spec_from_file_location('deploy_counter', Path(__file__).with_name('deploy-counter.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


counter = counter_helpers()
PACKAGE = counter.ROOT / 'build/logic-analyzer/linux/ddr-hp32/package'
XSDB = '/opt/Xilinx/2025.1/Vivado/bin/xsdb'
EXPECTED_NOTES = '3391f8569a7425359a21bc52c1da6167eb832ec71649d7876d8e944d0a954b35'
FRESH_SECONDS = 900
BOOT_QUERY = 'cat /proc/sys/kernel/random/boot_id /proc/uptime'
AUDIT = re.compile(r's9-la-ddr: PS audit boot=(0x[\da-f]+) FCLK0=\d+ enabled=0 '
                   r'reset=0(?:x0)? shifters=0xf HP0_WRCHAN_CTRL=(0x[\da-f]+)$')


# Fail closed on inspection errors for a still-existing process. Transient
# processes/fds can legitimately disappear from procfs during enumeration.
# Like any userspace inventory this is a snapshot, not an ownership lock.
OWNER_SCAN = (
    'scan_pl_owners() { local p fds st; for p in "$1"/[0-9]*; do '
    '[ -d "$p" ] || continue; '
    'if fds=$(find "$p/fd" -ignore_readdir_race -maxdepth 1 '
    "-lname '/dev/mem*' -o -lname '/dev/uio*' -o -lname '/dev/xdevcfg*' -o -lname '/dev/fpga*'); then "
    '[ -z "$fds" ] || { printf "PL fd owner: %s\\n" "$p"; return 1; }; '
    'else [ ! -d "$p" ] && continue; return 1; fi; '
    "grep -qE '/dev/(mem|uio[0-9]+|xdevcfg|fpga[^ ]*)( |$)' \"$p/maps\"; st=$?; "
    'case "$st" in 0) printf "PL mmap owner: %s\\n" "$p"; return 1;; 1) ;; '
    '*) [ ! -d "$p" ] || return 1;; esac; done; }'
)


def load_bundle(package, approved_manifest):
    files = {name: (package / name).read_bytes() for name in
             ('s9_la_ddr.ko', 'ddr-smoke', 'kernel-notes.sha256')}
    manifest = (package / 'SHA256SUMS').read_bytes()
    expected = ''.join(f'{hashlib.sha256(data).hexdigest()}  {name}\n' for name, data in files.items())
    if manifest != expected.encode('ascii'):
        raise RuntimeError('Local DDR package digest mismatch; rebuild before deploying')
    if hashlib.sha256(manifest).hexdigest() != approved_manifest:
        raise RuntimeError('DDR package is not the separately approved manifest')
    if files['kernel-notes.sha256'] != (EXPECTED_NOTES + '\n').encode('ascii'):
        raise RuntimeError('The DDR package does not match the audited NAND kernel notes')
    files['SHA256SUMS'] = manifest
    stream = io.BytesIO()
    with tarfile.open(fileobj=stream, mode='w:gz') as archive:
        for name, data in files.items():
            entry = tarfile.TarInfo(name)
            entry.size = len(data)
            entry.mode = 0o700 if name == 'ddr-smoke' else 0o600
            archive.addfile(entry, io.BytesIO(data))
    return stream.getvalue()


def check_jtag_targets(output):
    patterns = (r'\d+ +APU', r'\d+ +ARM Cortex-A9 MPCore #0 \(Running\)',
                r'\d+ +ARM Cortex-A9 MPCore #1 \(Running\)', r'\d+ +xc7z010')
    lines = [line.strip() for line in output.splitlines() if line.strip()]
    if len(lines) != len(patterns) or not all(re.fullmatch(p, line) for p, line in zip(patterns, lines)):
        raise RuntimeError(f'JTAG does not enumerate one running XC7Z010 and one APU: {output!r}')
    if len({line.split()[0] for line in lines}) != len(lines):
        raise RuntimeError(f'Duplicate JTAG target IDs: {output!r}')


def check_recovery(xsdb):
    with tempfile.TemporaryDirectory(prefix='s9-la-jtag-') as directory:
        script = Path(directory) / 'probe.tcl'
        script.write_text('connect -url tcp:127.0.0.1:3121\nputs [targets]\n')
        proc = subprocess.run([xsdb, str(script)], capture_output=True, text=True, timeout=20, check=True)
    check_jtag_targets(proc.stdout)
    print('Independent JTAG path: one running XC7Z010/APU; enumeration only', flush=True)


def clean_boot(shell, state, boot_id):
    if state != ['Xilinx Zynq FPGA Manager', 'operating']:
        raise RuntimeError(f'Unexpected factory FPGA manager state: {state}')
    boot, uptime = shell.run(BOOT_QUERY).splitlines()
    if boot != boot_id:
        raise RuntimeError('UART boot ID does not match the requested clean NAND boot')
    if not 0 <= float(uptime.split()[0]) < FRESH_SECONDS:
        raise RuntimeError('DDR smoke requires a fresh, controlled NAND reboot (<15 minutes)')
    # This exact kernel has neither OF overlays nor configfs. The generic
    # fpga-region platform device may exist, but it must not be bound.
    shell.run('test ! -e /run/s9-la-ddr-attempt && test ! -e /sys/module/s9_la_ddr && '
              'test ! -e /sys/module/s9_la_counter && test ! -e /dev/s9-la-ddr && '
              'test ! -e /dev/s9-la-counter && test ! -e /run/s9-la-web && '
              'test "$(systemctl show -p LoadState --value s9-la-web.service)" = not-found && '
              'test "$(ls -1 /sys/class/fpga_manager)" = fpga0 && '
              'test ! -d /sys/class/fpga_region && test ! -d /sys/class/fpga_bridge && '
              'test ! -e /sys/bus/platform/devices/fpga-region/driver && '
              'test ! -e /sys/kernel/config/device-tree/overlays && '
              'state=$(cat /sys/class/fpga_manager/fpga0/state) && test "$state" = operating && '
              "{ grep -Eq '^ *43[cd][0-9a-f]{5}-' /proc/iomem; test $? -eq 1; } && "
              'command -v insmod >/dev/null && { ' + OWNER_SCAN + '; scan_pl_owners /proc; }')
    prefix = shell.run("grep -q '^mtd0: .* \"factory-boot\"$' /proc/mtd && "
                       '(set -o pipefail; dd if=/dev/mtd0ro bs=2048 count=1266 status=none | sha256sum)')
    if prefix.split() != [counter.FACTORY_PREFIX_SHA256, '-']:
        raise RuntimeError(f'Unexpected factory boot prefix digest: {prefix}')


def activate(shell, state, boot_id, board, host, bundle):
    clean_boot(shell, state, boot_id)
    stage = shell.run('mktemp -d /run/s9-la-ddr.XXXXXXXX')
    if not re.fullmatch(r'/run/s9-la-ddr\.[a-zA-Z0-9]{8}', stage):
        raise RuntimeError(f'Unexpected tmpfs staging path: {stage!r}')
    try:
        digest = hashlib.sha256(bundle).hexdigest()
        counter.push_blob(shell, board, host, bundle, f'{stage}/bundle')
        print(shell.run(f'(cd {stage} && printf "%s  bundle\\n" {digest} | sha256sum -c --strict && '
                        'tar -xzf bundle && sha256sum -c --strict SHA256SUMS)'), flush=True)
        clean_boot(shell, state, boot_id)
        # The kernel checks live HP0 width, reset, shifters and idle FCLK0
        # before PCAP/GP0. This marker disallows a second attempt that boot,
        # including when UART stalls or the kernel quarantines the image.
        shell.run('mkdir -m 0700 /run/s9-la-ddr-attempt')
        print('Attempting pinned HP32 PCAP activation once; no NAND writes', flush=True)
        shell.run(f'insmod {stage}/s9_la_ddr.ko replace_factory=1', 35)
        log = shell.run("(set -o pipefail; dmesg | grep 's9-la-ddr:' | tail -8)")
        print(log, flush=True)
        audits = list(filter(None, (AUDIT.search(line) for line in log.splitlines())))
        if len(audits) != 1 or int(audits[0][1], 16) & 0xf != 4 or int(audits[0][2], 16) & 0x21 != 1:
            raise RuntimeError('PS audit did not confirm idle FCLK0, NAND and HP32')
        shell.run('test "$(cat /sys/module/s9_la_ddr/parameters/replace_factory)" = Y && '
                  'test -c /dev/s9-la-ddr && test "$(stat -c %a:%u:%g /dev/s9-la-ddr)" = 600:0:0 && '
                  'test "$(cat /sys/class/fpga_manager/fpga0/state)" = operating')
        result = shell.run(f'timeout 18 {stage}/ddr-smoke', 23)
        print(result, flush=True)
        if not result.endswith('\nS9_LA_DDR_HARDWARE_PASS'):
            raise RuntimeError('DDR smoke did not report hardware PASS')
    finally:
        if shell.available:
            shell.run(f'rm -r -- {stage}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--board', type=IPv4Address, default=IPv4Address('192.168.1.95'))
    parser.add_argument('--serial', default='/dev/ttyUSB0')
    parser.add_argument('--xsdb', default=XSDB)
    parser.add_argument('--activate-boot', type=UUID, metavar='OBSERVED_BOOT_ID',
                        help='try pinned internal HP32 once on this fresh controlled NAND boot')
    parser.add_argument('--approved-manifest', metavar='SHA256',
                        help='SHA-256 of SHA256SUMS recorded separately after reviewing the build')
    args = parser.parse_args()
    if args.activate_boot and not re.fullmatch(r'[a-f0-9]{64}', args.approved_manifest or ''):
        parser.error('--activate-boot requires a separately recorded --approved-manifest SHA256')
    if args.approved_manifest and not args.activate_boot:
        parser.error('--approved-manifest is only used with --activate-boot')
    bundle = load_bundle(PACKAGE, args.approved_manifest) if args.activate_boot else b''
    password = (counter.ROOT / 'out/serial-password.txt').read_bytes().strip()
    if not password:
        parser.error('UART credential not installed')
    check_recovery(args.xsdb)
    board = str(args.board)
    with socket.socket(type=socket.SOCK_DGRAM) as route:
        route.connect((board, 80))
        host = route.getsockname()[0]
    with counter.serial.Serial(args.serial, 115200, timeout=.15, exclusive=True) as tty:
        shell = counter.Console(tty, password)
        shell.login()
        try:
            state = counter.preflight(shell, EXPECTED_NOTES)
            print(shell.run(BOOT_QUERY), flush=True)
            if args.activate_boot:
                activate(shell, state, str(args.activate_boot), board, host, bundle)
        finally:
            if shell.available:
                shell.logout()


if __name__ == '__main__':
    main()
