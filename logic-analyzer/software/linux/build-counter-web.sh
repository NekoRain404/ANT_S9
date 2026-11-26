#!/usr/bin/env bash
# No target Go, Python or shared libraries required.
set -euo pipefail
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
out=$(cd -- "$src/../../.." && pwd)/build/logic-analyzer/linux/counter/web
mkdir -p -- "$out"
cd -- "$src"
rm -f -- "$out/SHA256SUMS"
tmp=$(mktemp -d "$out/.build.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
go test ./...
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -ldflags='-s -w' -o "$tmp/s9-la-web" .
mv -- "$tmp/s9-la-web" "$out/s9-la-web"
(cd -- "$out" && sha256sum s9-la-web > SHA256SUMS && file s9-la-web)
