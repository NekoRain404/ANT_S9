# External capture command and memory ownership

Offline development only. This is a separate front end; it does not change the
running NAND/HP32 internal-counter image, DDR driver ABI, or board pinout.

- The control clock owns requests, lane compaction, BRAM reads and AXIS output.
  The 100 MHz sample clock owns ARM, CANCEL, sampling, and BRAM writes. An
  acknowledged request is either ARM, POLL or CLEAR (cancel/release). ARM
  carries a snapshot of the original channel/trigger masks, value, and counts.
- One round trip at a time. A two-flop synchronizer carries each control toggle.
  The sender holds the associated payload, and the receiver registers it only
  after the synchronized toggle arrives. The acknowledgment is launched with a
  snapshot taken *after* the command was applied. Bundle paths must have an
  explicit datapath delay bound in Vivado in **both** directions; do not blanket
  false-path or `set_clock_groups` the two domains. The outgoing tokens clear
  asynchronously through their local reset synchronizers; local release is
  synchronized. An old ACK must not match a new ARM even if a common reset
  starts and ends while the sample oscillator is stopped. Payload registers
  do not need reset because only the new epoch's token releases a payload.
  See the implementation Tcl constraints.
- POLL may return an unsealed state indefinitely (no trigger); a *missing
  round trip* instead sets a sticky mailbox fault. The default 1,024 control
  clocks gives roughly 20.5 us per request at 50 MHz. This detects lack of an
  acknowledgment, not oscillator frequency. After timeout no old response can
  restore service; restart both domains with their common reset. An in-flight
  request might still reach a resumed sample clock before reset, but cannot
  hand a frame back or start any DDR traffic. Neither domain may be reset or
  reconfigured independently. Reset during AXIS transfer also requires the DMA
  reset/abort contract; it is not a way to complete a partial DMA descriptor.
  Resetting only S2MM might leave an old frame pending on AXIS; never reset
  only the DMA and retry, since the new DMA could receive an old frame suffix.
- An accepted CANCEL before EMIT invalidates any pending seal reply. After any
  older round trip completes, CLEAR must be acknowledged before returning to
  IDLE. Multi-bit command edges, or commands issued in the wrong phase, are
  atomically rejected and reported. CANCEL, ARM and extra EMIT during an active
  drain cannot affect sample or AXIS state. Stalled `tvalid` data/keep/last stay
  stable. An emitted frame is not reusable until the last AXIS handshake *and*
  the CLEAR acknowledgment; `drained` is not a DMA completion indication.
- Sealed responses contain first ring address, sample count and profile. No
  control-domain reads before ownership transfer, and no new writes while the
  reader owns the frame. If the clock stops *after* a seal reply, the reader
  can finish emitting the retained frame, but CLEAR still needs an ACK. DMA
  backpressure does not time out in this controller: a stalled AXIS beat may
  only retire by handshake or coordinated reset.

## GP0 interface for the external image only

All registers are 32-bit, with the unchanged AXI GPIO/DMA address ranges. The
counter driver must continue to require its own `0x5344` signature. The
offline transaction entry point `s9_ddr_capture_external` requires `0x5345`
and verifies exact sealed metadata **before** initializing S2MM. It treats `0x43d10000` as read-only and takes no explicit divider.
The host-tested external web backend requires its own `/dev/s9-la-external`
descriptor and ioctl. The kernel device is not registered yet; there is no
external activation path.

| Address | Direction | External meaning |
|---|---|---|
| `0x43d00000` | W | command edge: ARM bit 0, CANCEL bit 1, EMIT bit 2; return to zero between commands |
| `0x43d10000` | R | sealed metadata: profile [1:0], sample count [12:2], zero [31:13] |
| `0x43d20000` | W | pretrigger [31:16], capture length [15:0] |
| `0x43d30000`–`0x43d50000` (64 KiB steps) | W | channel mask, trigger mask, trigger value, in physical lane numbering |
| `0x43d60000` | R | signature `0x5345` [31:16]; low bits below |
| `0x43d70000` | R/W | AXI DMA Lite, S2MM only |

