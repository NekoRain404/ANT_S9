# Architecture and Design Basis

## System split

1. **Input adapter** conditions external signals before they reach Zynq I/O. The
   selected single-ended/differential mode, threshold/termination, protection, and
   allowable voltage/common-mode ranges must be documented per connector. Differential
   pairs count as one logical channel and consume two external signal conductors.
   Do not connect unknown-voltage signals directly to FPGA pins.
2. **PL capture path** samples the enabled input set, applies a trigger/mask, stores
   pre/post-trigger samples, and transfers a completed record to PS DDR through a
   DMA-capable path in the longer-term design. The current bring-up variant uses a
   1024-word BRAM ring and polled AXI FIFO ([MMIO contract](MMIO.md)), not DMA.
   Sampling and capture are hardware-controlled; Linux scheduling is not in the
   timing-critical path.
3. **PS/Linux** configures acquisition, owns completed buffers, serves metadata and
   waveform data to the existing web UI, and allows file export. The UI shows the
   validated channel/rate combinations and rejects unsupported configurations.
4. **Vitis bring-up project** is based on the Vivado XSA and provides a small JTAG/PL
   diagnostic application for register and FIFO smoke tests. The production
   web service remains a Debian/Linux application, built for the running kernel/userspace
   rather than replaced by a bare-metal Vitis app.

## Adaptive acquisition model

The initial target profiles are a planning estimate, not a performance guarantee:

| Enabled logical channels | Target ceiling per channel | Estimated raw payload |
|---:|---:|---:|
| 8 | 200 MS/s | 200 MB/s |
| 16 | 100 MS/s | 200 MB/s |
| 32 | 50 MS/s | 200 MB/s |

The controller will use the measured sustainable payload rate and hardware timing
results to produce the actual configuration table. The table must include capture
memory limits, trigger/pre-trigger overhead, framing, and any mode-specific constraints.
For differential mode, each P/N pair is one logical bit; it does not count as two
sampled channels. Mixed-mode combinations will only be offered if the final adapter
and pin map support them safely.

A 200 MS/s target may require a valid 100 MHz DDR sampling implementation or a faster
clocking solution. The S9's two 100 MHz oscillators are not presumed suitable for every
capture bank: clock ingress, jitter, pin placement, IDELAY/ISERDES resources, and timing
must be checked in Vivado and on hardware before this target is advertised.

The external HP32 implementation uses a 1024-sample, two-bank ring and transfers
sealed frames from the sample clock to the DMA/control clock. XSim exercises the
capture/reader with unrelated phases; the separate UNISIM test checks the IDDR
edge order. See the [CDC and external register contract](EXTERNAL-CDC.md).
Neither test is an electrical sign-off or a sustained-streaming benchmark.

## Data handling

- Capture on the PL side into a bounded pre/post-trigger buffer; no claim of unlimited
  full-rate acquisition.
- Transfer completed/available capture blocks into DDR. The exact AXI/DMA topology is
  selected after the usable PL pins and Linux DMA integration are audited.
- Provide capture metadata (sample rate, channel mask/mode, trigger, sample count and
  timestamp) alongside packed samples.
- Browser delivery is post-capture and rate-limited/decimated for visualization; raw
  captures remain downloadable. Do not attempt to stream the raw peak-rate payload
  continuously over 1 GbE.

## S9-specific safety constraints

- The existing board PL banks are connected to board functions (including hashboard,
  fan, LED and other control/status nets). A package pin being physically present does
  not make it a safe user input. Do not reassign a connected net without a reviewed
  schematic and electrical-risk decision.
- Sheet 6 routes Y2 to K17 and Y3 to N18. The old P19 diagnostic assignment
  disagrees with the drawn connection and is not qualification for Y3. Prefer the
  Bank 34 N18 MRCC candidate for the first external ingress trial, subject to
  continuity and scope checks. See the [pin audit](PIN-AUDIT.md).
- Bank VCCO and I/O standard restrictions apply. A daughterboard/front end must provide
  the required protection, termination, and level conversion; it must not assume FPGA
  pins accept arbitrary 3.3 V, LVDS, RS-422, or other signal levels.
- First release has no DAC. The on-chip XADC remains a separate low-rate monitor.

## Reference projects

- **RedPitaya-4ch-logic** is a useful architectural reference for a Vivado Tcl build,
  AXI/DMA-to-DDR capture, runtime acquisition controls, board-side HTTP/SSE service,
  and browser UI. Its actual target is a Zynq-7020 Red Pitaya analog DAQ with four
  14-bit/125-MSPS ADC channels—not an S9 digital logic analyzer. Its checked-out
  repository currently has no explicit license file, so this project borrows design
  ideas only and does not copy its RTL, C, or browser source.
- **LiteScope** is an architectural reference for trigger/capture, decimation, BRAM,
  and export behavior. Its LiteX/Migen flow is not assumed to drop into the Vivado
  project unchanged.
- **SUMP/OLS** is a reference for legacy logic-analyzer trigger and host-tool concepts;
  its old hardware/performance figures are not treated as S9 promises.

All source included in this project will be newly authored or individually verified
as license-compatible before reuse. `REF/` is local reference material and is not
part of this project's distributable source.

## Native tool projects

The checked-in reproducible flow will keep both GUI-facing environments available:

- Vivado: project creation Tcl, RTL, constraints, block design, XPR, and exportable XSA.
- Vitis: platform/application creation script and project metadata derived from the
  matching XSA, with a small standalone hardware-test app for JTAG bring-up.
- Linux: separate Debian kernel/device-tree/userspace integration for normal service.

A Vitis workspace generated from a different XSA/bitstream is not considered a valid
match. Every release records Vivado/Vitis versions and hashes of the XSA/bitstream.
