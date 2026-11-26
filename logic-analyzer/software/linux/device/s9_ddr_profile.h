/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef S9_DDR_PROFILE_H
#define S9_DDR_PROFILE_H

#include "s9_ddr_transaction.h"
#include "s9_la_validate.h"

/* These are selected at compile time for the kernel device, never by ioctl. */
static inline int s9_ddr_ioctl_matches(int external, unsigned int command)
{
    return command == (external ? S9_LA_CAPTURE_EXTERNAL : S9_LA_CAPTURE);
}

static inline int s9_ddr_request_valid(int external, const struct s9_la_request *request)
{
    return external ? s9_la_external_request_valid(request) : s9_la_request_valid(request);
}

static inline int s9_ddr_cold_signature_matches(int external, uint32_t status)
{
    return status == (external ? S9_DDR_EXTERNAL_SIGNATURE : S9_DDR_SIGNATURE);
}

static inline int s9_ddr_dma_fresh_halted(uint32_t dma_status)
{
    const uint32_t mask = S9_DDR_DMA_HALTED | S9_DDR_DMA_IDLE | S9_DDR_DMA_ERRORS | S9_DDR_DMA_IRQS;

    return (dma_status & mask) == S9_DDR_DMA_HALTED;
}

#endif
