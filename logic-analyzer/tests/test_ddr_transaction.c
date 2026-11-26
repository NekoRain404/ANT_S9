/* SPDX-License-Identifier: GPL-2.0 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "s9_ddr_transaction.h"

#define ALLOC_ADDR 0x1fffe000u
#define LANES_8 0x80000081u
#define WORD 0xd5696bf1u

enum scenario {
    SUCCESS, LATE_TRIGGER, NEVER_SEALS, NO_CANCEL, INVALID_SEAL, STALE_IOC,
    NO_COMPLETION, DMA_ERROR, WRONG_LENGTH, GUARD_WRITTEN, DMA_NO_DRAIN, NO_IDLE,
    EXT_WRONG_COUNT, EXT_META_RESERVED, EXT_STATUS_RESERVED, EXT_REJECTED,
    EXT_CLOCK_FAULT, EXT_CLOCK_FAULT_DMA, EXT_BAD_CFG,
};

struct model {
    struct s9_ddr_port port;
    struct s9_la_capture req;
    uint8_t buf[S9_DDR_ALLOC_BYTES];
    uint64_t time, arm_time, emit_time;
    unsigned int writes, arms, cancels, lengths, dest_writes, reads, published, consumed, payload;
    uint32_t base, window, divider, mask, tmask, tvalue, command, status;
    enum scenario scenario;
    int running, emitted, cancelled, fresh_ioc, in_flight, prior, external;
    unsigned int metadata_reads;
};

static uint64_t now(void *v) { return ((struct model *)v)->time; }
static void pause_wait(void *v) { ((struct model *)v)->time += 500; }

static unsigned int width(uint32_t mask)
{
    unsigned int n = 0;
    for (unsigned int i = 0; i < 32; i++)
        n += (mask >> i) & 1u;
    return n <= 8 ? 1 : n <= 16 ? 2 : 4;
}

static void publish(void *v)
{
    struct model *m = v;
    assert(!m->in_flight && m->port.state == S9_DDR_READY);
    for (size_t i = 0; i < sizeof(m->buf); i++) assert(m->buf[i] == S9_DDR_SENTINEL);
    m->published++;
}

static void consume(void *v)
{
    struct model *m = v;
    assert(!m->in_flight && m->port.state == S9_DDR_DMA_OWNED);
    m->consumed++;
}

static uint32_t read32(void *v, uint32_t reg)
{
    struct model *m = v;
    m->reads++;
    switch (reg) {
    case S9_DDR_STATUS:
        if (m->scenario == LATE_TRIGGER && m->status == S9_DDR_BUSY && m->time - m->arm_time >= 1000)
            m->status |= S9_DDR_SEALED; /* CANCEL must win even if capture just sealed. */
        if (m->emitted && m->time > m->emit_time && m->scenario != DMA_NO_DRAIN)
            m->status = S9_DDR_DRAINED;
        if (m->external) {
            uint32_t hw = ((m->status & 3u) | ((m->status & 12u) << 1));
            if (m->status == S9_DDR_BUSY && m->emitted) hw |= 4u;
            if (m->scenario == EXT_CLOCK_FAULT_DMA && m->emitted) hw |= 0x80u;
            if (m->arms && m->scenario == EXT_REJECTED) hw |= 0x40u;
            if (m->arms && m->scenario == EXT_CLOCK_FAULT) hw |= 0x80u;
            if (m->arms && m->scenario == EXT_BAD_CFG) hw |= 0x20u;
            if (m->scenario == EXT_STATUS_RESERVED) hw |= 0x100u;
            return 0x53450000u | hw;
        }
        return S9_DDR_SIGNATURE | m->status |
            ((m->scenario == INVALID_SEAL ? 3 : width(m->mask) >> 1) << S9_DDR_WIDTH_SHIFT);
    case 0x43d10000u:
        assert(m->external && m->status == (S9_DDR_BUSY | S9_DDR_SEALED));
        assert(m->arms == m->metadata_reads + 1 || m->cancels);
        m->metadata_reads++;
        return (m->scenario == EXT_META_RESERVED ? (1u << 13) : 0) |
               ((m->req.request.length + (m->scenario == EXT_WRONG_COUNT)) << 2) |
               (m->scenario == INVALID_SEAL ? 3u : width(m->mask) >> 1);
    case S9_DDR_DMASR:
        if (!m->running) return S9_DDR_DMA_HALTED;
        if (m->scenario == STALE_IOC) return S9_DDR_DMA_IOC;
        if (!m->in_flight) return m->fresh_ioc ? S9_DDR_DMA_IDLE | S9_DDR_DMA_IOC :
                                      m->prior ? S9_DDR_DMA_IDLE : 0;
        if (m->scenario == DMA_ERROR) return (1u << 5) | S9_DDR_DMA_HALTED;
        if (m->emitted && m->time - m->emit_time >= 1500 && m->scenario != NO_COMPLETION) {
            if (m->scenario == NO_IDLE) return S9_DDR_DMA_IOC;
            uint32_t dense = 0;
            unsigned int lane = 0, w = width(m->mask);
            for (unsigned int i = 0; i < 32; i++)
                if ((m->mask >> i) & 1u)
                    dense |= ((WORD >> i) & 1u) << lane++;
            for (size_t i = 0; i < m->payload; i++)
                m->buf[S9_DDR_GUARD_BYTES + i] = (uint8_t)(dense >> (8u * (i % w)));
            if (m->scenario == GUARD_WRITTEN) m->buf[S9_DDR_GUARD_BYTES + m->payload] = 0;
            m->in_flight = 0;
            m->prior = 1;
            m->fresh_ioc = 1;
            return S9_DDR_DMA_IDLE | S9_DDR_DMA_IOC;
        }
        return 0;
    case S9_DDR_LENGTH:
        assert(!m->in_flight && m->consumed == m->lengths - 1);
        return m->scenario == WRONG_LENGTH ? m->payload - 1 : m->payload;
    default:
        assert(0);
        return 0;
    }
}

