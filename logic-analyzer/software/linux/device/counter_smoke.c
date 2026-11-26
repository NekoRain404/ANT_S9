// SPDX-License-Identifier: GPL-2.0
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include "s9_la_counter_test.h"

static int smoke(int fd)
{
    static const struct s9_la_request configs[] = {
        {S9_LA_ABI, 1, 0, 0, ~0u, 0xff, 0x3a, 1000},
        {S9_LA_ABI, S9_LA_DEPTH, S9_LA_DEPTH - 1, 1, ~0u, 0, 0, 1000},
        {S9_LA_ABI, 32, 13, 1, ~0u, 0xfe, 0xa4, 1000},
    };
    struct s9_la_capture packet = {};
    int other = open(S9_LA_DEVICE, O_RDWR | O_CLOEXEC);

    if (other >= 0 || errno != EBUSY) {
        if (other >= 0)
            close(other);
        fputs("FAIL: second open not denied with EBUSY\n", stderr);
        return 1;
    }
    if (ioctl(fd, S9_LA_CAPTURE, &packet) != -1 || errno != EINVAL) {
        fputs("FAIL: empty request not denied with EINVAL\n", stderr);
        return 1;
    }
    for (unsigned i = 0; i < sizeof(configs)/sizeof(configs[0]); i++) {
        enum s9_la_frame_result why;

        packet.request = configs[i];
        if (ioctl(fd, S9_LA_CAPTURE, &packet) < 0) {
            perror("capture ioctl");
            return 1;
        }
        why = s9_la_counter_check(&configs[i], &packet);
        if (why != S9_LA_FRAME_OK) {
            fprintf(stderr, "FAIL: capture %u mismatch (code %d)\n", i + 1, why);
            return 1;
        }
        printf("PASS: %u words, trigger %u, divider %u, FCLK0 %u Hz\n",
               packet.frame.sample_count, packet.frame.trigger_index,
               packet.request.divider, packet.frame.clock_hz);
    }
    return 0;
}

int main(int argc, char **argv)
{
    int fd, result;

    if (argc != 1 && (argc != 2 || strcmp(argv[1], "--recover"))) {
        fprintf(stderr, "Usage: %s [--recover]\n", argv[0]);
        return 2;
    }
    fd = open(S9_LA_DEVICE, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        perror(S9_LA_DEVICE);
        return 1;
    }
    if (argc == 2 && ioctl(fd, S9_LA_RECOVER, 0) < 0) {
        if (errno != EALREADY) {
            perror("recover ioctl");
            close(fd);
            return 1;
        }
        puts("Recovery not needed");
    }
    result = smoke(fd);
    close(fd);
    if (!result)
        puts("S9_LA_HARDWARE_PASS");
    return result;
}
