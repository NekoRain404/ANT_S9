/* SPDX-License-Identifier: GPL-2.0 */
#ifndef S9_LA_COUNTER_TEST_H
#define S9_LA_COUNTER_TEST_H

#include <string.h>
#include "s9_la_validate.h"

/* Full-output-mask internal-counter frames only. */
enum s9_la_frame_result {
    S9_LA_FRAME_OK, S9_LA_BAD_HEADER, S9_LA_BAD_TRIGGER, S9_LA_BAD_SEQUENCE,
    S9_LA_BAD_PADDING,
};

static inline enum s9_la_frame_result
s9_la_counter_check(const struct s9_la_request *r, const struct s9_la_capture *packet)
{
    const struct s9_la_frame *f = &packet->frame;
    if (!s9_la_request_valid(r) || r->channel_mask != ~0u ||
        memcmp(r, &packet->request, sizeof(*r)) || f->clock_hz < S9_LA_FCLK_MIN_HZ ||
        f->clock_hz > S9_LA_FCLK_MAX_HZ || f->reserved ||
        f->sample_count != r->length || f->trigger_index != r->pretrigger)
        return S9_LA_BAD_HEADER;
    if ((f->samples[f->trigger_index] & r->trigger_mask) != r->trigger_value)
        return S9_LA_BAD_TRIGGER;
    for (unsigned i = 1; i < f->sample_count; i++)
        if (f->samples[i] - f->samples[i - 1] != r->divider + 1u)
            return S9_LA_BAD_SEQUENCE;
    for (unsigned i = f->sample_count; i < S9_LA_DEPTH; i++)
        if (f->samples[i])
            return S9_LA_BAD_PADDING;
    return S9_LA_FRAME_OK;
}

#endif