static void write32(void *v, uint32_t reg, uint32_t value)
{
    struct model *m = v;
    m->writes++;
    switch (reg) {
    case S9_DDR_COMMAND:
        assert(!value || !m->command);
        m->command = value;
        if (value == S9_DDR_ARM) {
            assert(m->port.state == S9_DDR_READY && !m->in_flight);
            assert(m->mask == m->req.request.channel_mask && m->tmask == m->req.request.trigger_mask &&
                   m->tvalue == m->req.request.trigger_value && m->divider == m->req.request.divider);
            assert(m->window == ((m->req.request.pretrigger << 16) | m->req.request.length));
            m->arms++;
            m->arm_time = m->time;
            m->status = S9_DDR_BUSY;
            m->cancelled = 0;
            if (m->scenario != NEVER_SEALS && m->scenario != NO_CANCEL && m->scenario != LATE_TRIGGER)
                m->status |= S9_DDR_SEALED;
        } else if (value == S9_DDR_CANCEL) {
            assert(!m->in_flight);
            m->cancels++;
            m->cancelled = 1;
            if (m->scenario != NO_CANCEL) m->status = S9_DDR_CANCELLED;
        } else if (value == S9_DDR_EMIT) {
            assert(m->in_flight && m->port.state == S9_DDR_DMA_OWNED);
            m->status = S9_DDR_BUSY;
            m->emitted = 1;
            m->emit_time = m->time;
        }
        break;
    case S9_DDR_WINDOW: m->window = value; break;
    case S9_DDR_DIVIDER: assert(!m->external); m->divider = value; break;
    case S9_DDR_CHANNEL: m->mask = value; break;
    case S9_DDR_TMASK: m->tmask = value; break;
    case S9_DDR_TVALUE: m->tvalue = value; break;
    case S9_DDR_DMACR:
        assert(m->status == (S9_DDR_BUSY | S9_DDR_SEALED) && value == S9_DDR_DMA_RUN_IOC);
        m->running = 1;
        break;
    case S9_DDR_DMASR:
        assert(value == S9_DDR_DMA_IRQS && !m->in_flight);
        assert(!m->external || m->metadata_reads == m->lengths + 1);
        m->fresh_ioc = 0;
        break;
    case S9_DDR_DST:
        assert(value == ALLOC_ADDR + S9_DDR_GUARD_BYTES && m->running && !m->in_flight);
        m->base = value;
        m->dest_writes++;
        break;
    case S9_DDR_LENGTH:
        assert(m->port.state == S9_DDR_DMA_OWNED && !m->in_flight);
        assert(m->base == ALLOC_ADDR + S9_DDR_GUARD_BYTES && m->published == m->lengths + 1);
        assert(value == m->req.request.length * width(m->mask));
        m->payload = value;
        m->in_flight = 1;
        m->emitted = 0;
        m->lengths++;
        break;
    default: assert(0);
    }
}

