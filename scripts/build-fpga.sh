#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$PWD
bin=${VIVADO_BIN_DIR:-/opt/Xilinx/2025.1/Vivado/bin}
mkdir -p build/{xsim,logs} out/boot
(
  cd build/xsim
  "$bin/xvlog" --sv "$repo/fpga/clock_counters.v" "$repo/fpga/tb_clock_counters.sv"
  "$bin/xelab" -L unisims_ver tb_clock_counters -s s9_test
  "$bin/xsim" s9_test -runall
) >build/logs/xsim.log 2>&1
grep -F 'PASS: independent oscillator counters' build/logs/xsim.log
"$bin/vivado" -mode batch -source fpga/create.tcl \
  -journal build/logs/vivado.jou -log build/logs/vivado.log
