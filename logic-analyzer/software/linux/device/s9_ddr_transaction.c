/* SPDX-License-Identifier: GPL-2.0 */
#include "s9_ddr_transaction.h"
#include "s9_la_validate.h"
#ifdef __KERNEL__
#include <linux/string.h>
#else
#include <string.h>
#endif

#define S9_DDR_SETUP_US 20000u
#define S9_DDR_FINISH_US 100000u

/* Same GP0 aperture, but 0x5345 relocates packed profile (with count)
 * to a read-only metadata GPIO and shifts the terminal status bits.
 */
#define S9_EXT_METADATA       0x43d10000u
#define S9_EXT_SIGNATURE_MASK 0xffffff00u
#define S9_EXT_FAULTS         0xe0u /* config, rejected, mailbox timeout */
#define S9_EXT_FLAGS          0x1fu
#define S9_EXT_DRAINED        0x08u
#define S9_EXT_CANCELLED      0x10u

static uint32_t read_reg(const struct s9_ddr_port *p, uint32_t addr)
{
    return p->io.read32(p->io.ctx, addr);
}

static void write_reg(const struct s9_ddr_port *p, uint32_t addr, uint32_t value)
{
    p->io.write32(p->io.ctx, addr, value);
}

static void pulse(const struct s9_ddr_port *p, uint32_t cmd)
{
    write_reg(p, S9_DDR_COMMAND, cmd);
    write_reg(p, S9_DDR_COMMAND, 0);
}

static uint64_t now(const struct s9_ddr_port *p)
{
    return p->io.now_us(p->io.ctx);
}

static int expired(const struct s9_ddr_port *p, uint64_t start, uint64_t budget)
{
    return now(p) - start >= budget;
}

static int good_status(uint32_t status, int external)
{
    if (external)
        return (status & S9_EXT_SIGNATURE_MASK) == S9_DDR_EXTERNAL_SIGNATURE && !(status & S9_EXT_FAULTS);
    return (status & S9_DDR_SIGNATURE_MASK) == S9_DDR_SIGNATURE && !(status & S9_DDR_BAD_CFG);
}

static enum s9_ddr_result fault(struct s9_ddr_port *p)
{
    if (p->state != S9_DDR_DMA_OWNED)
        p->state = S9_DDR_NEEDS_REBOOT;
    return S9_DDR_FAULT;
}

static enum s9_ddr_result cancel_capture(struct s9_ddr_port *p, int external)
{
    uint64_t start = now(p);

    pulse(p, S9_DDR_CANCEL);
    for (;;) {
        uint32_t status = read_reg(p, S9_DDR_STATUS);

        if (!good_status(status, external) || expired(p, start, S9_DDR_SETUP_US))
            return fault(p);
        if ((status & (external ? S9_EXT_FLAGS : S9_DDR_FLAGS)) ==
            (external ? S9_EXT_CANCELLED : S9_DDR_CANCELLED))
            return S9_DDR_TRIGGER_TIMEOUT;
        p->io.pause(p->io.ctx);
    }
}

static int start_channel(const struct s9_ddr_port *p)
{
    uint32_t status = read_reg(p, S9_DDR_DMASR);
    uint32_t state = p->has_completed ? S9_DDR_DMA_IDLE : S9_DDR_DMA_HALTED;
    uint64_t start = now(p);

    if ((status & (S9_DDR_DMA_IDLE | S9_DDR_DMA_HALTED | S9_DDR_DMA_ERRORS)) != state)
        return 0;
    write_reg(p, S9_DDR_DMASR, S9_DDR_DMA_IRQS);
    write_reg(p, S9_DDR_DMACR, S9_DDR_DMA_RUN_IOC);
    for (;;) {
        status = read_reg(p, S9_DDR_DMASR);
        if (status & S9_DDR_DMA_ERRORS || expired(p, start, S9_DDR_SETUP_US))
            return 0;
        if (!(status & S9_DDR_DMA_HALTED))
            return !(status & S9_DDR_DMA_IOC);
        p->io.pause(p->io.ctx);
    }
}

static unsigned int lane_positions(uint8_t *positions, uint32_t mask)
{
    unsigned int n = 0;

    for (unsigned int lane = 0; lane < 32; lane++)
        if (mask & (1u << lane))
            positions[n++] = lane;
    return n;
}

static void unpack(struct s9_la_frame *frame, const uint8_t *buf, unsigned int count,
                   unsigned int width, const uint8_t *lanes, unsigned int lane_count)
{
    for (unsigned int sample = 0; sample < count; sample++) {
        uint32_t packed = 0, word = 0;

        for (unsigned int byte = 0; byte < width; byte++)
            packed |= (uint32_t)(*buf++) << (byte * 8u);
        for (unsigned int lane = 0; lane < lane_count; lane++)
            word |= ((packed >> lane) & 1u) << lanes[lane];
        frame->samples[sample] = word;
    }
}

static int sentinel(const uint8_t *buf, size_t len)
{
    for (size_t i = 0; i < len; i++)
        if (buf[i] != S9_DDR_SENTINEL)
            return 0;
    return 1;
}

