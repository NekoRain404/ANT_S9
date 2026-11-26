#include "la_mmio.h"
#include "xil_io.h"
#include "xil_printf.h"
#include "xiltimer.h"
#include "xtimer_config.h"

#define ZYNQ_GLOBAL_TIMER_CONTROL 0xf8f00208u

static uint32_t read_mmio(void *ctx, uint32_t addr)
{
    (void)ctx;
    return Xil_In32(addr);
}

static void write_mmio(void *ctx, uint32_t addr, uint32_t value)
{
    (void)ctx;
    Xil_Out32(addr, value);
    dsb();
}

static uint64_t now_us(void *ctx)
{
    (void)ctx;
    XTime ticks;
    const uint64_t ticks_per_sec = COUNTS_PER_SECOND;
    XTime_GetTime(&ticks);
    return (ticks / ticks_per_sec) * 1000000ULL +
           ((ticks % ticks_per_sec) * 1000000ULL) / ticks_per_sec;
}

static void pause_poll(void *ctx) { (void)ctx; }

static int start_timer(void)
{
    /* Start the BSP's Cortex-A9 global timer without entering its sleep loop. */
    Xil_Out32(ZYNQ_GLOBAL_TIMER_CONTROL, 1);
    dsb();
    XTime start, now;
    XTime_GetTime(&start);
    for (unsigned i = 0; i < 10000; ++i) {
        XTime_GetTime(&now);
        if (now != start)
            return 1;
    }
    return 0;
}
static uint32_t data[LA_MAX_SAMPLES];

int main(void)
{
    const struct la_io io = {NULL, read_mmio, write_mmio, now_us, pause_poll, 5000000};
    const struct la_config configs[] = {
        {.length = 1, .channel_mask = UINT32_MAX, .trigger_mask = 0xff, .trigger_value = 0x3a},
        {.length = LA_MAX_SAMPLES, .pretrigger = LA_MAX_SAMPLES - 1,
         .divider = 1, .channel_mask = UINT32_MAX},
        {.length = 32, .pretrigger = 13, .divider = 1, .channel_mask = UINT32_MAX,
         .trigger_mask = 0xfe, .trigger_value = 0xa4},
    };
    xil_printf("ANT S9 internal-counter analyzer smoke test\r\n");
    if (!start_timer()) {
        xil_printf("FAIL: global timer did not advance\r\n");
        return 1;
    }
    for (unsigned test = 0; test < sizeof configs / sizeof configs[0]; ++test) {
        const struct la_config *cfg = &configs[test];
        enum la_result status = la_capture(&io, cfg, data, LA_MAX_SAMPLES, 1000000);
        if (status != LA_OK) {
            xil_printf("FAIL: capture %u code %u\r\n", test, (unsigned)status);
            return 1;
        }
        if ((data[cfg->pretrigger] & cfg->trigger_mask) != cfg->trigger_value) {
            xil_printf("FAIL: trigger at sample %u not found in capture %u\r\n",
                       (unsigned)cfg->pretrigger, test);
            return 1;
        }
        for (unsigned i = 1; i < cfg->length; ++i) {
            if (data[i] - data[i - 1] != (uint32_t)cfg->divider + 1u) {
                xil_printf("FAIL: counter discontinuity at %u\r\n", i);
                return 1;
            }
        }
    }
    xil_printf("PASS: 1/1024/32 words, trigger placement, full pretrigger and divided counter\r\n");
    return 0;
}
