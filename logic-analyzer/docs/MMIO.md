# Capture register contract — initial bounded acquisition

The initial AXI GP0 map is identical for the external and internal-counter
variants. This is a **polled, single-client bring-up ABI**, not a DMA or kernel
driver API. All accesses are 32-bit and aligned. Each GPIO register is at offset
0 of a separate 4 KiB window. Hardware sets the controls as outputs, and status
as input, so no AXI GPIO direction writes are needed.

| Base | Field | Meaning |
|---|---|---|
| `0x43c00000` | `arm[0]` | rising edge starts from idle |
| `0x43c10000` | `divider[15:0]` | one sample per `divider + 1` 50 MHz PL cycles |
| `0x43c20000` | `length[15:0]` | 1–1024 samples including trigger sample |
| `0x43c30000` | `pretrigger[15:0]` | number of earlier samples, strictly less than length |
| `0x43c40000` | `channel_mask` | nonzero, inactive bits stored as zero |
| `0x43c50000` | `trigger_mask` | raw input compare mask, zero triggers after prefill |
| `0x43c60000` | `trigger_value` | masked equality pattern |
| `0x43c70000` | `status` | bit 0 busy, bit 1 packet accepted by FIFO, bit 2 configuration error, bit 3 FIFO AXIS ready |
| `0x43c80000` | RX FIFO | 64 KiB window; one store-and-forward packet at a time |

Program all settings while idle, and hold them stable while busy. `done` is
sticky until the next arm. Status ready is diagnostic only; it does not imply a
complete packet. Each capture produces exactly one RX packet of 32-bit words
in chronological order and a TLAST on the final word. The triggering sample
has zero-based index `pretrigger`. Channel masks do not shrink the FIFO words
or increase sample rate in this milestone.

The FIFO uses AMD AXI4-Stream FIFO v4.3 in AXI4-Lite register mode. The software
checks idle, clears stale RX events and resets RX (ISR at `+0x00`, RDFR at `+0x18`,
key `0xA5`), waits for reset complete, writes configuration, then pulses arm.
After busy clears and the RX complete event appears, read RDFO (`+0x1c`, words)
**before** RLR (`+0x24`, bytes), then read each sample from RDFD (`+0x20`).
See AMD PG080, *Receive Length Register (RLR)* and *Receive Data FIFO Reset
Register (RDFR)*. The IRQ and stream reset output are unused because there is
no interrupt-driven client or external stream source in this milestone.

`software/common/la_mmio.c` implements the sequence through per-platform
read/write/time callbacks; the current executable consumer is the Vitis app.
A timeout while waiting for a physical trigger does not cancel PL acquisition.
In that state reset/reload PL before trying another acquisition. Do not probe
these MMIO addresses on the stock image or when the analyzer PL clock/bridge
may be off. No Linux MMIO backend has been deployed.
