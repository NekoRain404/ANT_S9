# ANT S9 Logic Analyzer

A Linux-hosted, FPGA-accelerated logic analyzer for the Antminer S9 control board
(XC7Z010-1CLG400, 512 MiB DDR). This is a new instrument project alongside the
existing Debian board-support project; the board's normal NAND/Linux boot remains
unchanged unless the operator explicitly enables the analyzer PL image.

## Goals

- Configurable digital inputs supporting single-ended and differential signaling
  through an electrically appropriate input front end.
- Adaptive acquisition: fewer enabled logical channels permit a higher sample rate;
  opening more channels lowers the rate to stay within the validated PL-to-DDR data
  budget.
- Initial engineering targets (not yet measured): 8 channels at up to 200 MS/s,
  16 at up to 100 MS/s, or 32 at up to 50 MS/s. These profiles share an estimated
  raw payload ceiling of 1.6 Gbit/s (200 MB/s before framing/metadata). The actual
  channel count and rates depend on safe S9 connector/pin availability, the input
  front end, implementation timing, and measured DMA/DDR throughput.
- FPGA trigger and capture, transfer to DDR, then Linux-controlled waveform viewing
  and download over the existing Ethernet/web service. No continuous full-rate
  Ethernet streaming is assumed.
- No DAC in the first version. The Zynq XADC is a separate low-rate monitor,
  not the analyzer's high-speed analog acquisition path. On the NAND Debian
  board, the existing Linux IIO driver read internal temperature and VCCINT
  with no DTB change. External analog input has not been qualified.

## Project layout

- `hardware/vivado/`: reproducible Vivado project creation scripts, native `.xpr`,
  block design/IP configuration, and a generated XSA for GUI inspection and handoff.
- `hardware/rtl/`: analyzer RTL and simulation testbenches.
- `software/vitis/`: Vitis platform/application creation scripts and native project
  metadata for standalone JTAG/PL bring-up tests, using the Vivado-exported XSA.
- `software/linux/`: Linux driver/API integration and the Debian web application.
- `docs/`: architecture, electrical constraints, and validation records.
- `tests/`: host-side checks and scripted simulation/build acceptance tests.

Generated Vivado/Vitis projects are retained for GUI use; scripts and source files
remain the reproducible source of truth. Build outputs and bitstreams are not
silently installed to NAND. PL activation remains an explicit boot/runtime action.

## Web analysis workbench

The browser UI has A/B time and pulse measurements, a full-record navigator,
I²C annotations and searchable event-to-waveform navigation, channel aliases,
and portable `.s9la` sessions. No board connection is needed for the built-in
synthetic I²C example or for session replay:

```sh
python3 logic-analyzer/software/linux/preview.py --demo --port 8092
```

Open `http://127.0.0.1:8092/` and click **I²C 样例**. See the
[workbench guide](software/linux/README.md#using-the-workbench).

The development board currently serves the same workbench at
`http://192.168.1.95:8091/`. Direct Chromium tests verified live internal
DDR counter capture, A/B measurements, per-sample CSV/VCD exports and
lossless `.s9la` replay. The I²C example is synthetic; it does not exercise
external pins. Port 8091 is a RAM-only deployment and does not survive a
normal NAND reboot; the independent port-80 console is unchanged.

## Current milestone: real internal-counter capture over Debian and HTTP

The original FIFO path has two Vivado variants: a synthesis-only 32-input design with no pin assignments,
and a separate, implemented internal-counter design with no external PL capture I/O.
Both use a 1024 × 32-bit pre/post-trigger BRAM ring and a polled AXI FIFO. Neither
alters the board's NAND boot or DTB. The regular external input path is not ready
for a bitstream or physical probes.

- [Vivado project and build](hardware/vivado/README.md)
- [Vitis standalone smoke app and build](software/vitis/README.md)
- [Debian web service and host preview](software/linux/README.md)
- [Register map and packet contract](docs/MMIO.md)
- [Architecture and references](docs/ARCHITECTURE.md)
- [Electrical audit](docs/PIN-AUDIT.md)
- [Packed records and DDR integration gates](docs/DDR-HANDOFF.md)
- [Linux driver, board verification and recovery](docs/LINUX-BRINGUP.md)

Host verification (from the repository root):

```sh
logic-analyzer/hardware/sim/run.sh
logic-analyzer/hardware/sim/run-record-pack.sh
logic-analyzer/hardware/sim/run-ddr-capture.sh
# After building the separate DDR Vivado project:
# logic-analyzer/hardware/sim/run-ddr-s2mm.sh
mkdir -p build/logic-analyzer
cc -std=c11 -Wall -Wextra -Werror -Ilogic-analyzer/software/common \
  logic-analyzer/tests/test_mmio.c logic-analyzer/software/common/la_mmio.c \
  -o build/logic-analyzer/test_mmio
build/logic-analyzer/test_mmio
python3 logic-analyzer/tests/verify_xsa.py
python3 logic-analyzer/tests/test_preview.py
node logic-analyzer/tests/test_waveform.mjs
```

On the S9, Linux and Chromium have verified HP32 DDR transfer of real 32-bit
FPGA-counter records, including a masked trigger and 1024 samples at the
50 MS/s internal timebase.
The LAN service at `http://192.168.1.95:8091/` lets the development workstation
inspect the record and export CSV or VCD. It is **not external GPIO acquisition**
and is not installed at boot. The original web console on port 80 and the NAND
boot/DTB are unchanged. Standalone JTAG was packaged but not run on the board.
The separate DDR prototype adds capture sealing/cancellation, sparse packing,
and a Debian DMA owner. Its 64-bit S2MM datapath is adapted to the board’s
32-bit HP0 in the HP32 Vivado project. See [DDR handoff](docs/DDR-HANDOFF.md)
for the successful RAM-only board smoke. The DDR path is verified for the
internal-counter browser workflow and FIFO remains a rollback after normal
NAND boot. The [external Debian audit module](software/linux/README.md#build-the-external-module-for-offline-audit)
builds against the exact NAND kernel but contains no FPGA image. External
input electrical sign-off and adaptive-rate measurements remain separate from
internal-counter bring-up; see the [first-board evidence matrix](docs/PIN-AUDIT.md#evidence-required-to-qualify-the-first-board).
