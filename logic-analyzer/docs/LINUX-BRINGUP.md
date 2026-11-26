# Debian internal-counter capture, with the original NAND boot and DTB

## Driver and boot boundary

The existing Debian NAND DTB provides `xlnx,zynq-devcfg-1.0`, `fpga-region`
and the PS FCLK provider, but no analyzer AXI node. Linux 6.18.64 supports
loadable modules and the Zynq FPGA manager, not UIO, firmware loading, or module
unloading. The FPGA manager's sysfs state does **not** identify an image.

The factory NAND `BOOT.bin` loads `bm_btccv_fpga.bit` before Debian. The offline
Bootgen partition listing, the original FSBL boot log, and the matching read-only
`factory-boot` prefix on this board establish that baseline. Only the audited
NAND boot with no competing PL consumers is supported for `--activate`; a prior
out-of-band PL change invalidates this assumption. Existing Ethernet, NAND,
UART and status LEDs are PS peripherals. Do not use the volatile replacement
on a board that is driving attached equipment from the stock PL.

The module enables FCLK0 at the nominal 50 MHz, gives the exact embedded
and hash-checked internal-counter image to PCAP, and checks FCLK and the SLCR
reset / level shifters before touching AXI. No external capture pins, no two
100 MHz board oscillators, no `ps7_init.tcl`, no bare-metal ELF on live Debian,
and no flash/DTB updates. After successful programming and probe it creates
root-only `/dev/s9-la-counter`. A regular NAND reboot discards the module/image
and restores the factory firmware; `rmmod` is not an option.

## Local build and guarded deployment

From the repository root, complete the [Vivado build](../hardware/vivado/README.md)
and `python3 logic-analyzer/tests/verify_xsa.py` first. The deployed image is a
specific reviewed local build; a new implementation may require rotating the
pinned hashes in both `build-counter.sh` and `device/counter.c` after review.
Compile against the exact NAND kernel that is on the board:

```sh
make -C build/src/linux-6.18.64-nand O="$PWD/build/linux-nand" \
  ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- modules
logic-analyzer/software/linux/build-counter.sh
logic-analyzer/software/linux/deploy-counter.py             # UART, read-only preflight
logic-analyzer/software/linux/deploy-counter.py --activate  # volatile PL replacement
```

The deploy script compares the running kernel notes to the local vmlinux,
checks Board/UBIFS/manager state, verifies the factory boot partition through
`/dev/mtd0ro`, and stages a digest-checked bundle on `/run` tmpfs. It never writes
an MTD device, boot file, startup configuration, or DTB. A hard AXI stall
cannot be bounded by a software timeout after a CPU has issued a nonresponding
bus transaction. If this happens, do not retry the kernel module; recover with
a system reset into NAND and inspect the captured boot/probe evidence first.

## Capture ABI

`device/s9_la_uapi.h` uses fixed 32-bit fields (native endian). Open O_RDWR;
a second owner receives `EBUSY`. `S9_LA_CAPTURE` validates the request before
MMIO and copies out metadata and up to 1024 chronological words. The sample
period is `(divider + 1) / clock_hz` seconds. This is internal-counter data,
not external-channel validation. The smoke client checks chronological deltas,
actual trigger position and zero padding, not just the device node's presence.

A successful hardware probe is a precondition for userspace. When an armed
capture times out, the driver blocks subsequent captures until the root-only
`S9_LA_RECOVER` ioctl reloads the same known image and probes it. No proxy or
web service is authorized to provision PL or read raw addresses. Unsupported
or failed hardware must not silently switch to synthetic data.

## Verified on board — November 26, 2026

- The first PCAP image programmed but stalled on AXI. The active-low auxiliary
  reset input had been tied low; it is now tied high and asserted as such by
  the XSA regression. The board was recovered with a JTAG system reset into
  NAND without flash writes. Do not use the superseded image.
- With the corrected PCAP image (`9fcf19876d5d082967d91e138f329c0b42bda807312701e2b7c1f13989be72cd`),
  Debian reported FCLK0 at 50 MHz and the AXI probe succeeded. The Linux smoke
  read 1, 1024 and 32 samples with trigger indexes 0, 1023 and 13 and verified
  counter steps 1/2, ending in `S9_LA_HARDWARE_PASS`.
- The [web service](../software/linux/README.md) uses a nonroot transient systemd
  worker via `OpenFile=`. Chromium acquired 32 logical counter bits at 25 MS/s
  and 50 MS/s, verified every word and the trigger, and downloaded a CSV and VCD
  matching the 32-sample masked capture. A rejected unreachable trigger did not
  stop subsequent capture. The original Ethernet HTTP console reported Debian
  13.8/Linux 6.18.64 with UBIFS root and remained reachable.
- Native Vitis was regenerated from the corrected internal XSA
  (`a5119b3d6972ec56fdb29aa24b8125ef47e7d77a149087ec20745a1a76e68a70`);
  the XSA-matched JTAG bundle passed offline checksum and guard tests only.

Local evidence is in `build/logic-analyzer/linux/counter/`, especially
`activate-corrected.log`, `web-final-deploy.log`, `counter-web-final-browser.log`,
and `board-http-web-active.json`. This does not validate external connectors,
differential inputs, the added 100 MHz clocks, or the target adaptive rates.
