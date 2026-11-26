#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
"$vivado_bin/xvlog" -sv "$here/../rtl/la_record_pack.sv" "$here/tb_record_pack.sv"
"$vivado_bin/xelab" tb_record_pack -s tb_pack
"$vivado_bin/xsim" tb_pack -runall | tee result.txt
grep -q '^PASS: ' result.txt
