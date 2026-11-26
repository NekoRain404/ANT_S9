/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
#ifndef S9_LA_UAPI_H
#define S9_LA_UAPI_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define S9_LA_ABI 1u
#define S9_LA_DEVICE "/dev/s9-la-counter"
#define S9_LA_EXTERNAL_DEVICE "/dev/s9-la-external"
#define S9_LA_EXTERNAL_MAX_RATE_HZ 200000000u /* Nominal, not measured. */
#define S9_LA_DEPTH 1024u
#define S9_LA_TIMEOUT_MAX_MS 2000u
#define S9_LA_FCLK_MIN_HZ 49950000u
#define S9_LA_FCLK_MAX_HZ 50050000u

/* Native endian, fixed-size 32-bit fields on both ARM and host. */
struct s9_la_request {
    __u32 abi, length, pretrigger, divider;
    __u32 channel_mask, trigger_mask, trigger_value, timeout_ms;
};

struct s9_la_frame {
    /* The sample period is (request.divider + 1) / clock_hz seconds. */
    __u32 clock_hz, trigger_index, sample_count, reserved;
    __u32 samples[S9_LA_DEPTH]; /* Unused tail is zero. */
};

struct s9_la_capture {
    struct s9_la_request request;
    struct s9_la_frame frame;
};

#define S9_LA_CAPTURE _IOWR('L', 0x40, struct s9_la_capture)
/* External-only: divider must be 0, clock_hz is the nominal profile-adjusted
 * 200/100/50 MHz effective sample rate, not FCLK0 or a measured timebase.
 * ETIMEDOUT means a successful pre-DMA cancellation; EIO is a sticky fault.
 */
#define S9_LA_CAPTURE_EXTERNAL _IOWR('L', 0x42, struct s9_la_capture)
#define S9_LA_RECOVER _IO('L', 0x41) /* CAP_SYS_ADMIN, only after a hardware error. */

#endif
