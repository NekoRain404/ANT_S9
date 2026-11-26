"""Host checks for the board preflight/activation guard. Never opens UART."""
import importlib.util
from pathlib import Path
import unittest
import io
import hashlib
from tempfile import TemporaryDirectory
from urllib.error import URLError
from unittest.mock import Mock, patch

SCRIPT = Path(__file__).resolve().parents[1] / 'software/linux/deploy-counter.py'
spec = importlib.util.spec_from_file_location('deploy_counter', SCRIPT)
deploy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deploy)
EXPECTED = '1' * 64
STATE = ['Xilinx Zynq FPGA Manager', 'operating']


class DeploymentGuardTest(unittest.TestCase):
    def test_mismatched_kernel_prevents_any_manager_operation(self):
        shell = Mock()
        shell.run.return_value = ('0\n6.18.64 armv7l\nbitmain,antminer-s9-debian-nand\n'
                                  'ubi0:rootfs ubifs\ntmpfs\n' + '2' * 64 + '  /sys/kernel/notes')
        with self.assertRaisesRegex(RuntimeError, 'kernel build'):
            deploy.preflight(shell, EXPECTED)
        self.assertEqual(shell.run.call_count, 1)
        self.assertIn('sha256sum /sys/kernel/notes', shell.run.call_args.args[0])

    def test_inactive_or_unknown_manager_is_not_a_factory_boot(self):
        shell = Mock()
        with self.assertRaisesRegex(RuntimeError, 'unexpected factory'):
            deploy.activate(shell, ['Xilinx Zynq FPGA Manager', 'unknown'], '', '')
        shell.run.assert_not_called()

    def test_factory_hash_is_mandatory_before_staging(self):
        shell = Mock()
        shell.run.side_effect = ['/sbin/insmod', '0' * 64 + '  -']
        with self.assertRaisesRegex(RuntimeError, 'prefix digest'):
            deploy.activate(shell, STATE, '', '')
        self.assertEqual(shell.run.call_count, 2)
        self.assertIn('dd if=/dev/mtd0ro ', shell.run.call_args.args[0])

    def test_devmem_owner_blocks_before_bundle_access(self):
        shell = Mock()
        shell.run.side_effect = ['/sbin/insmod', deploy.FACTORY_PREFIX_SHA256 + '  -', '/proc/2/fd/1']
        with patch.object(deploy, 'make_bundle') as archive:
            with self.assertRaisesRegex(RuntimeError, 'owns /dev/mem'):
                deploy.activate(shell, STATE, '', '')
            archive.assert_not_called()

    def test_web_start_waits_until_listener_is_ready(self):
        net = Mock()
        net.open.side_effect = [URLError(ConnectionRefusedError()), io.BytesIO(
            b'{"source":"fpga-counter","clock_period_ns":20}')]
        with patch.object(deploy.time, 'sleep'):
            deploy.wait_web_info(net, 'http://192.168.1.95:8091')
        self.assertEqual(net.open.call_count, 2)

    def test_web_refuses_unexpected_backend_without_retry(self):
        net = Mock()
        net.open.return_value = io.BytesIO(b'{"source":"demo","clock_period_ns":20}')
        with self.assertRaisesRegex(RuntimeError, 'Unexpected live capture backend'):
            deploy.wait_web_info(net, 'http://192.168.1.95:8091')
        self.assertEqual(net.open.call_count, 1)

    def test_ddr_start_uses_only_the_ddr_device_and_does_not_activate(self):
        shell, push, wait = Mock(), Mock(), Mock()
        with TemporaryDirectory() as tmp:
            web = Path(tmp)
            payload = b'arm web binary fixture'
            (web / 's9-la-web').write_bytes(payload)
            (web / 'SHA256SUMS').write_text(hashlib.sha256(payload).hexdigest() + '  s9-la-web\n')
            with patch.object(deploy, 'WEB', web), patch.object(deploy, 'push_blob', push), patch.object(deploy, 'wait_web_info', wait):
                deploy.start_web(shell, STATE, '192.168.1.95', '192.168.1.7', 8091, backend='ddr')
        commands = [call.args[0] for call in shell.run.call_args_list]
        self.assertIn('test -d /sys/module/s9_la_ddr', commands[0])
        self.assertIn('test -c /dev/s9-la-ddr', commands[0])
        self.assertIn('test ! -e /dev/s9-la-counter', commands[0])
        cmd = next(c for c in commands if 'systemd-run' in c)
        for arg in ['OpenFile=/dev/s9-la-ddr:capture-ddr', '--backend=ddr', 'DynamicUser=yes', '--client=192.168.1.7']:
            self.assertIn(arg, cmd)
        self.assertFalse(any('insmod' in c or '/dev/mtd' in c for c in commands))
        self.assertEqual(wait.call_args.args[2], 'fpga-counter-ddr')
        push.assert_called_once()

    def test_fifo_cannot_replace_an_active_ddr_module(self):
        class FailedDDROwnerCheck(RuntimeError):
            pass

        shell = Mock()
        def run(cmd):
            if 'test ! -e /sys/module/s9_la_ddr' in cmd:
                raise FailedDDROwnerCheck
            return '/sbin/insmod'
        shell.run.side_effect = run
        with self.assertRaises(FailedDDROwnerCheck):
            deploy.activate(shell, STATE, '', '')
        self.assertEqual(shell.run.call_count, 1)

    def test_uart_timeout_disables_further_commands(self):
        tty = Mock()
        c = deploy.Console(tty, b'placeholder')
        with self.assertRaises(deploy.UARTTimeout):
            c.wait(b'impossible', 0)
        with self.assertRaises(deploy.UARTTimeout):
            c.run('must never be sent')
        tty.write.assert_not_called()


if __name__ == '__main__':
    unittest.main()
