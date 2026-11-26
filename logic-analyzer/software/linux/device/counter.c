// SPDX-License-Identifier: GPL-2.0
#include <crypto/sha2.h>
#include <linux/capability.h>
#include <linux/clk.h>
#include <linux/clk-provider.h>
#include <linux/compat.h>
#include <linux/delay.h>
#include <linux/fpga/fpga-mgr.h>
#include <linux/fs.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/ktime.h>
#include <linux/mfd/syscon.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/regmap.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/vmalloc.h>

#include "la_mmio.h"
#include "s9_la_validate.h"

#define LA_WINDOW_SIZE 0x90000u
#define SLCR_FPGA_RST_CTRL 0x240
#define SLCR_LVL_SHFTR_EN 0x900
#define FPGA_SLCR_MASK 0xfu
#define FCLK0_INDEX 15

extern const u8 s9_la_pcap_start[], s9_la_pcap_end[];
/* Exact Bootgen conversion of the implemented internal-counter image. */
static const u8 pcap_sha256[SHA256_DIGEST_SIZE] = {
    0x9f, 0xcf, 0x19, 0x87, 0x6d, 0x5d, 0x08, 0x29,
    0x67, 0xd9, 0x1e, 0x13, 0x8f, 0x32, 0x9c, 0x0b,
    0x42, 0xbd, 0xa8, 0x07, 0x31, 0x27, 0x01, 0xe2,
    0xb7, 0xc1, 0xf1, 0x39, 0x89, 0xbe, 0x72, 0xcd,
};

static struct fpga_manager *manager;
static struct regmap *slcr;
static struct clk *fclk;
static void __iomem *window;
static unsigned long boot_hz, capture_hz;
static bool clock_exclusive, clock_enabled, pl_touched, needs_recovery;
static bool replace_factory;
module_param(replace_factory, bool, 0400);
MODULE_PARM_DESC(replace_factory,
                 "allow volatile replacement of the audited factory PL (require deploy preflight)");
static atomic_t opened = ATOMIC_INIT(0);
static DEFINE_MUTEX(operation);

static u32 read_mmio(void *ctx, u32 address)
{
    return readl(window + (address - LA_ARM));
}

static void write_mmio(void *ctx, u32 address, u32 val)
{
    writel(val, window + (address - LA_ARM));
}

static u64 now_us(void *ctx)
{
    return ktime_to_us(ktime_get());
}

static void wait_poll(void *ctx)
{
    usleep_range(50, 100);
}

static const struct la_io mmio = {
    .read32 = read_mmio, .write32 = write_mmio, .now_us = now_us,
    .pause = wait_poll,
};

static int check_fabric(void)
{
    unsigned int reset, shifters;
    int ret;

    if (manager->state != FPGA_MGR_STATE_OPERATING || !__clk_is_enabled(fclk) ||
        clk_get_rate(fclk) != capture_hz)
        return -EIO;
    ret = regmap_read(slcr, SLCR_FPGA_RST_CTRL, &reset);
    if (ret)
        return ret;
    ret = regmap_read(slcr, SLCR_LVL_SHFTR_EN, &shifters);
    if (ret)
        return ret;
    if ((reset & FPGA_SLCR_MASK) || (shifters & FPGA_SLCR_MASK) != FPGA_SLCR_MASK)
        return -EIO;
    return 0;
}

/* Caller owns the manager lock in this task. Never load caller-supplied data. */
static int program_counter(void)
{
    struct fpga_image_info info = {};
    size_t size = s9_la_pcap_end - s9_la_pcap_start;
    u8 digest[SHA256_DIGEST_SIZE];
    int ret;

    if (!size || (size & 3))
        return -EINVAL;
    sha256(s9_la_pcap_start, size, digest);
    if (memcmp(digest, pcap_sha256, sizeof(digest)))
        return -EBADMSG;
    /* FPGA manager requires a buffer convertible to pages for PCAP SG DMA.
     * ARM module .rodata is not necessarily in the regular vmalloc range.
     */
    info.buf = vmalloc(size);
    if (!info.buf)
        return -ENOMEM;
    memcpy((void *)info.buf, s9_la_pcap_start, size);
    info.count = size;
    if (!__clk_is_enabled(fclk) || clk_get_rate(fclk) != capture_hz) {
        vfree(info.buf);
        return -EIO;
    }
    pl_touched = true;
    ret = fpga_mgr_load(manager, &info);
    vfree(info.buf);
    if (ret)
        return ret;
    usleep_range(1000, 2000); /* Synchronized resets in the known design. */
    return check_fabric();
}

