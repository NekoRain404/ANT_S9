# S9 Read-only NAND Qualification Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans to implement locally; this workspace is not a Git repository.

**Goal:** Validate Micron on-die ECC on the board without changing any NAND page.

**Architecture:** The existing protected Linux zImage runs a dedicated DTB and RAM PID 1. It verifies NAND geometry, ECC and MTD write protection and calculates CRC-32 over the original factory boot assets and UBI header. The original U-Boot supplies the reference values.

**Tech Stack:** Linux 6.18.64, Zynq PS, DTC, CPIO, U-Boot legacy images, XSDB and C/MTD ioctls.

---

- [ ] Add `tests/check.sh nand-inspect` to assert the ECC engine self-phandle, the full partition's read-only property, and the legacy kernel/ramdisk types. Run it against the missing outputs and require failure.
- [ ] Add `linux/antminer-s9-512-nand-inspect.dts`, `boot/nand-inspect.c`, and `scripts/build-nand-inspect.sh` to produce only `out/nand-inspect/` artifacts. Build them and rerun the new check and the original Linux check.
- [ ] Validate `build/recovery/factory-nand-*/SHA256SUMS`. Using the stopped OEM U-Boot and XSDB, load the new legacy kernel at `0x02000000`, DTB at `0x03000000`, and RAM disk at `0x06000000`. Boot from DDR with `bootm 0x02000000 0x06000000 0x03000000` and compare the emitted CRCs with the raw+OOB backup after removing each page's OOB. Keep a UART log; require 4/512 and no MTD write capability.

## Independent host-side rootfs preparation

- [ ] Add `tests/check.sh nand-rootfs` to validate physical UBI layout, dynamic autoresize `rootfs` volume, and rootfs UBI header checksums. Confirm failure with no artifact.
- [ ] Add `scripts/build-nand-rootfs.sh` to copy the ext4 root tree from a read-only loop mount, replace only the root fstab for UBIFS, and create `out/nand/rootfs.ubi` with `mkfs.ubifs -m 2048 -e 126976 -c 1152 -x zstd` and `ubinize -p 131072 -m 2048 -s 2048 -O 2048`. Verify against the new check; do not flash it.
