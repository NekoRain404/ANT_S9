#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
external=0
case "${1:-hp64}" in
    hp64) width=64; suffix=;;
    hp32) width=32; suffix=_hp32;;
    external-hp32) width=32; external=1;;
    *) echo "Usage: $0 [hp64|hp32|external-hp32]" >&2; exit 2;;
esac
if ((external)); then
    name=ant_s9_logic_analyzer_external_hp32
else
    name="ant_s9_logic_analyzer_ddr$suffix"
fi
system="$here/../vivado/$name/$name.gen/sources_1/bd/ddr_system"
netlists=("$system/ip/ddr_system_dma_0/ddr_system_dma_0_sim_netlist.v")
sv_opts=()
if [[ $width == 32 ]]; then
    # Use the generated interconnect wrapper itself, not a handwired converter.
    netlists+=("$system/synth/ddr_system.v")
    for primitive in ds pc; do
        name="ddr_system_hp_imp_auto_${primitive}_0"
        netlists+=("$system/ip/$name/${name}_sim_netlist.v")
    done
    sv_opts=(-d S9_HP32)
fi
for netlist in "${netlists[@]}"; do
    if [[ ! -f "$netlist" ]]; then
        echo "Build create_ddr_project.tcl first: missing $netlist" >&2
        exit 1
    fi
done
variant_opts=()
if ((external)); then
    variant_opts=(--external)
    sv_opts+=(-d S9_EXTERNAL)
fi
python3 "$here/../../tests/verify_ddr_xsa.py" --hp-width "$width" "${variant_opts[@]}"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
vivado_bin=${VIVADO_BIN:-/opt/Xilinx/2025.1/Vivado/bin}
"$vivado_bin/xvlog" "${netlists[@]}" "$vivado_bin/../data/verilog/src/glbl.v"
rtl=$here/../rtl
if ((external)); then
    "$vivado_bin/xvlog" "$rtl/"{la_external_inputs,la_external_capture_bd}.v
    sources=("$rtl/"{la_adaptive_sampler,la_sample_mailbox,la_record_pack,la_external_capture}.sv)
else
    sources=("$rtl/"{capture_core,la_record_pack,la_ddr_capture}.sv)
fi
"$vivado_bin/xvlog" -sv "${sv_opts[@]}" "${sources[@]}" "$here/tb_ddr_s2mm.sv"
"$vivado_bin/xelab" tb_ddr_s2mm glbl -L unisims_ver -L unimacro_ver -L secureip -s tb_s2mm
"$vivado_bin/xsim" tb_s2mm -runall | tee result.txt
grep -q "^PASS: S2MM netlist, $width-bit memory" result.txt
! grep -q 'Fatal:' result.txt
