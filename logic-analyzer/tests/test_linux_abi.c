#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "s9_la_validate.h"

_Static_assert(sizeof(struct s9_la_request) == 32, "request layout");
_Static_assert(sizeof(struct s9_la_frame) == 4112, "frame layout");
_Static_assert(offsetof(struct s9_la_capture, frame.samples) == 48, "wire layout");
_Static_assert(sizeof(struct s9_la_capture) == 4144, "ioctl wire size");
_Static_assert(S9_LA_CAPTURE == 0xd0304c40UL, "compat ioctl capture encoding");
_Static_assert(S9_LA_CAPTURE_EXTERNAL == 0xd0304c42UL, "compat ioctl external capture encoding");
_Static_assert(S9_LA_RECOVER == 0x4c41UL, "compat ioctl recover encoding");

#define REJECT(field, value) do { \
    r = valid; r.field = (value); assert(!s9_la_request_valid(&r)); \
} while (0)

int main(void)
{
    const struct s9_la_request valid = {S9_LA_ABI, 1024, 1023, 65535,
        0x0f, 0x80, 0x80, 2000};
    struct s9_la_request r = valid;
    assert(s9_la_request_valid(&r)); /* Trigger may use channels excluded from output. */
    REJECT(abi, 0); REJECT(length, 0); REJECT(length, 1025);
    REJECT(pretrigger, 1024); REJECT(divider, 65536); REJECT(channel_mask, 0);
    REJECT(trigger_value, 0x81);
    REJECT(timeout_ms, 0); REJECT(timeout_ms, 2001);
    r = (struct s9_la_request){S9_LA_ABI, 1, 0, 0, ~0u, 0, 0, 1};
    assert(s9_la_request_valid(&r));
    puts("PASS: Linux ABI layout and capture bounds");
}
