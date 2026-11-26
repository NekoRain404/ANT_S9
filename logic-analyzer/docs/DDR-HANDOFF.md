# Packed records for the next DDR bring-up

The deployed counter and external synthesis-only design are **unchanged**. This
started as an isolated, board-independent prototype for the completed-record path, not
an implementation of high-rate sampling or DMA.

`la_record_pack.sv` consumes one chronological 32-bit word per input handshake.
Select 8, 16 or 32 bits for the whole frame. The caller supplies densely mapped
lanes in the low bits: the packer does not compact arbitrary masks. Modes 0/1/2
mean 8/16/32; the reserved code 3 defensively uses 32 bits and must not be
issued by a future control plane. The first sample latches the mode. The bytes
from each sample are emitted least significant first; earlier samples occupy
the lower byte lanes of each 64-bit output beat. The exact payload is
`sample_count * bytes_per_sample`. `TKEEP` marks final valid bytes, `TLAST`
marks the last beat, and the output is held stable during stalls. Reset drops
all pending data; reset only after quiescing or resetting both endpoints.

```sh
logic-analyzer/hardware/sim/run-record-pack.sh
/opt/Xilinx/2025.1/Vivado/bin/vivado -mode batch \
  -source logic-analyzer/hardware/vivado/scripts/check_record_pack.tcl
```

The XSim test independently constructs expected records across all three
widths, short and full-depth frames, width changes between frames, partial
beats, random backpressure and reset. The optional out-of-context checkpoint
and timing/resource reports are in `build/logic-analyzer/record-pack/`; they
check only the packer's internal 100 MHz register paths, not GPIO timing,
clock-domain crossings, or a DDR interface. The first routed OOC run reported
+4.340 ns internal setup slack at 100 MHz, using 126 LUTs and 144 registers,
with no BRAM. No board programming was performed.

## Integration gates (record packer → board)

1. Keep the working FIFO/Linux variant available. The separate internal DDR
   design below uses HP0 for data and GP0 for control. Its offline handoff
   checks the AXI span, clocks and reset; runtime checks are still required
   for the NAND-loaded PS and PL level shifters before initiating hardware access.
2. The running NAND kernel config has `CONFIG_DMADEVICES` and `CONFIG_CMA`
   disabled. Do not assume the Linux Xilinx DMAengine driver or CMA is
   available. Check the DMA/device coherency and address mask in this kernel.
   Use kernel-owned DMA API allocations and DMA addresses; do not send to a
   hard-coded DDR address or a userspace buffer. The driver must retain its
   ownership until hardware is known idle after success or error. No DTB
   changes or use of `/dev/mem` for DMA control.
3. Repeat the offline checks of `TKEEP`/`TLAST`, byte count, sentinels and
   cancellation on the S9. Measure sustained throughput and stalls rather
   than treating the simulated RAM or nominal link rate as measured DDR speed.
4. Derive adaptive profiles from measured input/DDR performance only. A
   50 MHz stream of one sample per beat cannot acquire 200 MS/s; that target
   requires parallelized sampling (e.g. DDR ingress/deserialization), qualified
   clocks and an electrically reviewed adapter. The packer saves transfer and
   storage bandwidth; it does not increase the rate of a separate sampler
   or shrink its existing BRAM ring.

## Internal DDR prototype

`scripts/create_ddr_project.tcl` under `hardware/vivado/` generates a separate
`ant_s9_logic_analyzer_ddr` project and a handoff **without a bitstream**. The
known-good FIFO design and its XSA/PCAP remain separate. The shared Debian
web service selects a device explicitly; FIFO remains its default.

Path: **32-bit internal counter → 1024×32 BRAM pre/post-trigger ring → sparse
lane compaction → 64-bit AXIS packer → AXI DMA S2MM → PS HP0**. GP0 serves the
AXI GPIO and DMA registers. Only the dedicated PS DDR/FIXED_IO interfaces are
external. All fabric interfaces use the same 50 MHz PS FCLK0. The DMA is direct
register mode, receive only, 32-bit byte address, 16-bit buffer length, 64-bit
stream and memory datapath, 16-beat bursts, no DRE. Use an 8-byte-aligned DMA
address. The assigned HP0 DDR aperture is `[0x00000000, 0x20000000)`, **not**
a reservation or permission to pass arbitrary physical addresses to S2MM.
Neither board oscillator is used. This prototype does not increase capture
window size, enable external ports or validate sustained DDR bandwidth.