Status [7:0], from bit 0 upward: busy, sealed, emitting, drained, cancelled,
configuration error, command rejected, mailbox timeout. The terminal flags stay
until next accepted ARM or reset; fault requires common reset. Read metadata
only for a sealed frame; cancellation invalidates it. Profiles 0/1/2 correspond
to a packed word of 1/2/4 bytes. Set bits of the channel mask map to consecutive
packed bits in ascending lane order. Rates 200/100/50 MS/s assume a qualified
100 MHz input clock, and are not observed rates. Software must require an exact
profile/count and DMA byte count, plus the DMA's own successful status, not just
`drained`. A timeout or unexpected state must never expose partial data.

## Offline implementation evidence

The external HP32 project routes with Vivado 2025.1. The run is for the
candidate N18 clock and 32 input-only pins, not a qualified release image.

| Check | Result |
|---|---|
| Routed setup/hold (all constrained paths) | +1.614 / +0.012 ns, zero failing endpoints |
| Sample clock domain | 100 MHz, +1.614 / +0.060 ns |
| PS FCLK0 control domain | 50 MHz, +8.591 / +0.012 ns |
| IDDR internal paths | 32 IDDRs in ILOGIC, worst setup/hold from IDDRs +5.548 / +0.468 ns |
| Mailbox | All 157 checked crossings meet the 8 ns datapath-only requirement; worst slack +5.942 ns |
| Route and DRC | Zero routing errors, no DRC errors, critical warnings or REQP-1840 findings |
| XSim ingress-to-DDR | UNISIM IDDR + capture RTL + generated S2MM/HP32 bridge, 12 DMA records with exact lengths/bytes, repeated IOC, guards and injected SLVERR |
| Linux transaction model | Strict `0x5345` signature and profile/count, exact DMA completion, cancellation and sticky error ownership; existing `0x5344` tests also pass |
| Debian kernel build | Exact NAND ARM kernel; separate `s9_la_external.ko` and `s9_la_ddr.ko` call sites verified; external audit module is PCAP-free and not deployed |

Vivado's CDC report shows two synchronized single-bit toggles (CDC-3), one
synchronized reset (CDC-9), and 155 clock-enable bundle warnings (CDC-15).
The latter are the explicitly bounded, held-data protocol above. The BRAM
port enables now use clocked reset signals; the reset regression checks that
neither enable changes midcycle. The request/ACK epoch toggles still clear
asynchronously. The new routed DRC report has no `REQP-1840` findings.
Timing reports 32 missing input delays on the asynchronous probes;
no source-clock phase was invented to hide those. Constrained timing does not
qualify the electrical interface, asynchronous sampling aperture, or board
oscillator duty cycle. Do not generate or load a bitstream before electrical qualification.

- Native Vivado: `hardware/vivado/ant_s9_logic_analyzer_external_hp32/`
  (`timing_implemented.rpt`, `routed_cdc.rpt`, `routed_exceptions.rpt`,
  `routed_drc.rpt`).
- XSA: `hardware/vivado/ant_s9_logic_analyzer_external_hp32.xsa`, verified with
  `../../tests/verify_ddr_xsa.py` from the Vivado directory (`--external --hp-width 32`);
  no embedded bitstream.
- Native Vitis platform/BSP: `software/vitis/workspace-external-hp32-bram-reset/`, with
  `ddr-xsa.sha256` to identify its source XSA. No bare-metal app should run on
  the online Linux board.
- Build and verification logs: repo-root `build/logic-analyzer/external-hp32/`
  (`bram-reset-build.log`, `vitis-bram-reset.log`, `xsim-ddr-s2mm-bram-reset.log`,
  `linux-external-abi-after.log`).
  The reset regression's before/after results are in
  `build/logic-analyzer/external-capture/xsim-bram-reset-{before,after}.log`.

The [offline kernel build](../software/linux/README.md#build-the-external-module-for-offline-audit)
checks the exact NAND build and bit-free XSA without contacting or touching
the board. It does not qualify external inputs or enable them.
