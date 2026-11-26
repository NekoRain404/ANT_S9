#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
rtl=$here/../rtl
"$vivado_bin/xvlog" -sv "$rtl/la_adaptive_sampler.sv" "$rtl/la_record_pack.sv" \
    "$rtl/la_sample_mailbox.sv" "$rtl/la_external_capture.sv" "$here/tb_external_capture.sv"
"$vivado_bin/xelab" tb_external_capture -s tb_external_capture
"$vivado_bin/xsim" tb_external_capture -runall | tee result.txt
grep -q '^PASS: external capture ' result.txt
! grep -q 'Fatal:' result.txt
