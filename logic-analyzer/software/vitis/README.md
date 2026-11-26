# Vitis 2025.1 standalone smoke project

From the repository root, first generate the implemented **internal-counter**
XSA using the [Vivado instructions](../../hardware/vivado/README.md), then run:

```sh
vitis=/opt/Xilinx/2025.1/Vitis/bin/vitis
"$vitis" -s logic-analyzer/software/vitis/create_workspace.py
"$vitis" -w logic-analyzer/software/vitis/workspace
```

The script generates the `s9_la_test_platform` and `s9_la_smoke` GUI components,
builds `workspace/s9_la_smoke/build/s9_la_smoke.elf`, and records the SHA-256 of
its input XSA. It requires an empty workspace; move an existing workspace aside
before regenerating it, or set `S9_LA_VITIS_WORKSPACE` to another empty directory.

The app runs on Cortex-A9 #0 and polls the AXI GPIO/FIFO capture path. It checks
a one-word masked trigger, 1024 words with 1023 pretrigger samples, and a
32-word record with 13 pretrigger samples and a masked-equality trigger. The
last two cases check a counter delta of two per sample. It prints a banner
before testing the standalone global timer, and polls with a bounded fallback
if the timer stops.

## Optional volatile JTAG smoke test (not run on hardware yet)

**Do not run this while Debian is up or with the board strapped for NAND.**
This test requires the S9 cold-booted in JTAG mode and the only attached
JTAG target board. If the board must remain in NAND mode, stop after preparing
the bundle. None of the commands below erases or writes NAND.

Package and check the matching XSA-derived bitstream, PS initialization script,
and ARM ELF offline:

```sh
bundle=$(python3 logic-analyzer/software/vitis/prepare_jtag.py)
(cd "$bundle" && sha256sum -c SHA256SUMS)
tclsh logic-analyzer/tests/test_jtag_guard.tcl "$bundle"
```

On a cold JTAG boot only, open a UART capture session at 115200 8N1 before
running the loader. It checks the strap mode before any reset, initializes
PS/DDR, configures PL and downloads the app to RAM:

```sh
timeout 120 /opt/Xilinx/2025.1/Vitis/bin/xsdb \
  logic-analyzer/software/vitis/load_jtag.tcl --cold-jtag "$bundle"
```

Confirm this exact line over PS UART (XSDB success alone is not acceptance):

```text
PASS: 1/1024/32 words, trigger placement, full pretrigger and divided counter
```

The design has no external PL capture I/O and does not use the added 100 MHz
oscillators. A successful standalone test only verifies the internal counter
and PS/PL register/FIFO path. It does not validate external signals or Linux
capture. The current permanent NAND-boot setup has not been disrupted.

## Separate DDR platforms (inspection/BSP only)

First generate and audit the [DDR Vivado handoff](../../hardware/vivado/README.md).
Then build and open the native DDR platform/BSP in its own workspace:

```sh
vitis=/opt/Xilinx/2025.1/Vitis/bin/vitis
"$vitis" -s logic-analyzer/software/vitis/create_ddr_workspace.py
"$vitis" -w logic-analyzer/software/vitis/workspace-ddr
# Native platform matching the audited Debian NAND PS:
S9_LA_DDR_VARIANT=hp32 "$vitis" -s logic-analyzer/software/vitis/create_ddr_workspace.py
"$vitis" -w logic-analyzer/software/vitis/workspace-ddr-hp32
# Only after obtaining the offline external XSA from the routed project:
S9_LA_DDR_VARIANT=external-hp32 "$vitis" -s logic-analyzer/software/vitis/create_ddr_workspace.py
"$vitis" -w logic-analyzer/software/vitis/workspace-external-hp32
```

Use `S9_LA_DDR_VITIS_WORKSPACE` to regenerate into another empty workspace.
The internal HP32 platform is `s9_la_ddr_hp32_platform`; the external one is
`s9_la_external_hp32_platform`. These DDR workspaces are for
inspection/BSP only: no DDR bare-metal app, included bitstream or target
launch. Do not run their PS initialization scripts on the Debian board.
