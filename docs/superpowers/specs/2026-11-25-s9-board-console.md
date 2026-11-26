# S9 Board Console Design

## Goal
Replace the placeholder landing page with a Chinese, responsive Antminer S9 operations console reachable over the board's existing LAN nginx service.

## Experience
A dark industrial dashboard with an overview, live system/network/NAND/nginx health cards, compact rolling trend charts, a hardware page for the three status LEDs declared in the S9 device tree, and a diagnostics view. The page polls same-origin JSON every three seconds and clearly distinguishes unavailable telemetry from zero values.

## Architecture and safety
Nginx continues to serve static assets and proxies `/api/` only to a loopback-only C telemetry daemon. The daemon reads a small allowlist of `/proc` and `/sys` paths and accepts only an allowlisted LED name plus binary state; it does not expose a shell, arbitrary GPIO numbers, file paths, reboot, or service-control endpoint. HTML/JS has no external dependencies and all mutations are same-origin POST requests. The service runs under systemd with a read-only filesystem except the LED sysfs nodes.

## Validation
Native-host integration tests exercise JSON status and LED allowlisting against temporary fake proc/sysfs roots. Static checks validate nginx and the service unit; ARM cross-compilation confirms the target binary. Finally rebuild the Debian UBI image and, after preserving the cold-boot evidence, install and verify it on NAND with the existing guarded installer.
