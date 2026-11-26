#ifndef S9_LA_MMIO_H
#define S9_LA_MMIO_H

#ifdef __KERNEL__
#include <linux/types.h>
#else
#include <stddef.h>
#include <stdint.h>
#endif

#define LA_MAX_SAMPLES 1024u
#define LA_CLOCK_HZ    50000000u
#define LA_ARM          0x43c00000u
#define LA_DIVIDER      0x43c10000u
#define LA_LENGTH       0x43c20000u
#define LA_PRETRIGGER   0x43c30000u
#define LA_CHANNEL_MASK 0x43c40000u
#define LA_TRIGGER_MASK 0x43c50000u
#define LA_TRIGGER_VALUE 0x43c60000u
#define LA_STATUS       0x43c70000u
#define LA_FIFO_BASE    0x43c80000u
#define LA_FIFO_ISR  (LA_FIFO_BASE + 0x00u)
#define LA_FIFO_RDFR (LA_FIFO_BASE + 0x18u)
#define LA_FIFO_RDFO (LA_FIFO_BASE + 0x1cu)
#define LA_FIFO_RDFD (LA_FIFO_BASE + 0x20u)
#define LA_FIFO_RLR  (LA_FIFO_BASE + 0x24u)
#define LA_BUSY           (1u << 0)
#define LA_DONE           (1u << 1)
#define LA_CONFIG_ERROR   (1u << 2)
#define LA_RX_COMPLETE    (1u << 26)
#define LA_RX_RESET       (1u << 23)
#define LA_RX_ERRORS      0xe0000000u
#define LA_RX_EVENTS      (LA_RX_COMPLETE | LA_RX_RESET | LA_RX_ERRORS)

struct la_io {
    void *ctx;
    uint32_t (*read32)(void *ctx, uint32_t address);
    void (*write32)(void *ctx, uint32_t address, uint32_t value);
    uint64_t (*now_us)(void *ctx);
    void (*pause)(void *ctx);
    uint32_t poll_limit; /* Per phase; 0 uses only the monotonic deadline. */
};

struct la_config {
    uint16_t length, pretrigger, divider;
    uint32_t channel_mask, trigger_mask, trigger_value;
};

enum la_result { LA_OK, LA_INVALID, LA_IN_USE, LA_RESET_TIMEOUT, LA_TIMEOUT, LA_CONFIG, LA_PACKET };

/* Requires exclusive use and a known loaded analyzer design. A software timeout
 * does not stop hardware waiting for a trigger; reset/reload PL if necessary. */
enum la_result la_capture(const struct la_io *io, const struct la_config *cfg,
                          uint32_t *words, size_t capacity, uint64_t timeout_us);

#endif
