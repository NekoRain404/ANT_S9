#!/usr/bin/env python3
"""Host integration tests for the S9 board telemetry HTTP service."""
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class BoardApi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='s9-api-test-')
        cls.root = Path(cls.temp.name)
        for path, value in {
            'proc/uptime': '1234.50 1000.00\n',
            'proc/loadavg': '0.10 0.20 0.30 1/99 1234\n',
            'proc/meminfo': 'MemTotal:       524288 kB\nMemAvailable:   262144 kB\n',
            'etc/debian_version': '13.8\n',
            'sys/class/net/end0/operstate': 'up\n',
            'sys/class/net/end0/speed': '1000\n',
            'sys/class/net/end0/address': '00:0a:35:00:01:22\n',
            'sys/class/ubi/ubi0/mtd_num': '1\n',
            'sys/class/leds/s9:red:status/brightness': '0\n',
            'sys/class/leds/s9:green:status/brightness': '1\n',
            'sys/class/leds/s9:green:d2/brightness': '0\n',
        }.items():
            dest = cls.root / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(value)
        cls.binary = cls.root / 'board-api'
        subprocess.run(['cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                        str(ROOT / 'web/board-api.c'), '-o', str(cls.binary)], check=True)
        cls.port = cls._free_port()
        env = dict(os.environ, S9_SYSROOT=str(cls.root), S9_LISTEN=f'127.0.0.1:{cls.port}')
        cls.proc = subprocess.Popen([str(cls.binary)], env=env, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.PIPE)
        for _ in range(100):
            try:
                with socket.create_connection(('127.0.0.1', cls.port), timeout=.1):
                    break
            except OSError:
                if cls.proc.poll() is not None:
                    raise RuntimeError(cls.proc.stderr.read().decode())
                time.sleep(.02)
        else:
            raise RuntimeError('API server did not start')

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        try:
            with socket.create_connection(('127.0.0.1', cls.port), timeout=.2):
                pass
        except OSError:
            pass
        cls.proc.wait(timeout=2)
        cls.temp.cleanup()

    @staticmethod
    def _free_port():
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            return sock.getsockname()[1]

    def request(self, method, path, body=None):
        with socket.create_connection(('127.0.0.1', self.port), timeout=2) as sock:
            data = (f'{method} {path} HTTP/1.1\r\nHost: 127.0.0.1:{self.port}\r\n'
                    f'Origin: http://127.0.0.1:{self.port}\r\n'
                    f'Content-Length: {len(body or b"")}\r\nConnection: close\r\n\r\n').encode()
            sock.sendall(data + (body or b''))
            chunks = []
            while chunk := sock.recv(4096):
                chunks.append(chunk)
        head, payload = b''.join(chunks).split(b'\r\n\r\n', 1)
        return int(head.split()[1]), json.loads(payload)

    def test_status_contains_live_board_fields(self):
        (self.root / 'sys/class/leds/s9:red:status/brightness').write_text('0\n')
        status, body = self.request('GET', '/api/status')
        self.assertEqual(status, 200)
        self.assertEqual(body['debian'], '13.8')
        self.assertEqual(body['network']['interface'], 'end0')
        self.assertIn('ipv4', body['network'])
        self.assertEqual(body['network']['speed_mbps'], 1000)
        self.assertEqual(body['nand']['mtd'], 1)
        self.assertEqual(body['memory']['total_kb'], 524288)
        self.assertEqual(body['leds']['s9:red:status'], 0)

    def test_led_write_is_limited_to_declared_leds_and_binary_states(self):
        body = b'{"led":"s9:red:status","state":1}'
        status, result = self.request('POST', '/api/led', body)
        self.assertEqual(status, 200)
        self.assertTrue(result['ok'])
        self.assertEqual((self.root / 'sys/class/leds/s9:red:status/brightness').read_text(), '1\n')
        status, _ = self.request('POST', '/api/led', b'{"led":"gpio47","state":1}')
        self.assertEqual(status, 400)
        status, _ = self.request('POST', '/api/led', b'{"led":"s9:red:status","state":2}')
        self.assertEqual(status, 400)

    def test_cross_origin_led_requests_are_rejected(self):
        body = b'{"led":"s9:red:status","state":1}'
        with socket.create_connection(('127.0.0.1', self.port), timeout=2) as sock:
            request = (f'POST /api/led HTTP/1.1\r\nHost: 127.0.0.1:{self.port}\r\n'
                       f'Origin: http://attacker.invalid\r\nContent-Length: {len(body)}\r\n'
                       'Connection: close\r\n\r\n').encode()
            sock.sendall(request + body)
            response = sock.recv(1024)
        self.assertIn(b'403 Forbidden', response)

    def test_unknown_routes_are_not_commands(self):
        status, _ = self.request('GET', '/api/run?cmd=id')
        self.assertEqual(status, 404)


if __name__ == '__main__':
    unittest.main()
