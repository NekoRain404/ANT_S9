#!/usr/bin/env python3
"""Local Debian/host UI preview. No physical capture backend is available here."""
import argparse
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import socket

# Keep these limits aligned with software/common/la_mmio.h and docs/MMIO.md.
CLOCK_PERIOD_NS = 20
MAX_SAMPLES = 1024
MAX_BODY = 4096
UINT32_MAX = (1 << 32) - 1
FIELDS = {'length': (1, MAX_SAMPLES), 'pretrigger': (0, MAX_SAMPLES - 1),
          'divider': (0, 65535), 'channel_mask': (1, UINT32_MAX),
          'trigger_mask': (0, UINT32_MAX), 'trigger_value': (0, UINT32_MAX)}
STATIC = {'/': ('index.html', 'text/html'), '/styles.css': ('styles.css', 'text/css'),
          '/app.mjs': ('app.mjs', 'text/javascript'),
          '/waveform.mjs': ('waveform.mjs', 'text/javascript'),
          '/analysis.mjs': ('analysis.mjs', 'text/javascript'),
          '/scope.mjs': ('scope.mjs', 'text/javascript')}


def unique_fields(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError('Duplicate JSON field')
        obj[key] = value
    return obj


def config_from_json(body):
    config = json.loads(body.decode('utf-8'), object_pairs_hook=unique_fields)
    if not isinstance(config, dict) or config.keys() != FIELDS.keys():
        raise ValueError('Capture requires exactly these fields: ' + ', '.join(FIELDS))
    for key, (low, high) in FIELDS.items():
        value = config[key]
        if type(value) is not int or not low <= value <= high:
            raise ValueError(f'{key} must be an integer in [{low}, {high}]')
    if config['pretrigger'] >= config['length']:
        raise ValueError('pretrigger must be less than length')
    if config['trigger_mask'] & ~config['channel_mask']:
        raise ValueError('Enable all trigger channels in the channel mask')
    if config['trigger_value'] & ~config['trigger_mask']:
        raise ValueError('trigger_value must only set bits selected by trigger_mask')
    return config


def demo_capture(config):
    enabled = config['channel_mask']
    mask, value = config['trigger_mask'], config['trigger_value']
    trigger = config['pretrigger']
    lanes = [i for i in range(32) if enabled & (1 << i)]
    words = []
    for index in range(config['length']):
        # Give even the high-order lanes useful transitions in a short record.
        word = sum((((index + 7 * i) // (3 + 2 * i)) & 1) << i for i in lanes)
        if index == trigger:
            word = (word & ~mask) | value
        elif index < trigger and mask and (word & mask) == value:
            word ^= mask & -mask
        words.append(word)
    return {'source': 'demo', 'period_ns': CLOCK_PERIOD_NS * (config['divider'] + 1),
            'trigger_index': trigger, 'config': config, 'words': words}


class PreviewHandler(BaseHTTPRequestHandler):
    def respond(self, status, mime, body):
        self.send_response(status)
        self.send_header('Content-Type', mime + '; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Security-Policy',
                         "default-src 'self'; style-src 'self'; object-src 'none'; "
                         "base-uri 'none'; frame-ancestors 'none'; form-action 'self'")
        self.end_headers()
        self.wfile.write(body)

    def json_response(self, status, content):
        self.respond(status, 'application/json', json.dumps(content).encode('utf-8'))

    def trusted(self):
        hosts = [f'127.0.0.1:{self.server.server_port}']
        if self.server.server_port == 80:
            hosts.append('127.0.0.1')
        if (self.headers.get_all('Host') in [[host] for host in hosts] and
                self.headers.get_all('Origin') in [None, *[[f'http://{host}'] for host in hosts]]):
            return True
        self.json_response(403, {'error': 'Access the preview from its loopback URL'})
        return False

    def do_GET(self):
        if not self.trusted():
            return
        if self.path == '/api/info':
            self.json_response(200, {'source': 'demo', 'clock_period_ns': CLOCK_PERIOD_NS})
            return
        if self.path not in self.server.assets:
            self.json_response(404, {'error': 'Not found'})
            return
        mime, body = self.server.assets[self.path]
        self.respond(200, mime, body)

    def do_POST(self):
        if not self.trusted():
            return
        if self.path != '/api/capture':
            self.json_response(404, {'error': 'Not found'})
            return
        if self.headers.get_content_type() != 'application/json':
            self.json_response(415, {'error': 'Use application/json'})
            return
        lengths = self.headers.get_all('Content-Length', [])
        if (len(lengths) != 1 or not lengths[0].isascii() or not lengths[0].isdecimal()
                or self.headers.get('Transfer-Encoding') is not None):
            self.json_response(400, {'error': 'Expected one decimal Content-Length'})
            return
        digits = lengths[0].lstrip('0')
        if len(digits) > len(str(MAX_BODY)) or int(digits or '0') > MAX_BODY:
            self.json_response(413, {'error': 'Request is too large'})
            return
        try:
            body = self.rfile.read(int(digits or '0'))
            if len(body) != int(digits or '0'):
                raise ValueError('Incomplete request body')
            config = config_from_json(body)
        except (ValueError, RecursionError) as error:
            self.json_response(400, {'error': 'Invalid JSON' if not isinstance(error, ValueError)
                                    else str(error)})
            return
        except socket.timeout:
            self.json_response(408, {'error': 'Request timed out'})
            return
        self.json_response(200, demo_capture(config))


class PreviewServer(HTTPServer):
    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(3)
        return connection, address


def make_server(port):
    static_dir = Path(__file__).resolve().parent / 'static'
    assets = {route: (mime, (static_dir / name).read_bytes())
              for route, (name, mime) in STATIC.items()}
    server = PreviewServer(('127.0.0.1', port), PreviewHandler)
    server.assets = assets
    return server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--demo', required=True, action='store_true',
                        help='explicitly select the simulation-only backend')
    parser.add_argument('--port', type=int, default=8091)
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error('--port must be in [0, 65535]')
    with make_server(args.port) as server:
        print(f'Demo only: http://127.0.0.1:{server.server_port}/', flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == '__main__':
    main()
