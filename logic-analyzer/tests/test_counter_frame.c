#include <assert.h>
#include <stdio.h>
#include "s9_la_counter_test.h"

int main(void)
{
    const struct s9_la_request r = {S9_LA_ABI, 3, 1, 1, ~0u, 1, 1, 100};
    const struct s9_la_capture good = {r, {50000000, 1, 3, 0, {~0u, 1, 3}}};
    struct s9_la_capture p = good;

    assert(s9_la_counter_check(&r, &p) == S9_LA_FRAME_OK);
    p = good; p.frame.clock_hz = 0;
    assert(s9_la_counter_check(&r, &p) == S9_LA_BAD_HEADER);
    p = good; p.request.divider++;
    assert(s9_la_counter_check(&r, &p) == S9_LA_BAD_HEADER);
    p = good; p.frame.trigger_index = 0;
    assert(s9_la_counter_check(&r, &p) == S9_LA_BAD_HEADER);
    p = good; p.frame.samples[1] = 2;
    assert(s9_la_counter_check(&r, &p) == S9_LA_BAD_TRIGGER);
    p = good; p.frame.samples[2] = 4;
    assert(s9_la_counter_check(&r, &p) == S9_LA_BAD_SEQUENCE);
    p = good; p.frame.samples[3] = 1;
    assert(s9_la_counter_check(&r, &p) == S9_LA_BAD_PADDING);
    puts("PASS: internal counter metadata, wrapped deltas, trigger and padding");
}
