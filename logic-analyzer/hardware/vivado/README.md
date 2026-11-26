# Vivado 2025.1

Target part: `xc7z010clg400-1`. Run from the ANT_S9 repository root:

```sh
vivado=/opt/Xilinx/2025.1/Vivado/bin/vivado
"$vivado" -mode batch -source logic-analyzer/hardware/vivado/scripts/create_project.tcl
S9_LA_INTERNAL_TEST=1 "$vivado" -mode batch -source logic-analyzer/hardware/vivado/scripts/create_project.tcl
python3 logic-analyzer/tests/verify_xsa.py
"$vivado" -mode batch -source logic-analyzer/hardware/vivado/scripts/create_ddr_project.tcl
python3 logic-analyzer/tests/verify_ddr_xsa.py
"$vivado" -mode batch -source logic-analyzer/hardware/vivado/scripts/create_ddr_project.tcl -tclargs hp32
python3 logic-analyzer/tests/verify_ddr_xsa.py --hp-width 32
# Offline external-input implementation, never builds a bitstream:
"$vivado" -mode batch -source logic-analyzer/hardware/vivado/scripts/create_ddr_project.tcl -tclargs external-hp32
python3 logic-analyzer/tests/verify_ddr_xsa.py --external --hp-width 32
```

| Variant | Native GUI project (under this directory) | Handoff |
|---|---|---|
| External FIFO sketch | `ant_s9_logic_analyzer/ant_s9_logic_analyzer.xpr` | `ant_s9_logic_analyzer.xsa`, synthesis only, **no bitstream** |
| Internal counter | `ant_s9_logic_analyzer_test/ant_s9_logic_analyzer_test.xpr` | `ant_s9_logic_analyzer_test.xsa`, includes an implemented bitstream |
| Internal DDR HP64 (offline only) | `ant_s9_logic_analyzer_ddr/ant_s9_logic_analyzer_ddr.xpr` | `ant_s9_logic_analyzer_ddr.xsa`, routed handoff, **no bitstream** |
| Internal DDR HP32 (NAND PS width) | `ant_s9_logic_analyzer_ddr_hp32/ant_s9_logic_analyzer_ddr_hp32.xpr` | `ant_s9_logic_analyzer_ddr_hp32.xsa`, routed handoff, **no bitstream** |
| External DDR HP32 (offline only) | `ant_s9_logic_analyzer_external_hp32/ant_s9_logic_analyzer_external_hp32.xpr` | `ant_s9_logic_analyzer_external_hp32.xsa`, exported only after routed checks, **no bitstream** |

Use only the HP32 variant for the audited Debian NAND PS configuration.
See [DDR validation and activation gates](../../docs/DDR-HANDOFF.md).

The script recreates the generated projects. To keep any GUI edits, export them back
into the sources/Tcl before regenerating. The internal variant has **no external
PL capture pins**. It uses the existing 50 MHz PS FCLK0 and a 32-bit incrementing
counter, not the two added 100 MHz board oscillators. It supports standalone JTAG packaging and explicit volatile Debian
[internal-counter capture](../../docs/LINUX-BRINGUP.md). It is not an external
measurement or a Debian boot PL image.
None of these commands connects to the board or changes NAND, boot files, or the DTB.

The external FIFO sketch deliberately has no package-pin or voltage assignments.
The separate external DDR prototype adds the candidate input-only N18/32-lane
pinout and the 100 MHz sample domain. Its control/metadata interface is **not**
the counter ABI. A routed netlist or XSA is not permission to generate/program
an external bitstream. See the [pin audit](../../docs/PIN-AUDIT.md) and the
[external CDC/ABI contract](../../docs/EXTERNAL-CDC.md).
