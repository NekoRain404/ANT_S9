#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tests/test_s9_board_api.py
node --check rootfs/overlay/var/www/html/assets/console.js
python3 - <<'PY'
from html.parser import HTMLParser
from pathlib import Path
import re
class Check(HTMLParser):
    pass
p=Check(); p.feed(Path('rootfs/overlay/var/www/html/index.html').read_text()); p.close()
html=Path('rootfs/overlay/var/www/html/index.html').read_text()
for marker in ('/assets/console.css', '/assets/console.js', 'page-overview', 'page-hardware', 'page-diagnostics'):
    assert marker in html, marker
js=Path('rootfs/overlay/var/www/html/assets/console.js').read_text()
ids=set(re.findall(r'\bid="([^"]+)"', html))
selectors=set(re.findall(r"\$\('([^']+)'\)", js))
assert selectors <= ids, f'Missing dashboard element IDs: {sorted(selectors - ids)}'
assert not re.search(r'\sstyle=', html), 'Inline styles are blocked by nginx CSP'
nginx=Path('rootfs/overlay/etc/nginx/sites-available/default').read_text()
assert 'proxy_pass http://127.0.0.1:8090' in nginx
assert "default-src 'self'" in nginx
unit=Path('rootfs/overlay/etc/systemd/system/s9-board-api.service').read_text()
assert 'NoNewPrivileges=yes' in unit and 'ProtectSystem=full' in unit
print('Dashboard markup, nginx proxy/CSP, and hardened service: PASS')
PY
api=$(mktemp)
trap 'rm -f "$api"' EXIT
arm-linux-gnueabihf-gcc -std=c11 -O2 -Wall -Wextra -Werror \
  -fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wl,--as-needed,-z,relro,-z,now \
  web/board-api.c -o "$api"
file "$api" | grep 'ARM, EABI5'
needed=$(LC_ALL=C readelf -d "$api" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p')
for lib in $needed; do
  case "$lib" in
    libc.so.6|ld-linux-armhf.so.3) ;;
    *) echo "Unexpected ARMHF runtime dependency: $lib" >&2; exit 1 ;;
  esac
done
printf '%s\n' 'ARMHF runtime dependencies: PASS'
