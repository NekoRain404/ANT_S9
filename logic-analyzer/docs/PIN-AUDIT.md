# S9 PL Pin Audit — Connector Access Confirmed, Electrical Review Pending

Source: `S9_SCH.pdf`, especially sheet 6 (Zynq-7010 PL Bank 34/35), sheet 13
(J1–J9 hashboard connectors), and sheet 14 (fan headers). The user confirms that
J1–J9 and FAN5/FAN6 are currently unpopulated and may be repurposed for this project.
This confirms physical connector availability; it does **not** by itself approve an
input voltage, I/O standard, or sample-rate claim.

## J1–J9 candidate capture wiring

Each J1–J9 connector exposes four Bank 34 PL nets (36 candidate single-ended
positions). The schematic calls them PLUG, RST, TXD and RXD. With the external
hashboard absent, these are the primary first-pass I/O candidates. J2 is the
exception to the two-P/N-pair layout; see below. Do not assume that a package
P/N pair can accept a raw LVDS signal at the board's VCCO. Use a qualified
external receiver/translator for a differential probe, or validate both the
receiver output and an explicitly selected FPGA I/O standard before consuming
an FPGA P/N pair directly.

| Connector | First P/N pair (balls) | Second P/N pair (balls) | Connector signals |
|---|---|---|---|
| J1 | IO_L1P T11 / IO_L1N T10 | IO_L2P T12 / IO_L2N U12 | PLUG1 / RST1; TXD1 / RXD1 |
| J2 | IO_0 R19 / IO_L3N V13 (**not** a pair) | IO_L4P V12 / IO_L4N W13 | PLUG2 / RST2; TXD2 / RXD2 |
| J3 | IO_L5P T14 / IO_L5N T15 | IO_L6P P14 / IO_L6N R14 | PLUG3 / RST3; TXD3 / RXD3 |
| J4 | IO_L7P Y16 / IO_L7N Y17 | IO_L8P W14 / IO_L8N Y14 | PLUG4 / RST4; TXD4 / RXD4 |
| J5 | IO_L9P T16 / IO_L9N U17 | IO_L10P V15 / IO_L10N W15 | PLUG5 / RST5; TXD5 / RXD5 |
| J6 | IO_L11P U14 / IO_L11N U15 | IO_L12P U18 / IO_L12N U19 | PLUG6 / RST6; TXD6 / RXD6 |
| J7 | IO_L15P T20 / IO_L15N U20 | IO_L16P V20 / IO_L16N W20 | PLUG7 / RST7; TXD7 / RXD7 |
| J8 | IO_L17P Y18 / IO_L17N Y19 | IO_L18P V16 / IO_L18N W16 | PLUG8 / RST8; TXD8 / RXD8 |
| J9 | IO_L19P R16 / IO_L19N R17 | IO_L20P T17 / IO_L20N R18 | PLUG9 / RST9; TXD9 / RXD9 |

All are Bank 34. The schematic ties Bank 34 VCCO to 3.3 V. The connector nets are
also labeled as hashboard control/data signals, so the FPGA pins may have been used
as outputs or bidirectional controls in the original design. The external hashboards
being absent removes those external loads, but does not remove any onboard resistor
networks or make it safe to drive these nets before the PL is configured. First use
must be input-only, with safe default/Hi-Z behavior and a reviewed adapter. The ball names in the table were cross-checked against sheet 6 and a Vivado 2025.1
query of the selected `xc7z010clg400-1` part database; they still need a board-level
connector continuity/layout cross-check before committing production pin constraints.

Sheets 6 and 13 were rechecked from the drawn wires, not extracted text order.
J2 pins 5/15/11/12 carry PLUG/RST/TXD/RXD, like the other headers. **J2 PLUG2
is on R19 (`IO_0_34`), not U13.** U13 is a separate, biased `PUDC_B` net and
must not be treated as a header signal. J2 consequently has only one complete
package P/N pair (V12/W13). All four lane positions may still be candidates
for single-ended logic. For a clean first 32-lane planning map, use J1 and
J3–J9 and leave J2 unused. Header grounds are pins 1/2/9/10/13/14, V3P3 is
pin 16, and EN/SCL/SDA and the A0–A2 straps are not capture inputs. Verify
physical pin 1 and ground continuity before connecting an adapter.

## Oscillator routing correction

