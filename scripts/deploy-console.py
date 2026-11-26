#!/usr/bin/env python3
"""Deploy the S9 Web console via UART login and a one-use LAN transfer."""
import argparse
import hashlib
import io
from ipaddress import IPv4Address
from pathlib import Path
import re
import socket
import subprocess
import tarfile
import tempfile
import threading
import time

import serial

ROOT = Path(__file__).resolve().parents[1]
OVERLAY = ROOT / 'rootfs/overlay'
OVERLAY_FILES = (
    'var/www/html/index.html',
    'var/www/html/assets/console.css',
    'var/www/html/assets/console.js',
    'etc/nginx/sites-available/default',
    'etc/systemd/system/s9-board-api.service',
)
API_PATH = 'usr/local/sbin/s9-board-api'
INSTALLER = r'''#!/bin/bash
set -Eeuo pipefail
backup=$(mktemp -d /var/backups/s9-console.XXXXXXXX)
old_enabled=$(systemctl is-enabled s9-board-api.service 2>/dev/null || true)
old_active=$(systemctl is-active s9-board-api.service 2>/dev/null || true)
rollback() {
    rc=$?
    trap - ERR
    set +e
    systemctl stop s9-board-api.service
    if [ "$old_enabled" != enabled ]; then systemctl disable s9-board-api.service; fi
    for dest in "$@"; do
        if [ -e "$backup/$dest" ]; then cp -a -- "$backup/$dest" "/$dest"; else rm -f -- "/$dest"; fi
    done
    systemctl daemon-reload
    if [ "$old_enabled" = enabled ]; then systemctl enable s9-board-api.service; fi
    if [ "$old_active" = active ]; then systemctl start s9-board-api.service; fi
    nginx -t && systemctl reload nginx.service
    exit "$rc"
}
paths=(PATHS)
for dest in "${paths[@]}"; do
    if [ -e "/$dest" ]; then (cd / && cp --parents -a -- "$dest" "$backup"); fi
done
trap 'rollback "${paths[@]}"' ERR
for dest in "${paths[@]}"; do
    install -D -m "$(stat -c '%a' "payload/$dest")" "payload/$dest" "/$dest"
done
systemctl daemon-reload
systemctl restart s9-board-api.service
nginx -t
systemctl reload nginx.service
status_ok() {
    grep -qE '^HTTP/1\.[01] 200 ' response && grep -qF 'Antminer S9 / Zynq-7010' response
}
for attempt in 1 2 3 4 5; do
    if (exec 4<>/dev/tcp/127.0.0.1/80; printf 'GET /api/status HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n' >&4; timeout 4 cat <&4) > response; then
        if status_ok; then break; fi
    fi
    sleep 1
done
status_ok
systemctl enable s9-board-api.service
sync
trap - ERR
printf 'S9_INSTALLED %s\n' "$backup"
'''


def make_bundle():
    with tempfile.TemporaryDirectory(prefix='s9-console-') as temp:
        api = Path(temp) / 's9-board-api'
        subprocess.run([
            'arm-linux-gnueabihf-gcc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
            '-fstack-protector-strong', '-D_FORTIFY_SOURCE=2', '-Wl,--as-needed,-z,relro,-z,now',
            str(ROOT / 'web/board-api.c'), '-o', str(api),
        ], check=True)
        files = {name: (OVERLAY / name).read_bytes() for name in OVERLAY_FILES}
        files[API_PATH] = api.read_bytes()

    stream = io.BytesIO()
    installer = INSTALLER.replace('PATHS', '\n'.join(files)).encode()
    with tarfile.open(fileobj=stream, mode='w:gz') as archive:
        for name, data, mode in [('install.sh', installer, 0o700)] + [
            ('payload/' + name, data, 0o755 if name == API_PATH else 0o644)
            for name, data in files.items()
        ]:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = mode
            archive.addfile(info, io.BytesIO(data))
    return stream.getvalue()


