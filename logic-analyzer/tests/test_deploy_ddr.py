"""Host-only positive and fail-closed tests for DDR bring-up (no UART)."""
import importlib.util
from pathlib import Path
import tempfile
import subprocess
import shlex
from unittest.mock import Mock, patch
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'software/linux/deploy-ddr.py'
spec = importlib.util.spec_from_file_location('deploy_ddr', SCRIPT)
ddr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ddr)

BOOT = '194d87e4-5b82-4c3e-8ac6-8a9567c1d2b6'
STATE = ['Xilinx Zynq FPGA Manager', 'operating']
STAGE = '/run/s9-la-ddr.01234567'
JTAG = '''  1  APU
     2  ARM Cortex-A9 MPCore #0 (Running)
     3  ARM Cortex-A9 MPCore #1 (Running)
  4  xc7z010'''
AUDIT = '[  11.005493] s9-la-ddr: PS audit boot=0x4 FCLK0=50000000 enabled=0 reset=0 shifters=0xf HP0_WRCHAN_CTRL=0xf01'


class DdrDeployTest(unittest.TestCase):
    def test_one_running_s9_jtag_target(self):
        ddr.check_jtag_targets(JTAG)
        for other in (JTAG.replace('xc7z010', 'xc7z020'), JTAG + '\n5 APU',
                      JTAG.replace('(Running)', '(Stopped)', 1), ''):
            with self.assertRaisesRegex(RuntimeError, 'JTAG'):
                ddr.check_jtag_targets(other)

    def test_preflight_rejects_stale_boot_or_prefix(self):
        for result, match in ((f'{BOOT}\n900.01 1.00', 'fresh'),
                              ('12345678-5678-4213-aaaa-82d220297e53\n60.00 1.00', 'boot ID')):
            shell = Mock()
            shell.run.return_value = result
            with self.assertRaisesRegex(RuntimeError, match):
                ddr.clean_boot(shell, STATE, BOOT)
            self.assertEqual(shell.run.call_count, 1)
        shell = Mock()
        shell.run.side_effect = [f'{BOOT}\n60.00 100.0', 'quiet', '0' * 64 + '  -']
        with self.assertRaisesRegex(RuntimeError, 'factory boot prefix'):
            ddr.clean_boot(shell, STATE, BOOT)
        self.assertIn('/dev/mtd0ro', shell.run.call_args.args[0])

    def test_live_owners_block_transfer(self):
        shell = Mock()
        shell.run.side_effect = [f'{BOOT}\n60.00 100.0', RuntimeError('existing PL owner')]
        with patch.object(ddr.counter, 'push_blob') as push:
            with self.assertRaisesRegex(RuntimeError, 'existing PL owner'):
                ddr.activate(shell, STATE, BOOT, '192.0.2.1', '192.0.2.2', b'bundle')
            push.assert_not_called()

    def test_only_one_attempt_requires_audit_node_and_live_smoke(self):
        for audit, node, smoke, error in (
                (AUDIT, '', 'PASS frame\nS9_LA_DDR_HARDWARE_PASS', None),
                (AUDIT, '', 'S9_LA_DDR_HARDWARE_PASS\nextra output', 'hardware PASS'),
                (AUDIT, RuntimeError('no device'), '', 'no device'),
                (AUDIT.replace('0xf01', '0xf00'), '', '', 'PS audit'),
                (AUDIT.replace('enabled=0', 'enabled=1'), '', '', 'PS audit')):
            shell = Mock()
            shell.run.side_effect = [STAGE, 'hashes OK', '', '', audit, node, smoke, '']
            # Always leave cleanup reachable even on an early failure.
            with patch.object(ddr, 'clean_boot') as pre, patch.object(ddr.counter, 'push_blob'):
                if error:
                    with self.assertRaisesRegex(RuntimeError, error):
                        ddr.activate(shell, STATE, BOOT, '192.0.2.1', '192.0.2.2', b'bundle')
                else:
                    ddr.activate(shell, STATE, BOOT, '192.0.2.1', '192.0.2.2', b'bundle')
                self.assertEqual(pre.call_count, 2)
                commands = [call.args[0] for call in shell.run.call_args_list]
                self.assertIn('mkdir -m 0700 /run/s9-la-ddr-attempt', commands[2])
                self.assertEqual(sum('insmod ' in cmd for cmd in commands), 1)
                self.assertTrue(commands[-1].endswith(f'rm -r -- {STAGE}'))

    def test_owner_scan_blocks_owners_and_inspection_errors(self):
        with tempfile.TemporaryDirectory() as tmp:
            proc = Path(tmp) / '42'
            proc.mkdir()
            fd = proc / 'fd'
            fd.mkdir()
            maps = proc / 'maps'
            maps.touch()

            def scan():
                cmd = ddr.OWNER_SCAN + f'; scan_pl_owners {shlex.quote(tmp)}'
                return subprocess.run(['bash', '-c', cmd], capture_output=True).returncode

            self.assertEqual(scan(), 0)
            (fd / '3').symlink_to('/dev/mem')
            self.assertNotEqual(scan(), 0)
            (fd / '3').unlink()
            maps.write_text('10000-11000 rw-p 00000000 00:00 0 /dev/uio0 (deleted)\n')
            self.assertNotEqual(scan(), 0)
            maps.unlink()  # PID still exists, so inability to read maps is fatal.
            self.assertNotEqual(scan(), 0)
            maps.touch()
            fd.rmdir()
            self.assertNotEqual(scan(), 0)

    def test_manifest_covers_exact_payload_and_notes(self):
        import hashlib
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            files = {'s9_la_ddr.ko': b'ko', 'ddr-smoke': b'elf',
                     'kernel-notes.sha256': (ddr.EXPECTED_NOTES + '\n').encode()}
            lines = ''.join(f'{hashlib.sha256(data).hexdigest()}  {name}\n' for name, data in files.items())
            (path / 'SHA256SUMS').write_text(lines)
            for name, data in files.items():
                (path / name).write_bytes(data)
            manifest_digest = hashlib.sha256(lines.encode()).hexdigest()
            with self.assertRaisesRegex(RuntimeError, 'approved'):
                ddr.load_bundle(path, '0' * 64)
            bundle = ddr.load_bundle(path, manifest_digest)
            self.assertIsInstance(bundle, bytes)
            self.assertTrue(bundle)
            (path / 'ddr-smoke').write_text('tampered')
            with self.assertRaisesRegex(RuntimeError, 'digest'):
                ddr.load_bundle(path, manifest_digest)


if __name__ == '__main__':
    unittest.main()
