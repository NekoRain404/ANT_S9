#include "la_mmio.h"
#include <assert.h>
#include <stdio.h>

/* Scripted transactions verify side effects/order (especially RDFO before RLR). */
struct op { char kind; uint32_t addr, value; };
struct mock { const struct op *script; size_t length, cursor; uint64_t time, tick; };
static const struct op *step(struct mock *m, char kind, uint32_t addr)
{
    assert(m->cursor < m->length);
    const struct op *op = &m->script[m->cursor++];
    assert(kind == op->kind && addr == op->addr);
    return op;
}
static uint32_t read32(void *ctx, uint32_t addr) { return step(ctx, 'r', addr)->value; }
static void write32(void *ctx, uint32_t addr, uint32_t val) { assert(step(ctx, 'w', addr)->value == val); }
static uint64_t now(void *ctx) { return ((struct mock *)ctx)->time; }
static void delay(void *ctx) { struct mock *m = ctx; m->time += m->tick; }

#define R(a,v) {'r', (a), (v)}
#define W(a,v) {'w', (a), (v)}
#define SETUP \
    R(LA_STATUS, 0), W(LA_ARM, 0), W(LA_FIFO_ISR, LA_RX_EVENTS), \
    W(LA_FIFO_RDFR, 0xa5), R(LA_FIFO_ISR, 0), R(LA_FIFO_ISR, LA_RX_RESET), \
    W(LA_FIFO_ISR, LA_RX_EVENTS), W(LA_DIVIDER, 1), W(LA_LENGTH, 2), \
    W(LA_PRETRIGGER, 0), W(LA_CHANNEL_MASK, 0xffffffff), W(LA_TRIGGER_MASK, 0), \
    W(LA_TRIGGER_VALUE, 0), W(LA_ARM, 1), W(LA_ARM, 0)

int main(void)
{
    const struct op good[] = {SETUP,
        R(LA_STATUS, LA_DONE), R(LA_FIFO_ISR, 0),
        R(LA_STATUS, LA_DONE), R(LA_FIFO_ISR, LA_RX_COMPLETE), R(LA_FIFO_RDFO, 2),
        R(LA_FIFO_RLR, 8), R(LA_FIFO_RDFD, 0xfffffffe), R(LA_FIFO_RDFD, 0),
        R(LA_FIFO_ISR, LA_RX_COMPLETE), W(LA_FIFO_ISR, LA_RX_COMPLETE)};
    const struct op bad_length[] = {SETUP, R(LA_STATUS, LA_DONE),
        R(LA_FIFO_ISR, LA_RX_COMPLETE), R(LA_FIFO_RDFO, 2), R(LA_FIFO_RLR, 4)};
    const struct op timeout_then_busy[] = {SETUP,
        R(LA_STATUS, LA_BUSY), R(LA_FIFO_ISR, 0),
        R(LA_STATUS, LA_BUSY), R(LA_FIFO_ISR, 0), R(LA_STATUS, LA_BUSY)};
    const struct op reset_timeout[] = {R(LA_STATUS, 0), W(LA_ARM, 0),
        W(LA_FIFO_ISR, LA_RX_EVENTS), W(LA_FIFO_RDFR, 0xa5),
        R(LA_FIFO_ISR, 0), R(LA_FIFO_ISR, 0)};
#define MOCK(script, step_us) (struct mock){script, sizeof script / sizeof script[0], 0, 0, step_us}
    struct mock mock = MOCK(good, 100000);
    struct la_io io = {&mock, read32, write32, now, delay, 0};
    struct la_config cfg = {2, 0, 1, 0xffffffff, 0, 0};
    uint32_t data[2];
    assert(la_capture(&io, &cfg, data, 2, 100000) == LA_OK);
    assert(mock.cursor == mock.length && data[0] == 0xfffffffe && data[1] == 0);
    mock = MOCK(bad_length, 10);
    assert(la_capture(&io, &cfg, data, 2, 1000) == LA_PACKET);
    assert(mock.cursor == mock.length);
    mock = MOCK(timeout_then_busy, 10);
    assert(la_capture(&io, &cfg, data, 2, 10) == LA_TIMEOUT);
    /* A software timeout did not cancel the capture. Do not reset its FIFO. */
    assert(la_capture(&io, &cfg, data, 2, 10) == LA_IN_USE);
    assert(mock.cursor == mock.length);
    mock = MOCK(reset_timeout, 100000);
    assert(la_capture(&io, &cfg, data, 2, 10) == LA_RESET_TIMEOUT);
    assert(mock.cursor == mock.length);
    mock = MOCK(reset_timeout, 0);
    io.poll_limit = 2;
    assert(la_capture(&io, &cfg, data, 2, 10) == LA_RESET_TIMEOUT);
    assert(mock.cursor == mock.length);
    mock = MOCK(timeout_then_busy, 0);
    assert(la_capture(&io, &cfg, data, 2, 10) == LA_TIMEOUT);
    assert(la_capture(&io, &cfg, data, 2, 10) == LA_IN_USE);
    assert(mock.cursor == mock.length);
    cfg.pretrigger = 2;
    assert(la_capture(&io, &cfg, data, 2, 1000) == LA_INVALID);
    assert(mock.cursor == mock.length);
    puts("PASS: MMIO ordering, deadline observations, malformed packet, busy retry and invalid config");
}
