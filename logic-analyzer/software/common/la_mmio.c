#include "la_mmio.h"

static int poll_exhausted(const struct la_io *io, uint32_t *polls,
                          uint64_t start, uint64_t timeout_us)
{
    return (io->poll_limit && ++*polls >= io->poll_limit) ||
           io->now_us(io->ctx) - start >= timeout_us;
}

enum la_result la_capture(const struct la_io *io, const struct la_config *cfg,
                          uint32_t *words, size_t capacity, uint64_t timeout_us)
{
    if (!io || !io->read32 || !io->write32 || !io->now_us || !io->pause ||
        !cfg || !words || !cfg->length || cfg->length > LA_MAX_SAMPLES ||
        cfg->length > capacity || cfg->pretrigger >= cfg->length ||
        !cfg->channel_mask || !timeout_us)
        return LA_INVALID;

    void *ctx = io->ctx;
    uint32_t (*read)(void *, uint32_t) = io->read32;
    void (*write)(void *, uint32_t, uint32_t) = io->write32;
    if (read(ctx, LA_STATUS) & LA_BUSY)
        return LA_IN_USE;

    write(ctx, LA_ARM, 0);
    write(ctx, LA_FIFO_ISR, LA_RX_EVENTS);
    write(ctx, LA_FIFO_RDFR, 0xa5);
    uint64_t start = io->now_us(ctx);
    uint32_t polls = 0;
    while (!(read(ctx, LA_FIFO_ISR) & LA_RX_RESET)) {
        if (poll_exhausted(io, &polls, start, 100000))
            return LA_RESET_TIMEOUT;
        io->pause(ctx);
    }
    write(ctx, LA_FIFO_ISR, LA_RX_EVENTS);

    write(ctx, LA_DIVIDER, cfg->divider);
    write(ctx, LA_LENGTH, cfg->length);
    write(ctx, LA_PRETRIGGER, cfg->pretrigger);
    write(ctx, LA_CHANNEL_MASK, cfg->channel_mask);
    write(ctx, LA_TRIGGER_MASK, cfg->trigger_mask);
    write(ctx, LA_TRIGGER_VALUE, cfg->trigger_value);
    write(ctx, LA_ARM, 1);
    write(ctx, LA_ARM, 0);

    start = io->now_us(ctx);
    polls = 0;
    for (;;) {
        uint32_t status = read(ctx, LA_STATUS);
        if (status & LA_CONFIG_ERROR)
            return LA_CONFIG;
        uint32_t events = read(ctx, LA_FIFO_ISR);
        if (events & LA_RX_ERRORS)
            return LA_PACKET;
        if ((status & (LA_BUSY | LA_DONE)) == LA_DONE && (events & LA_RX_COMPLETE))
            break;
        if (poll_exhausted(io, &polls, start, timeout_us))
            return LA_TIMEOUT;
        io->pause(ctx);
    }

    /* PG080: reading RLR first invalidates the RDFO snapshot. */
    if (read(ctx, LA_FIFO_RDFO) != cfg->length ||
        read(ctx, LA_FIFO_RLR) != sizeof(uint32_t) * cfg->length)
        return LA_PACKET;
    for (size_t i = 0; i < cfg->length; ++i)
        words[i] = read(ctx, LA_FIFO_RDFD);
    if (read(ctx, LA_FIFO_ISR) & LA_RX_ERRORS)
        return LA_PACKET;
    write(ctx, LA_FIFO_ISR, LA_RX_COMPLETE);
    return LA_OK;
}
