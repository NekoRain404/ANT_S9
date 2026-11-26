#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
"$vivado_bin/xvlog" -sv "$here/../rtl/la_adaptive_sampler.sv" "$here/tb_adaptive_sampler.sv"
"$vivado_bin/xelab" tb_adaptive_sampler -s tb_adaptive
"$vivado_bin/xsim" tb_adaptive -runall | tee result.txt
grep -q '^PASS: adaptive sampler ' result.txt
! grep -q 'Fatal:' result.txt
