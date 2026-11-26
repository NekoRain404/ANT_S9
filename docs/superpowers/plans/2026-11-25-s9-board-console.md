# S9 Board Console Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax.

**Goal:** Build a richer interactive S9 board web console with live telemetry and constrained LED controls.

**Architecture:** Static vanilla HTML/CSS/JS served by nginx; a small local C HTTP JSON service provides read-only telemetry plus an allowlisted LED action. Integration follows the existing rootfs overlay and Debian-to-UBI build flow.

**Tech Stack:** C11/POSIX sockets, vanilla JavaScript, nginx, systemd, Python unittest integration harness.

---

### Task 1: API tests and daemon

- [ ] Test GET status and POST LED allowlist using a temporary fake sysfs/proc root.
- [ ] Implement bounded HTTP parsing, JSON responses, telemetry, and LED allowlist.
- [ ] Pass tests with native build and compile ARMHF target.

### Task 2: Dashboard and service integration

- [ ] Replace placeholder page with responsive dashboard, live polling, charts, errors/loading, LED controls.
- [ ] Add nginx `/api/` loopback proxy and hardened systemd unit.
- [ ] Run static asset, nginx config, and daemon tests.

### Task 3: Debian image integration and hardware verification

- [ ] Add files to rootfs overlay and rebuild Debian image plus UBI.
- [ ] Install only after NAND cold boot is verified; verify API, LED control, browser page, and existing HTTP behavior.
- [ ] Update README with architecture, controls, and access URL.