### Offline validation, 2026-11-26

```sh
logic-analyzer/hardware/sim/run-ddr-capture.sh
python3 logic-analyzer/tests/verify_ddr_xsa.py
logic-analyzer/hardware/sim/run-ddr-s2mm.sh  # requires generated Vivado IP netlist
```

XSim checks pre-emit cancellation/rearm, capture configuration snapshot,
pretrigger ring wrap, 8/9/16/17/32-lane boundaries, mapping and packet stalls.
The second simulation uses the actual synthesized DMA netlist and a throttled
AXI4 memory model. It checks 11 captures, all short tail byte counts, writes
across a 4 KiB address boundary, `S2MM_LENGTH`, memory sentinels and an injected
`SLVERR` after a drained capture. It does not model the PS, HP protocol
converter or physical DDR. The FIFO capture and packer regressions also pass.

Vivado 2025.1 routes at 50 MHz with +8.980 ns setup and +0.022 ns hold slack,
3,094 slice LUTs, 4,210 registers and 2.5 block RAM tiles. DRC reports no
errors, two LUT equation-term warnings and one unrouted-load warning in the
vendor HP AXI4→AXI3 conversion IP, and two write-first advisories. Logs and
reports are retained in `build/logic-analyzer/ddr/` and the native project.
The separate Vitis workspace exports `s9_la_ddr_platform` and the standalone
AXI DMA BSP for inspection; it does not include a runnable DDR application.

### NAND-compatible HP32 variant

The read-only PS audit on the S9 found `HP0_WRCHAN_CTRL=0xf01`; bit 0 is
set, so HP0 writes use 32 bits. **Never load the original HP64 image on
this NAND PS or write AFI registers to match a bitstream.** HP32 keeps the
64-bit AXIS and S2MM datapath, inserting the Vivado-generated downsizer and
AXI3 bridge before the 32-bit PS HP0. The sampler is still 50 MHz FCLK0,
internal counter only. Vivado 2025.1 routed with +9.072 ns setup and +0.011 ns
hold slack. Open the native HP32 `.xpr` and Vitis workspace listed in the
[Vivado](../hardware/vivado/README.md) and [Vitis](../software/vitis/README.md)
READMEs. The no-bitstream HP32 XSA SHA-256 for this run is
`a1babb5ba8423ec8893005bb3f8786cad098a76af7605914edf3dc7b16144fc8`.

```sh
python3 logic-analyzer/tests/verify_ddr_xsa.py --hp-width 32
logic-analyzer/hardware/sim/run-ddr-s2mm.sh hp32
logic-analyzer/tests/run-ddr-transaction.sh
```

The HP32 XSim target uses both the synthesized DMA and the generated bridge
with a throttled AXI3 RAM model. Twelve frames exercise exact length, all
short byte tails, repeated IOC, a 4 KiB boundary, destination bounds, `SLVERR`,
and no writes before EMIT. This does not model the real PS or DDR.

### Board result, 2026-11-26

A JTAG system reset was observed on this board's UART, followed by FSBL's
NAND bitstream load and Debian login. NAND scanning and systemd took nearly
three minutes; 80–100 second boot windows were too short. Once booted, HP32
was activated once via PCAP in RAM. The driver saw a clean NAND strap,
FCLK0 disabled at 50 MHz, reset clear, level shifters `0xf`, and HP0
`0xf01` before programming. The new image exposed `/dev/s9-la-ddr`.

The ARM smoke reported `S9_LA_DDR_HARDWARE_PASS`: a capture timeout canceled
before DMA, subsequent frames worked, all 1–8-byte frame lengths worked,
11- and 17-lane sparse masks packed into two/four-byte records, and 32 lanes
at 25 and 50 MS/s of internal count data worked at full 1024-sample depth.
The smoke checks the sparse capture's low-order count progression, enabled
mask and trigger; exact arbitrary sparse mappings are also covered by the
offline test suite. The test is not a measurement of streaming bandwidth,
continuous/deep capture, or external acquisition. No boot files, DTB, NAND,
AFI write settings, or external-pin assignments were changed by deployment.

