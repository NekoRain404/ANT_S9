#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
"$vivado_bin/xvlog" -sv "$here/../rtl/"{capture_core,la_record_pack,la_ddr_capture}.sv "$here/tb_ddr_capture.sv"
"$vivado_bin/xelab" tb_ddr_capture -s tb_ddr
"$vivado_bin/xsim" tb_ddr -runall | tee result.txt
grep -q '^PASS: DDR capture ' result.txt