static void start(struct model *m, enum scenario s, uint32_t mask, unsigned int n)
{
    memset(m, 0, sizeof(*m));
    m->scenario = s;
    m->port = (struct s9_ddr_port){
        .io = {.ctx=m, .read32=read32, .write32=write32, .now_us=now, .pause=pause_wait},
        .write_barrier=publish, .read_barrier=consume, .buffer=m->buf, .dma_base=ALLOC_ADDR,
    };
    m->req.request = (struct s9_la_request){.abi=S9_LA_ABI, .length=n, .pretrigger=n-1,
        .divider=5, .channel_mask=mask, .trigger_mask=0xffffu, .trigger_value=0x6bf1u,
        .timeout_ms=1};
}

static enum s9_ddr_result capture(struct model *m)
{
    return s9_ddr_capture(&m->port, &m->req.request, &m->req.frame);
}

static enum s9_ddr_result capture_external(struct model *m)
{
    return s9_ddr_capture_external(&m->port, &m->req.request, &m->req.frame);
}

static void external_tests(void)
{
    struct model m;
    const uint32_t masks[] = {0x8000007fu, 0x800000ffu, 0x80007fffu, 0x8000ffffu, ~0u};
    const uint32_t rates[] = {200000000u, 100000000u, 100000000u, 50000000u, 50000000u};
    const enum scenario fails[] = {INVALID_SEAL, EXT_WRONG_COUNT, EXT_META_RESERVED,
        EXT_STATUS_RESERVED, EXT_REJECTED, EXT_CLOCK_FAULT, EXT_BAD_CFG, STALE_IOC,
        EXT_CLOCK_FAULT_DMA, DMA_ERROR, NO_COMPLETION, NO_IDLE, DMA_NO_DRAIN, WRONG_LENGTH};

    for (size_t i = 0; i < sizeof(masks)/sizeof(masks[0]); i++) {
        start(&m,SUCCESS,masks[i],i == 4 ? 1024 : 9);
        m.external = 1; m.req.request.divider = 0;
        m.req.request.trigger_mask &= m.req.request.channel_mask;
        m.req.request.trigger_value &= m.req.request.trigger_mask;
        for (unsigned int n = 1; n <= 2; n++) {
            m.emitted = 0;
            memset(&m.req.frame, 0xff, sizeof(m.req.frame));
            assert(capture_external(&m) == S9_DDR_OK);
            assert(m.req.frame.clock_hz == rates[i]);
            assert(m.port.state == S9_DDR_READY && m.consumed == n && m.metadata_reads == n);
            assert(m.req.frame.sample_count == m.req.request.length &&
                   m.req.frame.trigger_index == m.req.request.pretrigger && !m.req.frame.reserved);
            for (size_t j = 0; j < S9_LA_DEPTH; j++)
                assert(m.req.frame.samples[j] == (j < m.req.request.length ? WORD & masks[i] : 0));
        }
    }
    for (size_t i = 0; i < sizeof(fails)/sizeof(fails[0]); i++) {
        start(&m,fails[i],LANES_8,8);
        m.external = 1; m.req.request.divider = 0;
        m.req.request.trigger_mask &= m.req.request.channel_mask;
        m.req.request.trigger_value &= m.req.request.trigger_mask;
        memset(&m.req.frame, 0xa5, sizeof(m.req.frame));
        struct s9_la_frame previous = m.req.frame;
        assert(capture_external(&m) == S9_DDR_FAULT);
        assert(!memcmp(&m.req.frame, &previous, sizeof(previous)) && !m.consumed);
        if (i < 8) {
            assert(m.port.state == S9_DDR_NEEDS_REBOOT && !m.dest_writes && !m.lengths && (i == 7 || !m.running));
        } else {
            assert(m.port.state == S9_DDR_DMA_OWNED && m.lengths == 1 && !m.cancels);
        }
        unsigned int writes = m.writes, reads = m.reads;
        assert(capture_external(&m) == S9_DDR_FAULT && m.writes == writes && m.reads == reads);
    }
    start(&m,NEVER_SEALS,LANES_8,2);
    m.external = 1; m.req.request.divider = 0;
    m.req.request.trigger_mask &= m.req.request.channel_mask;
    m.req.request.trigger_value &= m.req.request.trigger_mask;
    assert(capture_external(&m) == S9_DDR_TRIGGER_TIMEOUT);
    assert(m.cancels == 1 && m.port.state == S9_DDR_READY && !m.metadata_reads && !m.lengths);
    m.scenario = SUCCESS;
    assert(capture_external(&m) == S9_DDR_OK && m.metadata_reads == 1);
    start(&m,SUCCESS,LANES_8,2);
    m.external = 1;
    assert(capture_external(&m) == S9_DDR_INVALID && !m.reads && !m.writes);
    m.req.request.divider = 0;
    assert(capture_external(&m) == S9_DDR_INVALID && !m.reads && !m.writes);
    assert(capture(&m) == S9_DDR_FAULT && m.reads == 1 && !m.writes);
    start(&m,SUCCESS,LANES_8,2);
    m.req.request.divider = 0;
    m.req.request.trigger_mask &= m.req.request.channel_mask;
    m.req.request.trigger_value &= m.req.request.trigger_mask;
    assert(capture_external(&m) == S9_DDR_FAULT && m.reads == 1 && !m.writes);
    puts("PASS: external GPIO ABI, sealed descriptors, HP32 DMA completion and fault ownership");
}

