#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
"$vivado_bin/xvlog" "$vivado_bin/../data/verilog/src/glbl.v" "$here/../rtl/la_external_inputs.v"
"$vivado_bin/xvlog" -sv "$here/tb_external_inputs.sv"
"$vivado_bin/xelab" -L unisims_ver tb_external_inputs glbl -s tb_external_inputs
"$vivado_bin/xsim" tb_external_inputs -runall | tee result.txt
grep -q '^PASS: external inputs ' result.txt
! grep -q 'Fatal:' result.txt
