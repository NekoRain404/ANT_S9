/* SPDX-License-Identifier: GPL-2.0 */
#ifndef S9_LA_VALIDATE_H
#define S9_LA_VALIDATE_H

#include "s9_la_uapi.h"

static inline int s9_la_request_valid(const struct s9_la_request *r)
{
    return r->abi == S9_LA_ABI && r->length && r->length <= S9_LA_DEPTH &&
           r->pretrigger < r->length && r->divider <= 65535u && r->channel_mask &&
           !(r->trigger_value & ~r->trigger_mask) &&
           r->timeout_ms && r->timeout_ms <= S9_LA_TIMEOUT_MAX_MS;
}

/* External profile is selected exclusively by enabled-lane count. The
 * capture and trigger must both observe the same enabled physical lanes.
 */
static inline int s9_la_external_request_valid(const struct s9_la_request *r)
{
    return s9_la_request_valid(r) && !r->divider && !(r->trigger_mask & ~r->channel_mask);
}

#endif
