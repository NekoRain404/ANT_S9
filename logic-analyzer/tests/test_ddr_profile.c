/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <stdio.h>

#include "s9_ddr_profile.h"

int main(void)
{
    const struct s9_la_request sparse = {S9_LA_ABI, 32, 7, 0,
        0x80000001u, 0x80000000u, 0x80000000u, 100};
    struct s9_la_request r = sparse;

    assert(s9_ddr_ioctl_matches(0, S9_LA_CAPTURE));
    assert(!s9_ddr_ioctl_matches(0, S9_LA_CAPTURE_EXTERNAL));
    assert(s9_ddr_ioctl_matches(1, S9_LA_CAPTURE_EXTERNAL));
    assert(!s9_ddr_ioctl_matches(1, S9_LA_CAPTURE));
    assert(!s9_ddr_ioctl_matches(1, S9_LA_RECOVER));
    assert(!s9_ddr_ioctl_matches(0, S9_LA_RECOVER));

    assert(s9_ddr_request_valid(1, &r));
    r.divider = 1;
    assert(s9_ddr_request_valid(0, &r));
    assert(!s9_ddr_request_valid(1, &r));
    r = sparse;
    r.channel_mask = 1;
    assert(s9_ddr_request_valid(0, &r)); /* Internal trigger stays independent. */
    assert(!s9_ddr_request_valid(1, &r));
    r = sparse;
    r.timeout_ms = S9_LA_TIMEOUT_MAX_MS + 1;
    assert(!s9_ddr_request_valid(1, &r));
    r = sparse;
    r.trigger_value |= 2u;
    assert(!s9_ddr_request_valid(1, &r));

    assert(s9_ddr_cold_signature_matches(0, S9_DDR_SIGNATURE));
    assert(s9_ddr_cold_signature_matches(1, S9_DDR_EXTERNAL_SIGNATURE));
    assert(!s9_ddr_cold_signature_matches(1, S9_DDR_SIGNATURE));
    assert(!s9_ddr_cold_signature_matches(0, S9_DDR_EXTERNAL_SIGNATURE));
    assert(!s9_ddr_cold_signature_matches(1, S9_DDR_EXTERNAL_SIGNATURE | 0x80u));
    assert(!s9_ddr_cold_signature_matches(1, S9_DDR_EXTERNAL_SIGNATURE | 1u));
    assert(s9_ddr_dma_fresh_halted(S9_DDR_DMA_HALTED));
    assert(!s9_ddr_dma_fresh_halted(S9_DDR_DMA_IDLE));
    assert(!s9_ddr_dma_fresh_halted(S9_DDR_DMA_HALTED | S9_DDR_DMA_IOC));
    assert(!s9_ddr_dma_fresh_halted(S9_DDR_DMA_HALTED | S9_DDR_DMA_ERRORS));
    puts("PASS: separate capture ioctls, request bounds and cold-reset signatures");
}