def serve_bundle(listener, board, payload):
    try:
        end = time.monotonic() + 120
        while (remaining := end - time.monotonic()) > 0:
            listener.settimeout(remaining)
            connection, peer = listener.accept()
            with connection:
                if peer[0] == board:
                    connection.settimeout(30)
                    connection.sendall(payload)
                    return
    except OSError:
        # The UART transfer command checks for completion and verifies the checksum.
        return


def deploy(tty, password, host, port, checksum):
    login = rb'antminer-s9 login: *'
    user_prompt = rb's9@antminer-s9:[^\r\n]*\$ '
    root_prompt = rb'S9DEPLOY# '

    def send(line):
        for byte in line + b'\r':
            tty.write(bytes((byte,)))
            time.sleep(.040)
        tty.flush()

    def wait(pattern, seconds, description):
        end = time.monotonic() + seconds
        buf = bytearray()
        while time.monotonic() < end:
            buf.extend(tty.read(tty.in_waiting or 1))
            if re.search(pattern, buf):
                return bytes(buf)
        tail = bytes(buf[-1000:]).replace(password, b'[redacted]')
        raise RuntimeError(f'Timeout waiting for {description}: {tail!r}')

    def command(line, output, seconds=12):
        send(line.encode())
        # Require a complete output line and then the shell prompt, never an echo.
        return wait(rb'\n(' + output + rb')\r?\n[^\n]*' + root_prompt, seconds, line)

    send(b'')
    wait(login, 10, 'serial login prompt')
    send(b's9')
    wait(rb'Password:', 5, 'serial password prompt')
    send(password)
    wait(user_prompt, 20, 's9 shell')
    send(b"sudo -S -p S9ROOT: env 'PS1=S9DEPLOY# ' bash --norc --noediting -i")
    wait(rb'(?:^|[\r\n])S9ROOT:', 10, 'sudo password prompt')
    send(password)
    wait(rb'(?:^|[\r\n])' + root_prompt, 12, 'deployment shell')

    staged = False
    try:
        command('id -u', b'0')
        command('stage=$(mktemp -d) && echo "$stage"', rb'/tmp/tmp[.][A-Za-z0-9]+')
        staged = True
        command('cd "$stage" && echo S9_STAGE', b'S9_STAGE')
        command(f"timeout 30 bash -c 'cat </dev/tcp/{host}/{port} >bundle' && echo S9_RECEIVED",
                b'S9_RECEIVED', 35)
        command('sha256sum bundle', checksum.encode() + b'  bundle')
        output = command('tar -xzf bundle && bash install.sh', rb'S9_INSTALLED /var/backups/[-.\w]+', 80)
        print(re.search(rb'S9_INSTALLED (/var/backups/[-.\w]+)', output).group(1).decode())
    finally:
        try:
            if staged:
                command('cd / && rm -r -- "$stage" && echo S9_CLEAN', b'S9_CLEAN')
        finally:
            send(b'exit')
            wait(user_prompt, 10, 'return to s9 shell')
            send(b'exit')
            wait(login, 10, 'return to login prompt')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', default='/dev/ttyUSB0')
    parser.add_argument('--board', type=IPv4Address, default='192.168.1.95')
    parser.add_argument('--host', type=IPv4Address, help='host address for the LAN transfer (default: route to board)')
    args = parser.parse_args()
    board = str(args.board)
    if args.host is not None:
        host = str(args.host)
    else:
        with socket.socket(type=socket.SOCK_DGRAM) as route:
            route.connect((board, 80))
            host = route.getsockname()[0]
    password = (ROOT / 'out/serial-password.txt').read_bytes().strip()
    if not password:
        parser.error('out/serial-password.txt is empty')
    payload = make_bundle()
    with socket.socket() as listener, serial.Serial(args.serial, 115200, timeout=.15, exclusive=True) as tty:
        listener.bind((host, 0))
        listener.listen()
        threading.Thread(target=serve_bundle, args=(listener, board, payload), daemon=True).start()
        deploy(tty, password, host, listener.getsockname()[1], hashlib.sha256(payload).hexdigest())
    print(f'Console installed. Local API health check passed. Open http://{board}/')


if __name__ == '__main__':
    main()
