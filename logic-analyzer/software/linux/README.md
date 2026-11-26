# Logic analyzer web service

## Debian: real internal-counter mode

The ARMv7 service runs without target Python or Go. It listens on port 8091
for the deploying workstation's source IP only; the port-80 console is
separate. HTTP has no provision, raw-register, or recover endpoint.

| Explicit backend | Existing device | API source |
|---|---|---|
| `ddr` (HP32) | `/dev/s9-la-ddr` | `fpga-counter-ddr` |
| `fifo` (default; rollback) | `/dev/s9-la-counter` | `fpga-counter` |

For an already activated HP32 image that passed the smoke below, run from the
repository root. These commands do not reprogram the FPGA:

```sh
logic-analyzer/software/linux/build-counter-web.sh
logic-analyzer/software/linux/deploy-counter.py --start-web --backend ddr
# Optional: stop the UI to free the exclusive device for the smoke CLI.
logic-analyzer/software/linux/deploy-counter.py --stop-web --backend ddr
```

After a normal NAND reboot, follow [Linux bring-up](../../docs/LINUX-BRINGUP.md)
for the FIFO rollback: `deploy-counter.py --activate` and then
`deploy-counter.py --start-web` with no backend flag. Do not activate FIFO on
an HP32 boot or switch devices by reprogramming PL under the live service.

Open the URL printed by the script. The UI distinguishes the transfer path
and labels both modes as **internal counter, not external input**. Start with
trigger mask `0` (automatic trigger after prefill). Use an odd divisor (e.g.,
`1`) for low-order equality trigger bits. Both backends enforce the same
bounded trigger contract for compatibility with the FIFO, which cannot abort
an armed trigger. A device or backend mismatch never returns a synthetic frame.

The runtime binary and systemd unit are volatile; a NAND reboot removes both
and restores the factory PL image. The systemd worker is nonroot, receives an
exclusive device descriptor matched against the selected root-only node. Use this
plain HTTP endpoint only on a trusted LAN; the source-IP control is not TLS or
user authentication. The host-only demo remains available independently.

## Host: simulated preview

This standalone preview runs on the development host or Debian with Python 3
and no extra packages. It serves **synthetic** waveforms only. It does not load
an FPGA image, access `/dev/mem`, use the existing board-console API, or change
NAND/DTB. The preview is not installed as a board service.

From the repository root:

```sh
python3 logic-analyzer/software/linux/preview.py --demo
```

Open `http://127.0.0.1:8091/` (loopback only; `--port` overrides 8091) and
click **I²C 样例** for a two-wire write/read transaction. This example works
even if `/api/info` is unavailable. The preview's regular capture button still
generates the original configurable synthetic counter-like record.

## Using the workbench

1. Select physical channels and capture, open an existing `.s9la` file, or load
   the I²C example. The header identifies the connected service, independently
   of the waveform's own source badge. A reopened recording is marked **offline
   replay**. The I²C example has a time origin, not a trigger.
2. Zoom around the active cursor, move the full-record navigator or slider, and
   use **定位触发** to recenter an actual capture. Click **游标 A/B** to select
   a cursor, then click the waveform or focus it and use the arrow keys.
   Pulse statistics use the selected channel between A and B: edge counts,
   sampled high-level ratio, and shortest fully observed high/low pulses.
   Sample timing limits resolution; a nominal timebase is not calibrated.
3. In **I²C 协议分析**, map two captured lanes to SCL/SDA and click **解码**.
   This decoder recognizes 7-bit addressing, START/repeated START/STOP,
   R/W, bytes, and ACK/NACK, with a timeline track and a filterable event list.
   Click an event to zoom in and bracket its sampled span with A/B. The ruler
   stays visible while scrolling through channels, and **仅看 SCL/SDA** isolates
   the decoder inputs when they are far apart. The decoder
   needs a captured START and completed SCL pulses. Ambiguous simultaneous
   transitions, incomplete bytes, and extra clocks after NACK raise warnings. This is post-capture
   analysis, not a protocol trigger, 10-bit decoder, or electrical verifier.
