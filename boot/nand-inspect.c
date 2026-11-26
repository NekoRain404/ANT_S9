/* RAM-only PID 1. No writable storage or MTD ioctl is used. */
#define _FILE_OFFSET_BITS 64
#include <fcntl.h>
#include <inttypes.h>
#include <mtd/mtd-user.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <unistd.h>

static unsigned attr(const char *path)
{
    FILE *f = fopen(path, "r");
    unsigned value = 0;
    if (!f) return 0;
    if (fscanf(f, "%u", &value) != 1) value = 0;
    fclose(f);
    return value;
}

static uint32_t be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 |
           (uint32_t)p[2] << 8 | p[3];
}

static int sample(int fd, const char *name, uint32_t offset, uint32_t max,
                  uint32_t expected_magic)
{
    uint8_t buf[16384];
    if (pread(fd, buf, 64, offset) != 64 || be32(buf) != expected_magic) {
        fprintf(stderr, "S9NAND %s: unreadable or unexpected header\n", name);
        return -1;
    }
    uint32_t length = max;
    if (expected_magic == 0xd00dfeed) length = be32(buf + 4);
    if (expected_magic == 0x27051956) {
        uint32_t size = be32(buf + 12);
        if (size > max - 64) return -1;
        length = size + 64;
    }
    if (length < 64 || length > max) return -1;
    uint32_t crc = UINT32_MAX;
    for (uint32_t pos = 0; pos < length;) {
        size_t n = length - pos;
        if (n > sizeof(buf)) n = sizeof(buf);
        if (pread(fd, buf, n, offset + pos) != (ssize_t)n) {
            perror(name);
            return -1;
        }
        for (size_t i = 0; i < n; ++i) {
            crc ^= buf[i];
            for (int bit = 0; bit < 8; ++bit)
                crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320U : 0);
        }
        pos += n;
    }
    printf("S9NAND %s offset=%08" PRIx32 " length=%" PRIu32
           " crc=%08" PRIx32 "\n", name, offset, length, ~crc);
    return 0;
}

static int inspect(void)
{
    int fd = open("/dev/mtd0ro", O_RDONLY | O_CLOEXEC);
    struct mtd_info_user mtd;
    unsigned strength = attr("/sys/class/mtd/mtd0/ecc_strength");
    unsigned step = attr("/sys/class/mtd/mtd0/ecc_step_size");
    if (fd < 0 || ioctl(fd, MEMGETINFO, &mtd) < 0) {
        perror("S9NAND MEMGETINFO");
        if (fd >= 0) close(fd);
        return -1;
    }
    printf("S9NAND size=%u erase=%u page=%u oob=%u writable=%u ECC=%u/%u\n",
           mtd.size, mtd.erasesize, mtd.writesize, mtd.oobsize,
           !!(mtd.flags & MTD_WRITEABLE), strength, step);
    int rc = -1;
    if (mtd.type == MTD_NANDFLASH && !(mtd.flags & MTD_WRITEABLE) &&
        mtd.size == 0x10000000 && mtd.erasesize == 0x20000 &&
        mtd.writesize == 2048 && mtd.oobsize == 64 && strength == 4 &&
        step == 512) {
        rc = sample(fd, "dtb", 0x01020000, 0x20000, 0xd00dfeed) |
             sample(fd, "uImage", 0x01100000, 0x800000, 0x27051956) |
             sample(fd, "ubi-ec", 0x02000000, 2048, 0x55424923);
    }
    close(fd);
    return rc;
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    if (mount("sysfs", "/sys", "sysfs", 0, NULL) < 0) perror("mount sysfs");
    if (mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) < 0) perror("mount devtmpfs");
    int console = open("/dev/console", O_RDWR | O_CLOEXEC);
    if (console >= 0) {
        for (int fd = STDIN_FILENO; fd <= STDERR_FILENO; ++fd)
            (void)dup2(console, fd);
        if (console > STDERR_FILENO) close(console);
    }
    puts("S9NAND read-only RAM probe");
    puts(inspect() == 0 ? "S9NAND samples complete" : "S9NAND inspection failed");
    for (;;) pause();
}