| Source on sheet 6 | Series link | Schematic U1 ball | Vivado 2025.1 package function |
|---|---|---|---|
| Y2, `BANK35_L12P_MRCC_100M` | R49 | K17 | `IO_L12P_T1_MRCC_35` |
| Y3, `BANK34_L13P_MRCC_100M` | R51 | **N18** | `IO_L13P_T2_MRCC_34` |

The jog of the Y3 schematic wire terminates at N18; the next row P19
(`IO_L13N_T2_MRCC_34`) is drawn unconnected. Some legacy `fpga/` diagnostic
artifacts assign Y3 to P19 and override `CLOCK_DEDICATED_ROUTE`. Their
`PLCK-12` report and counter are not evidence for Y3 on this board. Do not
use that override for the sampler. The schematic's NC/DNP callouts cover
not only Y2/Y3 but their series links and enable/decoupling parts. Confirm
Y3 power/enable, R51 continuity and the waveform (frequency, amplitude,
duty cycle and jitter) at the FPGA side; verify Y2 similarly if used.
The corrected pin is a **schematic and package-database conclusion**, not a
measurement or proof of this physical PCB revision.

### Offline 32-lane ingress feasibility

```sh
/opt/Xilinx/2025.1/Vivado/bin/vivado -mode batch \
  -source logic-analyzer/hardware/vivado/scripts/check_external_ingress.tcl
```

The separate probe routed N18 → IBUF → BUFG to 32 Bank 34 IDDRs and 64
fabric sink registers for J1/J3–J9. It used a 10 ns clock constraint, with
no clock-route waiver and no clock placement DRC. The internal IDDR-to-fabric
paths reported +8.490 ns setup and +0.383 ns hold worst slack. The only DRC
was the expected warning that this isolated probe does not include a PS7
block. Reports are in `build/logic-analyzer/clock-audit/ingress/`.

The probe has no input-delay model, trigger, PS/DMA, bitstream, or board
operation. It does **not** establish a 200 MS/s external acquisition rate,
CLK duty-cycle quality, or electrical acceptance. The next RTL stage must
preserve rise/fall sample order and trigger indices before crossing to the
50 MHz AXI domain; its real capture storage and timebase must be tested in
all profiles. The adapter and the connected board still require separate
signed-off electrical checks before any external capture image is loaded.

## FAN5/FAN6

FAN5/FAN6 provide fan speed and shared PWM nets on Bank 35, not dedicated analyzer
connectors. The schematic shows fan tach/PWM conditioning (including pull-ups, diode
clamps, 4.7 kΩ and 0.1 μF networks) and shared control functions. They are **not**
selected for high-speed capture in the first revision. They may be reconsidered only
for low-speed monitoring or after the board-level network is isolated and reviewed.

## Electrical and timing constraints

- Both Bank 34 and Bank 35 VCCO pins are tied to V3P3. This does not mean that arbitrary
  external 3.3 V signals, LVDS, RS-422, or other differential standards are safe. The
  exact FPGA I/O standard, common-mode range, input voltage limits, termination, and
  power-off behavior must be checked against the device data sheet and adapter design.
  AMD UG471 lists `LVDS_25` among 7-Series HR-bank standards requiring 2.5 V VCCO, so
  do not apply raw LVDS to these 3.3 V banks; prefer an external differential receiver
  that presents safe 3.3 V single-ended/complementary logic.
- Treat a differential channel as a signal pair through a suitable receiver/translator
  unless direct SelectIO compatibility is explicitly proven. Preserve P/N pairing and
  do not invent cross-pair combinations.
- J1–J9 are the preferred connector set because they are confirmed empty. FAN5/FAN6
  stay excluded from the high-speed pin map for now. Other NC balls are not needed to
  reach the initial 32-channel logical target and are not assigned.
- The two 100 MHz oscillators are not presumed to be valid sampling clocks for these
  pins. Clock ingress, jitter, IDELAY/ISERDES capability, timing closure, and actual
  board behavior remain to be measured.

## Before freezing the XDC / adapter

1. Cross-check the ball/net table above against PCB layout or continuity for all 36
   signals; the schematic plus Vivado 2025.1 package database mapping is now recorded.
2. Check the connector pin numbering, ground returns, VCC pins, EN/MIO control pins,
   any fitted pull-ups/series resistors, and the unpowered behavior of the adapter.
3. Define the safe input-only startup states; verify no output drive occurs during
   configuration, Linux startup, or bitstream removal.
4. Select and document single-ended and differential front-end electrical limits,
   protection, termination, threshold, and connector pin assignment.
5. Run Vivado I/O planning/DRC and timing analysis on the exact pin/bank assignments.