4. Set channel aliases in **通道别名**. Live aliases are stored in this browser.
   **保存会话** saves the raw capture, original source, A/B, view, aliases,
   measurement lane, decoder mapping and channel isolation state. **打开会话** reads the versioned,
   bounded JSON locally; it never uploads to the board or starts a capture.
   The file preserves the user-supplied origin label, not proof of provenance.

CSV and VCD retain physical `D<n>` lane IDs and the original source. CSV is
trigger-relative for normal captures and VCD starts at the first sample, with
a one-sample `trigger` signal. The synthetic I²C trace exports without a
trigger event. Exports from imported sessions are marked `replay` (CSV
`record_mode` and VCD comment), and the external timebase remains nominal.

I²C framing reference: [NXP UM10204](https://www.nxp.com/docs/en/user-guide/UM10204.pdf),
sections 3.1.3–3.1.6. See the repository acknowledgements for UI references.

## Capture contract

`POST /api/capture` takes one `application/json` object with these integer fields:

| Field | Values |
|---|---|
| `length` | 1–1024 samples |
| `pretrigger` | 0 to length − 1 samples |
| `divider` | 0–65535; corresponds to the UI divisor minus one |
| `channel_mask` | Nonzero unsigned 32-bit enabled-lane mask |
| `trigger_mask` | Unsigned 32-bit pattern mask; select only enabled channels. Zero uses automatic trigger after prefill. |
| `trigger_value` | Unsigned 32-bit pattern value; set only bits selected by the trigger mask |

Success returns the source from the table above (or `demo` in the preview),
the validated `config`, `period_ns`,
`trigger_index` and chronological `words` (unsigned 32-bit samples). Disabled
channel bits are zero. A nonzero trigger mask matches at the trigger index;
the preview constructs its own signal, while the board reads an actual FPGA counter.
The nominal timebase is `20 * (divider + 1)` ns. The 8/16/32 presets select
channels only; they do not imply channel-dependent real sampling rates.

```sh
python3 logic-analyzer/tests/test_preview.py
node logic-analyzer/tests/test_waveform.mjs
node logic-analyzer/tests/test_analysis.mjs
(cd logic-analyzer/software/linux && go test -race ./...)
# Optional: with Playwright and Chromium installed (can set PLAYWRIGHT_MODULE).
node logic-analyzer/tests/test_browser.mjs
node logic-analyzer/tests/test_workbench.mjs
node logic-analyzer/tests/test_external_browser.mjs
# With the updated workbench already running on HP32 (omit S9_LA_SOURCE for FIFO):
S9_LA_SOURCE=fpga-counter-ddr node logic-analyzer/tests/test_counter_browser.mjs
```

The browser uses `GET /api/info` to choose its explicit source label and checks
that capture frames report the same source. Scripts can send capture requests
with the exact board URL as the `Origin` header. The 8/16/32 buttons currently
select displayed counter bits; they do not change the hardware clock.

## External capture contract (offline only)

`--backend external` accepts only a systemd `OpenFile` descriptor named
`capture-external` for `/dev/s9-la-external`. Its distinct ioctl is
`S9_LA_CAPTURE_EXTERNAL` (`0xd0304c42`); it cannot fall back to FIFO or the
internal counter. The external kernel profile now builds against the exact
NAND kernel, but **this artifact cannot activate an FPGA image or create a
capture device**. Do not use this backend on the board until it is qualified.

The API source is `fpga-external-ddr`. `divider` must be zero; profile is
selected by enabled channel count, not the highest lane number. For 1–8,
9–16, or 17–32 enabled lanes, the nominal period is respectively 5, 10,
or 20 ns (`GET /api/info`: `sample_periods_ns` in that order and
`timing: "nominal"`). The period assumes a qualified 100 MHz oscillator
and does not measure the DDR half-cycle spacing or real input timing.
CSV adds a `timebase` column and VCD adds a nominal-timebase comment. A
confirmed pre-DMA cancellation returns a retryable HTTP 504; a hardware
fault exposes no frame and still requires operator recovery.

`node logic-analyzer/tests/test_external_browser.mjs` exercises this UI
using a local fake data source, not a board.

### Build the external module for offline audit

```sh
logic-analyzer/software/linux/build-external-audit.sh
(cd build/logic-analyzer/linux/external-hp32-audit && sha256sum -c SHA256SUMS)
```

This requires the board's prepared `build/src/linux-6.18.64-nand` and
`build/linux-nand` trees; the vmlinux notes, `Module.symvers` and vermagic are
checked against that kernel build, not just its release string. It verifies
the bit-free external HP32 XSA, compiles `s9_la_external.ko` with `W=1`, and
checks ARM ELF metadata, the external-only transaction call site and zero
embedded PCAP bytes. It produces no deployment bundle and has no firmware
input. With `replace_factory=0` the profile would only audit PS state;
`replace_factory=1` is rejected before register mapping or resource
reservation. Keep the module off the running board: the NAND kernel cannot
unload it, and no live capture result can come from this artifact.

The internal `s9_la_ddr.ko` remains independently built by `build-ddr.sh`.
The two profiles share the HP32 DMA owner and mutually exclusive register
resources, but expect distinct reset signatures (`0x53440000` or
`0x53450000`) and ioctl numbers. An external capture must not turn the
observed 50 MHz FCLK0 into its supposed sample rate. The profile-specific
transaction returns the selected **nominal** 200/100/50 MS/s instead.

See [electrical checks](../../docs/PIN-AUDIT.md) before external activation.
Audit build and regression logs are kept in `build/logic-analyzer/logs/`
(`external-hp32-audit-build.log`, `internal-hp32-cross-build.log`, and
`external-hp32-linux-regression.log`).

## HP32 DDR lab smoke

This procedure briefly replaces the factory PL in RAM on the known S9 and
runs an **internal counter** smoke over HP0, not an external capture. The
kernel module owns the noncoherent DMA allocation and GPIO/DMA register
regions. It checks the pinned PCAP payload, the NAND strap, idle FCLK0, reset,
level shifters, and 32-bit AFI write mode. Do not use a 64-bit HP0 project or
change the active PS configuration. No DTB, NAND, or boot files are modified.

1. Cross-build the audited bundle with `logic-analyzer/software/linux/build-ddr.sh`.
   The package is in `build/logic-analyzer/linux/ddr-hp32/package/`. Review
   the build and record the SHA-256 of `SHA256SUMS` separately. Do not derive
   approval from a bundle supplied by another host.
2. Keep UART and an independent, local XSDB/hw_server route available. Ensure
   nobody else is using JTAG, modifying PL, or using the FPGA manager. Reboot
   normally from NAND; this clears the FIFO/DDR modules and port-8091 service.
   Watch the NAND boot to the login prompt; NAND/UBIFS scanning and systemd
   can take several minutes. Do not load the audit-only module
   on this boot (the kernel cannot unload modules).
3. Run `logic-analyzer/software/linux/deploy-ddr.py` (inventory only). Verify
   the new boot ID differs from the previous boot, then run
   `logic-analyzer/software/linux/deploy-ddr.py --activate-boot OBSERVED_BOOT_ID --approved-manifest RECORDED_SHA256`.
   This requires the audited kernel, factory boot prefix, matching recent
   boot ID, no detected competing PL owners, and one running JTAG target.
   These are controlled-lab gates, not proof of lifetime exclusive ownership.
4. Require `/dev/s9-la-ddr` and `S9_LA_DDR_HARDWARE_PASS`. Successful `insmod`
   is insufficient: if the driver cannot establish a safe device after PCAP
   it keeps resources pinned and performs no retries. A wedged AXI read can
   prevent Linux or UART from responding, regardless of software timeouts.
5. On error use a normal NAND reboot if responsive. If hung, use the verified
   local XSDB connection on port 3121; confirm the single board, then
   `targets -set -filter {name == "APU"}` and `rst -system`. Observe NAND boot on
   UART; do not use an installer or PS init script for recovery. To restore
   the FIFO webpage after the reboot, run `deploy-counter.py --activate` then
   `deploy-counter.py --start-web`. Do not retry DDR on the same boot.

Host-only guard tests: `python3 logic-analyzer/tests/test_deploy_ddr.py`.
