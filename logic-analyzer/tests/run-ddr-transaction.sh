#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
src="$here/../software/linux/device"
bin=$(mktemp)
trap 'rm -f -- "$bin"' EXIT
# Disable PIE to avoid ASan shadow collisions on some Linux hosts.
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -g -O1 -fno-omit-frame-pointer -no-pie \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -I"$src" -I"$here/../software/common" \
    "$here/test_ddr_transaction.c" "$src/s9_ddr_transaction.c" -o "$bin"
"$bin"