Until these checks pass, J1–J9 are approved as **available physical access points**,
not as a fully signed-off electrical interface or validated performance specification.

### Evidence required to qualify the first board

Keep the external adapter disconnected/Hi-Z during factory boot and until
input-only behavior is verified. Record the PCB revision, fitted oscillator,
adapter hardware revision, measurement setup and scope traces alongside the
exact XSA/bitstream hashes. A running clock counter can establish clock
presence but cannot show input swing, duty cycle, or jitter.

| Step | Evidence before advancing |
|---|---|
| Unpowered connector check | Physical pin 1, ground, lane-to-ball mapping for J1/J3–J9, and fitted series/pull components agree with the table. |
| Clock and bank rails | Readings from VCCO and the FPGA side of R51; observed Y3/N18 amplitude, frequency, high/low time and jitter compared against the selected device/oscillator limits. Do not substitute the earlier P19 test. |
| Front end | Verify high-Z startup/power-off and legal voltage at the FPGA inputs. Measure each required single-ended path and the receiver output for each differential mode. No direct raw differential wiring to the S9. |
| First PL activation | Review and hash-pin the exact RAM-only image after electrical acceptance; check the expected `0x5345` cold state and halted S2MM and use a recovery-capable maintenance window. No NAND/DTB change. |
| External captures | Use a known external pattern with one distinguishable lane toggle at a time and an independently measured timing reference. Exercise 8/16/32 enabled channels, including D31 and noncontiguous masks; compare actual words, trigger position, sample period and CSV/VCD against the reference. |
| Trigger and web acceptance | A never-matching trigger must cancel cleanly before DMA, then an automatic or matching trigger must succeed. Verify repeat acquisitions and `.s9la`/CSV/VCD through the board-served workbench; I²C requires a separate real wired-bus test. |

At the nominal 200 MS/s profile, assess the two half-cycles separately: DDR
samples both clock edges, so mean sample spacing alone cannot establish uniform
5 ns intervals. Until measured, keep the UI and exports marked nominal.

### Checking an R51 oscilloscope export

Use one continuous acquisition with a suitable probe, adequate analog bandwidth
and real-time sample density. Export raw samples (not the screen, averaged or
peak-detect trace, or segmented records combined together) with exactly two
columns and the header `time_s,voltage_v`. Keep the original instrument export
and record the instrument/probe, attenuation, bandwidth, acquisition settings,
probe point and ground, PCB revision, fitted Y3 part and VCCO measurement.
Use the FPGA-side pad of R51, referenced to board ground, not the old P19 route.

From the repository root, compare the record with board-specific, reviewed limits:

```sh
python3 logic-analyzer/tools/check-clock-trace.py r51-raw.csv r51-limits.json > r51-report.json
```

`r51-limits.json` is a JSON object with all these keys; there are no default
thresholds or assumed oscillator characteristics:

| Keys | Meaning |
|---|---|
| `min_voltage_v`, `max_voltage_v` | Allowed observed extrema, including overshoot and undershoot. |
| `vil_max_v`, `switching_v`, `vih_min_v` | Logic-low/high plateau bounds and the intermediate voltage used to interpolate crossing times. |
| `period_min_ns`, `period_max_ns` | Limits checked independently for both rising-to-rising and falling-to-falling intervals. |
| `half_cycle_min_ns`, `half_cycle_max_ns` | Limits applied independently to each observed high and low half-cycle. |
| `max_period_pk_pk_ns` | Maximum observed max-minus-min spread per edge polarity; this is finite-record period jitter, not integrated phase jitter. |
| `max_sample_gap_ns`, `min_cycles_per_polarity` | Maximum adjacent acquisition sample spacing (at most a quarter of the allowed minimum half-cycle) and minimum number of complete periods of each polarity. |

Use limits appropriate to the fitted oscillator, FPGA clock input and intended
5 ns DDR timebase, with measurement uncertainty accounted for. The report
binds the exact input and limits files by SHA-256. Exit `0` means this trace
is inside the supplied limits, `1` means the trace did not meet them, and `2`
means the input is invalid or undersampled. Reports ignore the first and last
partial half-cycle and check each complete half-cycle for at least two
consecutive samples on the qualified side of VIL or VIH. The analyzer cannot
see transients between scope samples or authenticate where data was acquired.
A passing report is one item of bench evidence; it **does not** replace rail,
connector, front-end, or physical input timing checks and never authorizes PL
activation by itself.
