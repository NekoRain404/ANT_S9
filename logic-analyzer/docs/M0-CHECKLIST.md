# M0 — Hardware Feasibility Checklist

1. Map the 36 J1–J9 Bank 34 candidate nets to exact package balls, connector pins,
   existing resistor networks, direction and voltage domain. J1–J9 are confirmed empty
   and available; distinguish this physical access from electrical sign-off.
2. Verify input-only/fail-safe PL behavior and whether each onboard load can remain; keep
   FAN5/FAN6 out of the initial high-speed pin map.
3. Confirm package differential-pair legality and bank I/O rules for each proposed mode.
4. Choose an input adapter/front end for single-ended and differential sources, including
   protection, level/threshold handling, optional termination, and a defined Jx pinout.
5. Assess 100 MHz clock ingress, DDR/ISERDES feasibility, timing margin, and expected
   channel/rate profiles for XC7Z010.
6. Select a PL-to-DDR transfer strategy compatible with the running Linux kernel and
   512 MiB memory map; reserve buffers safely and account for coherency/ownership.
7. Only then freeze channel count and add the first pin-specific Vivado design.

Acceptance is evidence-based: pin audit, RTL simulation, Vivado DRC/timing/utilization,
Vitis JTAG smoke test, Linux DMA test, then physical signal-generator capture. Until
those steps pass, all channel/rate numbers remain targets.
