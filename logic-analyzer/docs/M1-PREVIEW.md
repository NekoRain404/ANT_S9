# M1 — Host capture preview and JTAG acceptance

The polled 50 MHz GPIO/FIFO design is the ABI reference, not a high-speed DMA
implementation. Keep normal Debian boot and its DTB unchanged. The preview
is a separate loopback-only Python 3 process; do not add it to the existing
board console or enable hardware access as part of this milestone.

- [x] Regression: FIFO reset and capture completion get a final observation
  at the deadline; a stalled software clock still times out with a poll cap.
- [x] Vitis smoke: start the standalone global timer without a blocking sleep;
  check one-word, all-pretrigger and mixed pre/post windows, including a real
  counter equality check at the reported trigger index.
- [x] JTAG: describe an explicit RAM-only workflow using an XSA-matched ELF and
  bitstream; never run it against a live Debian session.
- [x] Web contract: validate length, pretrigger, integer divider and 32-bit
  channel/trigger fields, report the effective sample rate, return one bounded
  record. The demo backend deterministically creates a record with a trigger
  marker and zeroes disabled bits. No `/dev/mem`, SSH or bitstream loading.
- [x] Browser: show the enabled digital lanes, a trigger marker, zoom/pan, sample
  cursor, and CSV/VCD export from the current record. Label the demo visibly.
- [x] Verify contract with host tests and exercise the page in a local browser.

Real Linux MMIO requires independently verifying the loaded image, exclusively
owning the AXI window, and defining recovery for a trigger that never arrives.
Those requirements are not satisfied by a mock or a standalone ELF build.

The checklist is for local artifacts and browser tests only. The JTAG loader
has been exercised with a fake XSDB target; no real JTAG/UART run is recorded.
The permanent NAND boot setup remains unchanged.

The later on-board Linux counter and browser acceptance (separate from JTAG)
is recorded in [Linux bring-up](LINUX-BRINGUP.md).