### HP32 browser verification

On the same NAND boot as the smoke, the ARM web service was staged under
`/run` and started on port 8091 using the existing `/dev/s9-la-ddr` descriptor.
No PL reload or board reboot was needed. `/api/info` reported
`fpga-counter-ddr`; the webpage explicitly labeled the signal as the FPGA
internal counter transferred via DDR, not external I/O. Chromium verified
32 lanes at 25 and 50 MS/s, a masked trigger at #13, a 1024-point capture,
zoom and trigger navigation, and per-sample agreement between the API and
both CSV and VCD. A mismatched HTTP origin got 403 and the port-80 landing
page had the same digest before and after deployment.

The HP32 image, device and service are volatile; a normal NAND reboot
restores the factory PL and clears port 8091. For start/stop and FIFO
rollback, see the [Linux web service guide](../software/linux/README.md).
Workstation evidence in `build/logic-analyzer/ddr-hp32/`: `hardware-smoke.log`,
`web-deploy.log`, `web-chromium.log`, `web-board-audit.log`, and `web-hp32.png`.
UART rechecked the original boot ID and confirmed the worker's nonroot UID,
zero effective capabilities, `NoNewPrivs=1`, descriptor 3 targeting the
root-only device, and tmpfs staging. The web check does not qualify external
input or continuous throughput.

The workbench update replaced only the RAM-staged ARM executable and restarted
`s9-la-web.service`. The six static assets served by `:8091` matched the
repository byte for byte. The boot ID, capture device, nonroot privilege
constraints and port-80 landing page were unchanged. The prior binary was
retained under `/run` for rollback during this boot.

Chromium connected directly to the updated board (no workstation proxy).
Real HP32 counter frames passed 32-lane acquisition at 25 and 50 MS/s, a
1024-sample capture, per-sample CSV/VCD checks, A/B interval and sampled duty
measurement, and exact `.s9la` session export and replay with the original
source label. The I²C example passed NACK filtering and waveform navigation,
but uses a synthetic trace, not a wired bus. Neither replay nor the example
issued a capture request. Workstation evidence: `workbench-rollout.log` and
`web-workbench-board-browser.log` in `build/logic-analyzer/logs/`.

### GP0 registers and packed record format

The first seven rows are single-channel AXI GPIO with the data register at
base + `0x0`; each gets 4 KiB. DMA gets 64 KiB and follows AMD PG021. The
addresses are distinct from the existing FIFO variant. Do not probe GP0 to
identify an unknown bitstream: an unmapped or reset PL target can hang the
bus. Validate the exact image and activation sequence first.

| Base | Access from PS | Function |
|---|---|---|
| `0x43D00000` | Write | Command bits: `0` ARM, `1` CANCEL, `2` EMIT |
| `0x43D10000` | Write | Sample divider `[15:0]`; capture period `(divider + 1) × 20 ns` |
| `0x43D20000` | Write | Window: `[31:16]` pretrigger, `[15:0]` sample count |
| `0x43D30000` | Write | Channel selection mask |
| `0x43D40000` | Write | Trigger mask in original 32-bit lane space |
| `0x43D50000` | Write | Trigger comparison value in original lane space |
| `0x43D60000` | Read | Status: `[31:16] = 0x5344`, `[15:7] = 0`, width `[6:5]`, error `4`, cancelled `3`, drained `2`, sealed `1`, busy `0` |
| `0x43D70000` | DMA | AXI DMA direct registers, S2MM only |

* Each command acts on its own rising edge. Write zero between pulses. Pulse
  only one command at a time. ARM latches configuration in idle and clears
  old terminal flags. The sample count is 1–1024, pretrigger strictly less
  than count and channel mask nonzero. Invalid settings set error, stay idle
  and produce no data. Width is final when sealed and is still readable after
  drain until the next ARM/reset.
