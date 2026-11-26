/* SPDX-License-Identifier: GPL-2.0 */
#ifndef S9_DDR_TRANSACTION_H
#define S9_DDR_TRANSACTION_H

#include "la_mmio.h"
#include "s9_la_uapi.h"

#define S9_DDR_DEVICE "/dev/s9-la-ddr"
#define S9_DDR_COMMAND 0x43d00000u
#define S9_DDR_DIVIDER 0x43d10000u
#define S9_DDR_WINDOW  0x43d20000u
#define S9_DDR_CHANNEL 0x43d30000u
#define S9_DDR_TMASK   0x43d40000u
#define S9_DDR_TVALUE  0x43d50000u
#define S9_DDR_STATUS  0x43d60000u
#define S9_DDR_DMA     0x43d70000u
#define S9_DDR_SPAN    0x80000u
#define S9_DDR_DMACR   (S9_DDR_DMA + 0x30u)
#define S9_DDR_DMASR   (S9_DDR_DMA + 0x34u)
#define S9_DDR_DST     (S9_DDR_DMA + 0x48u)
#define S9_DDR_LENGTH  (S9_DDR_DMA + 0x58u)

#define S9_DDR_ARM       0x01u
#define S9_DDR_CANCEL    0x02u
#define S9_DDR_EMIT      0x04u
#define S9_DDR_BUSY      0x01u
#define S9_DDR_SEALED    0x02u
#define S9_DDR_DRAINED   0x04u
#define S9_DDR_CANCELLED 0x08u
#define S9_DDR_BAD_CFG   0x10u
#define S9_DDR_FLAGS     0x1fu
#define S9_DDR_WIDTH_SHIFT 5u
#define S9_DDR_SIGNATURE 0x53440000u
#define S9_DDR_SIGNATURE_MASK 0xffffff80u
#define S9_DDR_EXTERNAL_SIGNATURE 0x53450000u

#define S9_DDR_DMA_HALTED  0x0001u
#define S9_DDR_DMA_IDLE    0x0002u
#define S9_DDR_DMA_IOC     0x1000u
#define S9_DDR_DMA_IRQS    0x7000u
#define S9_DDR_DMA_RUN_IOC 0x1001u
#define S9_DDR_DMA_ERRORS  0x4770u
#define S9_DDR_LIMIT       0x20000000u /* Exclusive, not a reservation. */
#define S9_DDR_ALLOC_BYTES 8192u
#define S9_DDR_GUARD_BYTES 64u
#define S9_DDR_SENTINEL    0x3cu

enum s9_ddr_state { S9_DDR_READY, S9_DDR_DMA_OWNED, S9_DDR_NEEDS_REBOOT };
enum s9_ddr_result { S9_DDR_OK, S9_DDR_INVALID, S9_DDR_TRIGGER_TIMEOUT, S9_DDR_FAULT };
struct s9_ddr_port {
    struct la_io io;
    void (*write_barrier)(void *ctx);
    void (*read_barrier)(void *ctx);
    uint8_t *buffer; /* Entire coherent allocation, including the pre/post guards. */
    uint32_t dma_base;
    enum s9_ddr_state state;
    int has_completed;
};

static inline int s9_ddr_dma_span_valid(uint64_t address)
{
    return !(address & 7u) && address <= S9_DDR_LIMIT - S9_DDR_ALLOC_BYTES;
}

/* Requires exclusive access to an exact, already loaded fabric and to a
 * coherent, pinned allocation. A non-READY result state is terminal until
 * system reset. The caller must not free/reset the DMA path or inspect its
 * buffer while in DMA_OWNED. The caller supplies the actual frame clock rate.
 */
enum s9_ddr_result s9_ddr_capture(struct s9_ddr_port *port, const struct s9_la_request *request,
                                   struct s9_la_frame *frame);

/* External 0x5345 image only. Selection is automatic from the mask; divider
 * must be zero. The caller must establish the real sample clock independently.
 * Never re-post a descriptor or reset S2MM alone after loss of ownership.
 */
enum s9_ddr_result s9_ddr_capture_external(struct s9_ddr_port *port,
                                           const struct s9_la_request *request,
                                           struct s9_la_frame *frame);

#endif