int main(void)
{
    struct model m;
    const uint32_t masks[] = {LANES_8, 0xf0f08007u, 0xf0ffffffu, ~0u};
    for (size_t i = 0; i < sizeof(masks)/sizeof(masks[0]); i++) {
        start(&m,SUCCESS,masks[i],i==3 ? 1024 : 3);
        m.req.frame.samples[1023] = ~0u;
        assert(capture(&m) == S9_DDR_OK);
        assert(m.req.frame.sample_count == m.req.request.length &&
               m.req.frame.trigger_index == m.req.request.pretrigger && !m.req.frame.reserved);
        for (size_t j = 0; j < S9_LA_DEPTH; j++)
            assert(m.req.frame.samples[j] == (j < m.req.request.length ? WORD & masks[i] : 0));
        assert(m.port.state == S9_DDR_READY && m.consumed == 1 && !m.in_flight);
        m.emitted = 0;
        assert(capture(&m) == S9_DDR_OK && m.consumed == 2 && m.lengths == 2);
    }
    for (enum scenario s = LATE_TRIGGER; s <= NEVER_SEALS; s++) {
        start(&m,s,LANES_8,2);
        /* A trigger seals at the end of the timeout window in the first case. */
        if (s == LATE_TRIGGER) m.time = UINT64_MAX - 249;
        assert(capture(&m) == S9_DDR_TRIGGER_TIMEOUT);
        assert(m.cancels == 1 && m.port.state == S9_DDR_READY && !m.dest_writes && !m.lengths && !m.published);
        m.scenario=SUCCESS;
        assert(capture(&m) == S9_DDR_OK);
    }
    for (enum scenario s = NO_CANCEL; s <= NO_IDLE; s++) {
        start(&m,s,LANES_8,2);
        m.req.frame.samples[0]=0xbadc0deu;
        assert(capture(&m) == S9_DDR_FAULT);
        assert(m.port.state != S9_DDR_READY && m.req.frame.samples[0] == 0xbadc0deu);
        if (s <= STALE_IOC) assert(!m.lengths && !m.dest_writes && !m.consumed);
        if (s == NO_COMPLETION || s == DMA_ERROR || s == DMA_NO_DRAIN || s == NO_IDLE)
            assert(m.port.state == S9_DDR_DMA_OWNED && !m.consumed && !m.cancels);
        if (s == WRONG_LENGTH) assert(!m.consumed);
        unsigned int writes=m.writes, reads=m.reads;
        assert(capture(&m) == S9_DDR_FAULT && m.writes == writes && m.reads == reads);
    }
    start(&m,SUCCESS,LANES_8,1);
    m.port.dma_base = ALLOC_ADDR+8u;
    assert(capture(&m) == S9_DDR_INVALID && !m.reads && !m.writes);
    m.port.dma_base = ALLOC_ADDR+1u;
    assert(capture(&m) == S9_DDR_INVALID && !m.reads && !m.writes);
    m.port.dma_base = 0xfffffff8u;
    assert(capture(&m) == S9_DDR_INVALID && !m.reads && !m.writes);
    m.port.dma_base = ALLOC_ADDR;
    m.req.request.length = 1025;
    assert(capture(&m) == S9_DDR_INVALID && !m.reads && !m.writes);
    external_tests();
    puts("PASS: Linux DDR sequencing, unpacking, cancellation, sticky faults and DMA buffer ownership");
}
