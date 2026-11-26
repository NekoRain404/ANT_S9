/* Minimal PID 1 for a nondestructive, SD-less Linux hardware smoke test. */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/gpio.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <unistd.h>

static void dump(const char *path)
{
    char buf[512];
    ssize_t n;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return;
    printf("--- %s ---\n", path);
    while ((n = read(fd, buf, sizeof(buf))) > 0)
        fwrite(buf, 1, n, stdout);
    close(fd);
}

static int counter_gpio(void)
{
    DIR *dir = opendir("/dev");
    if (!dir) return -1;
    struct dirent *entry;
    int lines = -1;
    while ((entry = readdir(dir))) {
        if (strncmp(entry->d_name, "gpiochip", 8)) continue;
        int chip = openat(dirfd(dir), entry->d_name, O_RDONLY);
        if (chip < 0) continue;
        struct gpiochip_info info = {0};
        if (ioctl(chip, GPIO_GET_CHIPINFO_IOCTL, &info) == 0 &&
            info.lines == 64 && strstr(info.label, "41200000.gpio")) {
            struct gpio_v2_line_request req = {0};
            req.config.flags = GPIO_V2_LINE_FLAG_INPUT;
            req.num_lines = 64;
            for (unsigned i = 0; i < req.num_lines; ++i) req.offsets[i] = i;
            snprintf(req.consumer, sizeof(req.consumer), "s9-clock-probe");
            if (ioctl(chip, GPIO_V2_GET_LINE_IOCTL, &req) == 0)
                lines = req.fd;
            else perror("requesting AXI GPIO inputs");
        }
        close(chip);
        if (lines >= 0) break;
    }
    closedir(dir);
    return lines;
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    /* All mounts are virtual. Never mount or modify any storage device. */
    if (mount("proc", "/proc", "proc", 0, NULL)) perror("mount proc");
    if (mount("sysfs", "/sys", "sysfs", 0, NULL)) perror("mount sysfs");
    if (mount("devtmpfs", "/dev", "devtmpfs", 0, NULL)) perror("mount devtmpfs");
    /* Explicitly reopen the serial console after mounting /dev. Keep a
     * kernel-ring marker for diagnostics even if UART output is lost. */
    int kmsg = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (kmsg >= 0) dprintf(kmsg, "<7>S9 RAM probe: PID 1 reached main\n");
    int console = open("/dev/console", O_RDWR);
    if (console >= 0) {
        for (int fd = STDIN_FILENO; fd <= STDERR_FILENO; ++fd)
            if (dup2(console, fd) < 0) perror("dup2 console");
        if (console > STDERR_FILENO) close(console);
    } else if (kmsg >= 0) {
        dprintf(kmsg, "<3>S9 RAM probe: cannot open console: %s\n", strerror(errno));
    }
    puts("S9 RAM probe: userspace reached; no disks mounted");
    dump("/proc/version");
    dump("/proc/partitions");
    dump("/proc/mtd");
    dump("/proc/net/dev");
    dump("/sys/class/net/eth0/address");
    int lines = counter_gpio();
    if (lines >= 0) {
        for (int i = 0; i < 4; ++i) {
            struct gpio_v2_line_values val = { .mask = UINT64_MAX };
            if (ioctl(lines, GPIO_V2_LINE_GET_VALUES_IOCTL, &val)) {
                perror("reading AXI GPIO inputs");
                break;
            }
            printf("PL counters: Y2=%" PRIu32 " Y3=%" PRIu32 "\n",
                   (uint32_t)val.bits, (uint32_t)(val.bits >> 32));
            sleep(2);
        }
        close(lines);
    }
    if (kmsg >= 0) {
        dprintf(kmsg, "<7>S9 RAM probe: entering serial command loop\n");
        close(kmsg);
    }
    /* This is not a shell: only a fixed ping can run from the serial port. */
    struct pollfd input = { .fd = STDIN_FILENO, .events = POLLIN };
    for (;;) {
        puts("S9 RAM probe: complete; safe to power-cycle");
        int ready = poll(&input, 1, 4000);
        if (ready == 0 || (ready < 0 && errno == EINTR)) continue;
        char line[32];
        if (ready < 0 || !fgets(line, sizeof(line), stdin)) break;
        if (!strcmp(line, "ping\n")) puts("S9 RAM probe: pong");
    }
    for (;;) pause();
}