static int probe_counter(void)
{
    struct la_config one = {.length = 1, .channel_mask = ~0u};
    u32 word;

    return la_capture(&mmio, &one, &word, 1, 100000) == LA_OK ? 0 : -EIO;
}

static int capture_frame(struct s9_la_capture *packet)
{
    const struct s9_la_request *r = &packet->request;
    struct la_config cfg = {
        .length = r->length, .pretrigger = r->pretrigger, .divider = r->divider,
        .channel_mask = r->channel_mask, .trigger_mask = r->trigger_mask,
        .trigger_value = r->trigger_value,
    };
    enum la_result result;
    int ret;

    if (needs_recovery)
        return -EIO;
    ret = check_fabric();
    if (ret) {
        needs_recovery = true;
        return ret;
    }
    result = la_capture(&mmio, &cfg, packet->frame.samples,
                        S9_LA_DEPTH, (u64)r->timeout_ms * 1000u);
    if (result != LA_OK) {
        needs_recovery = true;
        if (result == LA_TIMEOUT || result == LA_RESET_TIMEOUT)
            return -ETIMEDOUT;
        return -EIO;
    }
    packet->frame.clock_hz = capture_hz;
    packet->frame.sample_count = cfg.length;
    packet->frame.trigger_index = cfg.pretrigger;
    return 0;
}

static long counter_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
    void __user *user = (void __user *)arg;
    struct s9_la_capture *packet = NULL;
    int ret;

    if (cmd == S9_LA_RECOVER) {
        if (!capable(CAP_SYS_ADMIN))
            return -EPERM;
    } else if (cmd != S9_LA_CAPTURE) {
        return -ENOTTY;
    }
    if (!mutex_trylock(&operation))
        return -EBUSY;
    if (cmd == S9_LA_CAPTURE) {
        packet = kzalloc(sizeof(*packet), GFP_KERNEL);
        if (!packet) {
            ret = -ENOMEM;
            goto unlock;
        }
        if (copy_from_user(&packet->request, user, sizeof(packet->request))) {
            ret = -EFAULT;
            goto unlock;
        }
        if (!s9_la_request_valid(&packet->request)) {
            ret = -EINVAL;
            goto unlock;
        }
    } else if (!needs_recovery) {
        ret = -EALREADY;
        goto unlock;
    }
    ret = fpga_mgr_lock(manager);
    if (ret)
        goto unlock;
    if (packet) {
        ret = capture_frame(packet);
    } else {
        ret = program_counter();
        if (!ret)
            ret = probe_counter();
        needs_recovery = ret != 0;
        if (ret)
            pr_err("s9-la: recovery failed (%d); normal NAND reboot required if it persists\n", ret);
    }
    fpga_mgr_unlock(manager);
    if (!ret && packet && copy_to_user(user, packet, sizeof(*packet)))
        ret = -EFAULT;
unlock:
    kfree(packet);
    mutex_unlock(&operation);
    return ret;
}

static int counter_open(struct inode *node, struct file *file)
{
    int ret;

    if (!(file->f_mode & FMODE_READ) || !(file->f_mode & FMODE_WRITE))
        return -EACCES;
    if (atomic_cmpxchg(&opened, 0, 1))
        return -EBUSY;
    ret = nonseekable_open(node, file);
    if (ret)
        atomic_set(&opened, 0);
    return ret;
}

static int counter_release(struct inode *node, struct file *file)
{
    atomic_set(&opened, 0);
    return 0;
}

static const struct file_operations counter_fops = {
    .owner = THIS_MODULE,
    .open = counter_open,
    .release = counter_release,
    .unlocked_ioctl = counter_ioctl,
#ifdef CONFIG_COMPAT
    .compat_ioctl = compat_ptr_ioctl,
#endif
};

static struct miscdevice counter_dev = {
    .minor = MISC_DYNAMIC_MINOR,
    .name = "s9-la-counter",
    .mode = 0600,
    .fops = &counter_fops,
};

