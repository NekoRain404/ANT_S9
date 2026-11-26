#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
"$vivado_bin/xvlog" -sv "$here/../rtl/capture_core.sv" "$here/tb_capture_core.sv"
"$vivado_bin/xelab" tb_capture_core -s tb_capture
"$vivado_bin/xsim" tb_capture -runall | tee result.txt
grep -q '^PASS: ' result.txt
