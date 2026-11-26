// SPDX-License-Identifier: GPL-2.0-only
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include "s9_ddr_transaction.h"
#include "s9_la_counter_test.h"

static int expect_rejected(int fd, unsigned long op, struct s9_la_capture *packet, int error)
{
    const struct s9_la_capture before = *packet;

    if (ioctl(fd, op, packet) != -1 || errno != error ||
        memcmp(&before, packet, sizeof(before))) {
        fprintf(stderr, "FAIL: ioctl %#lx did not preserve buffer and return errno %d\n", op, error);
        return 1;
    }
    return 0;
}

static int check_sparse(const struct s9_la_request *r, const struct s9_la_capture *packet)
{
    const struct s9_la_frame *f = &packet->frame;
    const unsigned low_mask = 0xffu;

    if ((r->channel_mask & low_mask) != low_mask || memcmp(r, &packet->request, sizeof(*r)) ||
        f->clock_hz < S9_LA_FCLK_MIN_HZ || f->clock_hz > S9_LA_FCLK_MAX_HZ ||
        f->reserved || f->sample_count != r->length || f->trigger_index != r->pretrigger ||
        (f->samples[f->trigger_index] & r->trigger_mask) != r->trigger_value)
        return 1;
    for (unsigned i = 0; i < f->sample_count; i++) {
        if (f->samples[i] & ~r->channel_mask)
            return 1;
        if (i && ((f->samples[i] - f->samples[i - 1]) & low_mask) != (r->divider + 1u))
            return 1;
    }
    for (unsigned i = f->sample_count; i < S9_LA_DEPTH; i++)
        if (f->samples[i])
            return 1;
    return 0;
}

static int run_frame(int fd, const struct s9_la_request *r)
{
    struct s9_la_capture packet;

    memset(&packet, 0xa5, sizeof(packet));
    packet.request = *r;
    if (ioctl(fd, S9_LA_CAPTURE, &packet) < 0) {
        perror("DDR capture ioctl");
        return 1;
    }
    if (r->channel_mask == ~0u ? s9_la_counter_check(r, &packet) != S9_LA_FRAME_OK :
         check_sparse(r, &packet)) {
        fprintf(stderr, "FAIL: count=%u mask=%08x payload mismatch\n", r->length, r->channel_mask);
        return 1;
    }
    printf("PASS: count=%u mask=%08x trigger=%u divider=%u FCLK0=%u Hz\n",
           r->length, r->channel_mask, r->pretrigger, r->divider, packet.frame.clock_hz);
    return 0;
}

static int smoke(int fd)
{
    static const struct s9_la_request configs[] = {
        {S9_LA_ABI, 35, 13, 1, 0x000015ffu, 0x1fe, 0xa4, 1000},
        {S9_LA_ABI, 33, 11, 0, 0x0155aaffu, 0xff, 0x3a, 1000},
        {S9_LA_ABI, S9_LA_DEPTH, S9_LA_DEPTH - 1, 1, ~0u, 0, 0, 1000},
        {S9_LA_ABI, S9_LA_DEPTH, 0, 0, ~0u, 0xff, 0xa5, 1000},
    };
    struct s9_la_capture packet = {};
    int other = open(S9_DDR_DEVICE, O_RDWR | O_CLOEXEC);

    if (other >= 0 || errno != EBUSY) {
        if (other >= 0)
            close(other);
        fputs("FAIL: second open not rejected with EBUSY\n", stderr);
        return 1;
    }
    if (expect_rejected(fd, S9_LA_CAPTURE, &packet, EINVAL) ||
        expect_rejected(fd, S9_LA_RECOVER, &packet, ENOTTY))
        return 1;
    memset(&packet, 0xa5, sizeof(packet));
    /* This window takes >1 s at the slow divider. The 20 ms deadline proves
     * CANCEL leaves the initial channel untouched without relying on phase.
     */
    packet.request = (struct s9_la_request){S9_LA_ABI, S9_LA_DEPTH, 0, 65535u, ~0u, 0, 0, 20};
    if (expect_rejected(fd, S9_LA_CAPTURE, &packet, ETIMEDOUT))
        return 1;
    puts("PASS: capture canceled before DMA; retry permitted");
    for (unsigned count = 1; count <= 8; count++) {
        struct s9_la_request short_frame = {S9_LA_ABI, count, 0, 0, 0xff, 0xff, 0xa5, 1000};

        if (run_frame(fd, &short_frame))
            return 1;
    }
    for (unsigned i = 0; i < sizeof(configs)/sizeof(configs[0]); i++)
        if (run_frame(fd, &configs[i]))
            return 1;
    return 0;
}

int main(void)
{
    int fd = open(S9_DDR_DEVICE, O_RDWR | O_CLOEXEC);
    int status;

    if (fd < 0) {
        perror(S9_DDR_DEVICE);
        return 1;
    }
    status = smoke(fd);
    close(fd);
    if (!status)
        puts("S9_LA_DDR_HARDWARE_PASS");
    return status;
}