static enum s9_ddr_result capture(struct s9_ddr_port *p, const struct s9_la_request *r,
                                  struct s9_la_frame *frame, int external)
{
    unsigned int lane_count, mode, width, payload;
    uint8_t lanes[32];
    uint32_t status;
    uint64_t start;
    const uint32_t flags = external ? S9_EXT_FLAGS : S9_DDR_FLAGS;
    const uint32_t sealed = S9_DDR_BUSY | S9_DDR_SEALED; /* Same positions in both ABIs. */

    if (!p || !r || !frame || !p->buffer || !p->io.read32 || !p->io.write32 ||
        !p->io.now_us || !p->io.pause || !p->write_barrier || !p->read_barrier ||
        !(external ? s9_la_external_request_valid(r) : s9_la_request_valid(r)) ||
        !s9_ddr_dma_span_valid(p->dma_base))
        return S9_DDR_INVALID;
    if (p->state != S9_DDR_READY)
        return S9_DDR_FAULT;
    lane_count = lane_positions(lanes, r->channel_mask);
    mode = lane_count <= 8 ? 0 : lane_count <= 16 ? 1 : 2;
    width = 1u << mode;
    payload = r->length * width;
    status = read_reg(p, S9_DDR_STATUS);
    if (!good_status(status, external) || (status & S9_DDR_BUSY))
        return fault(p);
    if (!external)
        write_reg(p, S9_DDR_DIVIDER, r->divider);
    write_reg(p, S9_DDR_WINDOW, r->length | (r->pretrigger << 16));
    write_reg(p, S9_DDR_CHANNEL, r->channel_mask);
    write_reg(p, S9_DDR_TMASK, r->trigger_mask);
    write_reg(p, S9_DDR_TVALUE, r->trigger_value);
    start = now(p);
    pulse(p, S9_DDR_ARM);
    for (;;) {
        status = read_reg(p, S9_DDR_STATUS);
        if (!good_status(status, external))
            return fault(p);
        if (expired(p, start, (uint64_t)r->timeout_ms * 1000u))
            return cancel_capture(p, external);
        if ((status & flags) == sealed)
            break;
        p->io.pause(p->io.ctx);
    }
    if (external) {
        /* Exact equality rejects reserved bits as well as stale or invalid
         * profile/count. No DMA register is programmed before this check.
         */
        if (read_reg(p, S9_EXT_METADATA) != ((r->length << 2) | mode))
            return fault(p);
        status = read_reg(p, S9_DDR_STATUS);
        if (!good_status(status, external) || (status & flags) != sealed)
            return fault(p);
    } else if (((status >> S9_DDR_WIDTH_SHIFT) & 3u) != mode) {
        return fault(p);
    }
    if (!start_channel(p))
        return fault(p);

    memset(p->buffer, S9_DDR_SENTINEL, S9_DDR_ALLOC_BYTES);
    p->write_barrier(p->io.ctx);
    write_reg(p, S9_DDR_DST, p->dma_base + S9_DDR_GUARD_BYTES);
    /* The LENGTH write transfers ownership. Never write reset/cancel or
     * access the DMA buffer before exact completion has been established.
     */
    start = now(p);
    p->state = S9_DDR_DMA_OWNED;
    write_reg(p, S9_DDR_LENGTH, payload);
    pulse(p, S9_DDR_EMIT);
    for (;;) {
        const uint32_t hw = read_reg(p, S9_DDR_STATUS);
        const uint32_t dma = read_reg(p, S9_DDR_DMASR);

        if (!good_status(hw, external) || (dma & (S9_DDR_DMA_ERRORS | S9_DDR_DMA_HALTED)) ||
            expired(p, start, S9_DDR_FINISH_US))
            return fault(p);
        if ((hw & flags) == (external ? S9_EXT_DRAINED : S9_DDR_DRAINED) &&
            (dma & (S9_DDR_DMA_IOC | S9_DDR_DMA_IDLE)) == (S9_DDR_DMA_IOC | S9_DDR_DMA_IDLE))
            break;
        p->io.pause(p->io.ctx);
    }
    if (read_reg(p, S9_DDR_LENGTH) != payload)
        return fault(p);
    p->read_barrier(p->io.ctx);
    if (!sentinel(p->buffer, S9_DDR_GUARD_BYTES) ||
        !sentinel(p->buffer + S9_DDR_GUARD_BYTES + payload,
                  S9_DDR_ALLOC_BYTES - S9_DDR_GUARD_BYTES - payload)) {
        p->state = S9_DDR_NEEDS_REBOOT;
        return S9_DDR_FAULT;
    }

    memset(frame, 0, sizeof(*frame));
    unpack(frame, p->buffer + S9_DDR_GUARD_BYTES, r->length, width, lanes, lane_count);
    if (external)
        frame->clock_hz = S9_LA_EXTERNAL_MAX_RATE_HZ >> mode;
    frame->sample_count = r->length;
    frame->trigger_index = r->pretrigger;
    p->has_completed = 1;
    p->state = S9_DDR_READY;
    return S9_DDR_OK;
}

enum s9_ddr_result s9_ddr_capture(struct s9_ddr_port *p, const struct s9_la_request *r,
                                  struct s9_la_frame *frame)
{
    return capture(p, r, frame, 0);
}

enum s9_ddr_result s9_ddr_capture_external(struct s9_ddr_port *p, const struct s9_la_request *r,
                                           struct s9_la_frame *frame)
{
    return capture(p, r, frame, 1);
}
