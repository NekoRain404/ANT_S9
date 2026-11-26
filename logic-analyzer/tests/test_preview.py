#!/usr/bin/env python3
"""Exercise the actual loopback HTTP preview, not a replacement handler."""
import http.client
import json
from pathlib import Path
import sys
import threading
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'software/linux'))
from preview import make_server


class PreviewTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = make_server(0)
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.thread.join()
        cls.server.server_close()

    def request(self, method, path, body=None, headers=None):
        conn = http.client.HTTPConnection('127.0.0.1', self.port, timeout=2)
        try:
            conn.request(method, path, body, headers or {})
            response = conn.getresponse()
            return response.status, response.getheader('Content-Type'), response.read()
        finally:
            conn.close()

    def capture(self, **fields):
        cfg = dict(length=1024, pretrigger=321, divider=1, channel_mask=0x80000103,
                   trigger_mask=0x80000100, trigger_value=0x80000000)
        cfg.update(fields)
        status, _, body = self.request('POST', '/api/capture', json.dumps(cfg),
                                       {'Content-Type': 'application/json'})
        return status, json.loads(body)

    def test_chronological_mask_and_trigger(self):
        status, data = self.capture()
        self.assertEqual(status, 200)
        self.assertEqual(data['source'], 'demo')
        self.assertEqual(data['period_ns'], 40)
        self.assertEqual(data['trigger_index'], 321)
        words = data['words']
        self.assertEqual(len(words), 1024)
        self.assertTrue(all(word & ~0x80000103 == 0 for word in words))
        self.assertTrue(all(word & 0x80000100 != 0x80000000 for word in words[:321]))
        self.assertEqual(words[321] & 0x80000100, 0x80000000)
        self.assertGreater(len(set(words)), 2)
        self.assertEqual(self.capture()[1], data)

    def test_boundary_and_unsigned_channel_31(self):
        status, data = self.capture(length=1, pretrigger=0, divider=65535,
                                    channel_mask=1 << 31, trigger_mask=1 << 31)
        self.assertEqual(status, 200)
        self.assertEqual(data['period_ns'], 1310720)
        self.assertEqual(data['words'], [1 << 31])
        self.assertEqual(self.capture(pretrigger=1023, trigger_mask=0, trigger_value=0)[1]
                         ['trigger_index'], 1023)

    def test_invalid_config(self):
        for patch in (dict(length=0), dict(length=1025), dict(pretrigger=-1),
                      dict(pretrigger=1024), dict(channel_mask=0), dict(channel_mask=1 << 32),
                      dict(divider=1.0), dict(divider=65536), dict(divider=True),
                      dict(trigger_mask=4), dict(trigger_value=1), dict(unknown=3)):
            with self.subTest(patch=patch):
                status, data = self.capture(**patch)
                self.assertEqual(status, 400)
                self.assertIn('error', data)

    def test_routes_and_http_limits(self):
        for asset in ('/', '/app.mjs', '/waveform.mjs', '/analysis.mjs', '/scope.mjs', '/styles.css'):
            self.assertEqual(self.request('GET', asset)[0], 200)
        self.assertEqual(self.request('GET', '/../preview.py')[0], 404)
        self.assertEqual(self.request('GET', '/', headers={'Host': 'example.test'})[0], 403)
        self.assertEqual(self.request('POST', '/api/capture', '{}')[0], 415)
        headers = {'Content-Type': 'application/json'}
        for body in ('[', 'null', '{}', '{"length":1,"length":2}'):
            self.assertEqual(self.request('POST', '/api/capture', body, headers)[0], 400)
        self.assertEqual(self.request('POST', '/api/capture', ' ' * 4097, headers)[0], 413)
        self.assertEqual(self.request('POST', '/api/capture', '{}',
                         {**headers, 'Origin': 'http://example.test'})[0], 403)

    def test_canonical_default_port_host(self):
        # Exercise the HTTP port-80 logic without requiring a privileged port.
        server_port = self.server.server_port
        try:
            self.server.server_port = 80
            self.assertEqual(self.request('GET', '/', headers={'Host': '127.0.0.1'})[0], 200)
            self.assertEqual(self.request('POST', '/api/capture', '{}', {
                'Host': '127.0.0.1', 'Origin': 'http://127.0.0.1',
                'Content-Type': 'application/json',
            })[0], 400)  # Authorized but incomplete config.
            self.assertEqual(self.request('GET', '/', headers={
                'Host': '127.0.0.1', 'Origin': 'http://127.0.0.1:1234',
            })[0], 403)
        finally:
            self.server.server_port = server_port


if __name__ == '__main__':
    unittest.main()