* Poll for **sealed** (busy stays set). This means the whole capture is in the
  ring, chronological output is staged, and no stream data can leave until
  EMIT. CANCEL before EMIT stops capture or discards a sealed record, sets
  cancelled and returns to idle. Earlier EMIT pulses are not queued. In the
  sealed state, simultaneous CANCEL overrides EMIT.
* In EMIT, ARM and CANCEL are ignored, including while a beat is stalled.
  `drained` is raised only after the final AXIS handshake. It is **not** proof
  of DDR completion. The software owner must also wait for this DMA
  transaction's completion and validated byte count before allowing rearm,
  reconfigure or buffer reuse. Resetting the producer alone during emission
  would strand DMA; the driver must not do it.
* Selected channels are compacted in ascending original lane order. Width
  codes 0/1/2 are 1/2/4 bytes for 1–8/9–16/17–32 selected lanes; unused high
  bits are zero. Samples are chronological and little-endian, with no
  padding between samples. The exact payload is `sample_count × width_bytes`.
  On a short final beat `TKEEP` is contiguous from byte 0; `TLAST` marks
  exactly one final beat. Trigger sample index equals pretrigger setting.

### Debian driver and operational gates

1. Check the actual NAND-loaded PS clocks, reset and HP0/AFI state under
   Debian; PS7 Vivado configuration is not a live Linux initialization step.
   Do not apply `ps7_init.tcl` to the running PS, edit the DTB or write NAND.
   Bind register accesses to an audited, exact image after controlled runtime
   activation. A software polling deadline cannot interrupt a frozen AXI
   transaction. Bring-up needs a proven reboot/recovery path.
2. Use one kernel owner, dedicated device/resources, and the kernel DMA API.
   Configure/check the HP0 noncoherent DMA attributes and address mask against
   the running kernel. Use a small owned, aligned allocation and verify the
   entire DMA bus-address span is in the mapped aperture. No fixed DDR
   buffers, `/dev/mem`, user-provided DMA addresses or userspace mappings.
   Keep dirty-cache ownership and DMA/CPU ordering explicit. Check guard
   bytes before/after the payload, across all short `TKEEP` tails and at
   maximum length. Keep control and PS HP0 access serialized.
3. ARM and wait for sealed before arming S2MM. On trigger timeout issue CANCEL
   and confirm cancelled/idle, with no DMA transaction allocated to that
   capture. For a sealed capture, verify width/count against the snapshot,
   clear stale DMA completion, program an owned destination and program
   capacity last. Only then issue EMIT. On completion, require drained,
   fresh DMA completion/idle with no DMA error, and `S2MM_LENGTH` readback
   equal to the exact payload. Use the appropriate DMA ordering before CPU
   inspection. Do not expose stale bytes to userspace on any failure.
4. Once S2MM is armed, a timeout or signal is **not** a cancellation that
   releases the buffer. Until there is positive proof that writes have
   finished, retain the allocation, stop new requests and do not reload PL
   or free resources on file close. Initially prefer a controlled reboot on
   a wedged channel over an unvalidated DMA reset followed by immediate
   buffer reuse. Test this policy with injected stalls and failure paths
   before permitting board activation.

For the RAM-only activation walkthrough, package, and recovery steps see
[the Linux README](../software/linux/README.md#hp32-ddr-lab-smoke). The driver
locks the FPGA manager and its DevCfg parent for each operation; this is not
a lifetime lock. Do not use another FPGA programmer, run privileged sysfs
unbind/reset commands, or add PL consumers while the module is loaded. The
boot-partition digest identifies the NAND image, not the current PL.

AMD documentation: [PG021 direct mode](https://docs.amd.com/r/en-US/pg021_axi_dma/Direct-Register-Mode-Simple-DMA),
[PG021 length/readback](https://docs.amd.com/r/en-US/pg021_axi_dma/S2MM_LENGTH-S2MM-DMA-Buffer-Length-Register-Offset-58h),
and [UG585 HP interfaces](https://docs.amd.com/r/en-US/ug585-zynq-7000-SoC-TRM/AXI_HP-Interfaces).