static int setup_clock(void)
{
    struct of_phandle_args spec = {.args_count = 1, .args = {FCLK0_INDEX}};
    int ret;

    spec.np = of_find_compatible_node(NULL, NULL, "xlnx,ps7-clkc");
    if (!spec.np)
        return -ENODEV;
    fclk = of_clk_get_from_provider(&spec);
    of_node_put(spec.np);
    if (IS_ERR(fclk))
        return PTR_ERR(fclk);
    boot_hz = clk_get_rate(fclk);
    /* The approved DTB has no boot FCLK0 user. Do not retime a live fabric. */
    if (!boot_hz || __clk_is_enabled(fclk))
        return -EBUSY;
    ret = clk_set_rate_exclusive(fclk, LA_CLOCK_HZ);
    if (ret)
        return ret;
    clock_exclusive = true;
    capture_hz = clk_get_rate(fclk);
    if (capture_hz < S9_LA_FCLK_MIN_HZ || capture_hz > S9_LA_FCLK_MAX_HZ) {
        pr_err("s9-la: FCLK0 rounded to unsupported %lu Hz\n", capture_hz);
        return -ERANGE;
    }
    ret = clk_prepare_enable(fclk);
    if (!ret)
        clock_enabled = true;
    return ret;
}

static void release_resources(void)
{
    if (window)
        iounmap(window);
    if (!IS_ERR_OR_NULL(fclk)) {
        if (clock_enabled)
            clk_disable_unprepare(fclk);
        if (clock_exclusive) {
            if (clk_set_rate(fclk, boot_hz))
                pr_warn("s9-la: could not restore inactive FCLK0 rate\n");
            clk_rate_exclusive_put(fclk);
        }
        clk_put(fclk);
    }
    fpga_mgr_put(manager);
    release_mem_region(LA_ARM, LA_WINDOW_SIZE);
}

static int __init counter_init(void)
{
    struct device_node *np;
    int ret;

    static_assert(S9_LA_DEPTH == LA_MAX_SAMPLES);
    static_assert(sizeof(struct s9_la_capture) == 4144);
    if (!of_machine_is_compatible("bitmain,antminer-s9-debian-nand"))
        return -ENODEV;
    slcr = syscon_regmap_lookup_by_compatible("xlnx,zynq-slcr");
    if (IS_ERR(slcr))
        return PTR_ERR(slcr);
    np = of_find_compatible_node(NULL, NULL, "xlnx,zynq-devcfg-1.0");
    if (!np)
        return -ENODEV;
    manager = of_fpga_mgr_get(np);
    of_node_put(np);
    if (IS_ERR(manager))
        return PTR_ERR(manager);
    if (!request_mem_region(LA_ARM, LA_WINDOW_SIZE, "s9-la-counter")) {
        fpga_mgr_put(manager);
        return -EBUSY;
    }
    ret = fpga_mgr_lock(manager);
    if (ret)
        goto fail;
    if (manager->state != FPGA_MGR_STATE_UNKNOWN &&
        (!replace_factory || manager->state != FPGA_MGR_STATE_OPERATING)) {
        ret = -EBUSY;
        goto unlock;
    }
    ret = setup_clock();
    if (ret)
        goto unlock;
    ret = program_counter();
    if (ret)
        goto unlock;
    pr_info("s9-la: configured known internal counter via PCAP, FCLK0=%lu Hz\n", capture_hz);
    window = ioremap(LA_ARM, LA_WINDOW_SIZE);
    if (!window) {
        ret = -ENOMEM;
        goto unlock;
    }
    ret = probe_counter();
unlock:
    fpga_mgr_unlock(manager);
    if (ret)
        goto fail;
    ret = misc_register(&counter_dev);
    if (ret)
        goto fail;
    pr_info("s9-la: AXI probe passed; /dev/s9-la-counter ready\n");
    return 0;
fail:
    pr_err("s9-la: start failed (%d)%s\n", ret,
           pl_touched ? "; normal NAND reboot before any retry" : " before PL programming");
    release_resources();
    return ret;
}

/* This NAND kernel intentionally cannot unload modules. Never leave a live
 * analyzer with a disabled AXI clock through an unload on another kernel.
 */
module_init(counter_init);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("ANT S9 exact-image PCAP and bounded internal logic-analyzer capture");
