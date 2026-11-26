// SPDX-License-Identifier: GPL-2.0-only
#include <crypto/sha2.h>
#include <linux/clk.h>
#include <linux/clk-provider.h>
#include <linux/compat.h>
#include <linux/delay.h>
#include <linux/dma-map-ops.h>
#include <linux/dma-mapping.h>
#include <linux/fpga/fpga-mgr.h>
#include <linux/fs.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/ktime.h>
#include <linux/mfd/syscon.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/vmalloc.h>

#include "s9_ddr_profile.h"

#if !defined(CONFIG_ARCH_ZYNQ) || defined(CONFIG_MODULE_UNLOAD) || defined(CONFIG_PM_SLEEP) || \
    defined(CONFIG_SWIOTLB) || defined(CONFIG_IOMMU_SUPPORT) || defined(CONFIG_XEN) || \
    defined(CONFIG_OF_OVERLAY)
#error "DDR prototype requires the audited direct-DMA NAND kernel without module unload or sleep"
#endif

#define FCLK0_INDEX 15
#define SLCR_FPGA_RST_CTRL 0x240
#define SLCR_LVL_SHFTR_EN 0x900
#define SLCR_BOOT_MODE 0x25c
#define NAND_BOOT 4u
#define PL_MASK 0xfu
/* AMD Zynq-7000 PS7 AFI0 Write Channel Control (Vivado sw_param.xml). */
#define HP0_WRCHAN_CTRL 0xf8008014u
#define HP0_32BIT BIT(0)
#define HP0_RELEASE_RESERVED BIT(5)
#define DMA_MASK DMA_BIT_MASK(29)
#define FIFO_WINDOW_SIZE 0x90000u

extern const u8 s9_ddr_pcap_start[], s9_ddr_pcap_end[];
#ifdef S9_LA_DDR_EXTERNAL
#define NAME "s9-la-external"
#define IS_EXTERNAL 1
/* Empty payload, intentionally unpinned. No external artifact has passed
 * the electrical gate. Do not replace this with runtime firmware loading.
 */
static const u8 pcap_sha256[SHA256_DIGEST_SIZE];
#else
#define NAME "s9-la-ddr"
#define IS_EXTERNAL 0
static const u8 pcap_sha256[SHA256_DIGEST_SIZE] = {
    0x41, 0xec, 0xd4, 0x7c, 0xa3, 0x20, 0x48, 0xcf,
    0x8a, 0x5a, 0x04, 0xec, 0x95, 0x9c, 0x0c, 0x8e,
    0xb4, 0x48, 0x4e, 0xbf, 0x6f, 0x24, 0xf3, 0xc6,
    0x88, 0x65, 0xf7, 0xa0, 0x6a, 0x90, 0xeb, 0xdd,
};
#endif

static struct fpga_manager *manager;
static struct regmap *slcr;
static struct clk *fclk;
static struct platform_device *dma_device;
static dma_addr_t dma_handle;
static void __iomem *window, *hp0;
static void *pcap_source;
static unsigned long boot_hz, capture_hz;
static bool exclusive_rate, pl_touched;
static bool replace_factory;
module_param(replace_factory, bool, 0400);
#ifdef S9_LA_DDR_EXTERNAL
MODULE_PARM_DESC(replace_factory, "0: PS audit only (no device); 1: refused, no PCAP image");
#else
MODULE_PARM_DESC(replace_factory,
    "0: read-only PS audit (no device); 1: RAM activation after audited clean NAND boot only");
#endif
static atomic_t opened = ATOMIC_INIT(0);
static DEFINE_MUTEX(operation);

static u32 read_mmio(void *ctx, u32 address)
{
    return readl(window + (address - S9_DDR_COMMAND));
}

static void write_mmio(void *ctx, u32 address, u32 value)
{
    writel(value, window + (address - S9_DDR_COMMAND));
}

static u64 now_us(void *ctx)
{
    return ktime_to_us(ktime_get());
}

static void poll_pause(void *ctx)
{
    usleep_range(30, 60);
}

static void publish_buffer(void *ctx)
{
    dma_wmb();
}

static void acquire_buffer(void *ctx)
{
    dma_rmb();
}

static struct s9_ddr_port port = {
    .io = { .read32 = read_mmio, .write32 = write_mmio,
            .now_us = now_us, .pause = poll_pause },
    .write_barrier = publish_buffer,
    .read_barrier = acquire_buffer,
};

static int ps_state(u32 *reset, u32 *shifters, u32 *wrctrl)
{
    int ret = regmap_read(slcr, SLCR_FPGA_RST_CTRL, reset);

    if (ret)
        return ret;
    ret = regmap_read(slcr, SLCR_LVL_SHFTR_EN, shifters);
    if (ret)
        return ret;
    *wrctrl = readl(hp0);
    return 0;
}

static bool valid_hp0(u32 wrctrl)
{
    return (wrctrl & (HP0_32BIT | HP0_RELEASE_RESERVED)) == HP0_32BIT;
}

/* Revalidate the PS under the fabric lock, just before the first PCAP
 * operation. The initial diagnostic line is not the authorization check.
 */
static int check_before_pcap(void)
{
    u32 boot_mode, reset, shifters, wrctrl;
    int ret = regmap_read(slcr, SLCR_BOOT_MODE, &boot_mode);

    if (ret)
        return ret;
    ret = ps_state(&reset, &shifters, &wrctrl);
    if (ret)
        return ret;
    if ((boot_mode & PL_MASK) != NAND_BOOT || (reset & PL_MASK) ||
        (shifters & PL_MASK) != PL_MASK || !valid_hp0(wrctrl))
        return -ENXIO;
    if (manager->state != FPGA_MGR_STATE_OPERATING || __clk_is_enabled(fclk) ||
        clk_get_rate(fclk) != capture_hz)
        return -EBUSY;
    return 0;
}

/* No PL MMIO until FPGA manager, FCLK, SLCR and the PS write port agree. */
static int check_fabric(void)
{
    u32 reset, shifters, wrctrl;
    int ret = ps_state(&reset, &shifters, &wrctrl);

    if (ret)
        return ret;
    if (manager->state != FPGA_MGR_STATE_OPERATING || !__clk_is_enabled(fclk) ||
        clk_get_rate(fclk) != capture_hz || (reset & PL_MASK) ||
        (shifters & PL_MASK) != PL_MASK || !valid_hp0(wrctrl))
        return -EIO;
    return 0;
}

/* Serialize with cooperative programmers and with DevCfg driver unbind
 * during MMIO. A privileged operator must not reconfigure/reset the PL or
 * unbind its manager while this module is loaded, even after a capture fault.
 */
static int lock_fabric(void)
{
    struct device *parent = manager->dev.parent;
    int ret = -ENODEV;

    if (!device_trylock(parent))
        return -EBUSY;
    if (parent->driver && device_is_registered(&manager->dev))
        ret = fpga_mgr_lock(manager);
    if (ret)
        device_unlock(parent);
    return ret;
}

static void unlock_fabric(void)
{
    fpga_mgr_unlock(manager);
    device_unlock(manager->dev.parent);
}

/* Built-in, read-only bytes. Refuse an audit-only image even before PS
 * MMIO or resource claims; no file path or firmware parameter can supply it.
 */
static int verify_activation_image(void)
{
    const size_t n = s9_ddr_pcap_end - s9_ddr_pcap_start;
    u8 digest[SHA256_DIGEST_SIZE];

    if (!n)
        return -ENOENT;
    if ((n & 3) || !memchr_inv(pcap_sha256, 0, sizeof(pcap_sha256)))
        return -EBADMSG;
    sha256(s9_ddr_pcap_start, n, digest);
    return memcmp(digest, pcap_sha256, sizeof(digest)) ? -EBADMSG : 0;
}

/* Called only after verify_activation_image() has checked the module data. */
static int program_exact_image(void)
{
    const size_t n = s9_ddr_pcap_end - s9_ddr_pcap_start;
    struct fpga_image_info info = {};
    int ret;

    /* The NAND DevCfg driver unmaps TO_DEVICE on error even if a queued
     * PCAP read has not stopped. On this exact direct, non-bouncing DMA
     * kernel, retain the backing pages and quarantine until reset on error.
     */
    if (get_dma_ops(manager->dev.parent) || device_iommu_mapped(manager->dev.parent))
        return -ENXIO;
    pcap_source = vmalloc(n);
    if (!pcap_source)
        return -ENOMEM;
    memcpy(pcap_source, s9_ddr_pcap_start, n);
    info.buf = pcap_source;
    info.count = n;
    ret = check_before_pcap();
    if (ret) {
        vfree(pcap_source);
        pcap_source = NULL;
        return ret;
    }
    pl_touched = true;
    ret = fpga_mgr_load(manager, &info);
    if (!ret) {
        vfree(pcap_source);
        pcap_source = NULL;
    }
    return ret;
}

static int capture_packet(struct s9_la_capture *packet)
{
    enum s9_ddr_result result;
    int ret;

    if (port.state != S9_DDR_READY)
        return -EIO;
    ret = check_fabric();
    if (ret) {
        port.state = S9_DDR_NEEDS_REBOOT;
        goto fault;
    }
    result = IS_EXTERNAL ? s9_ddr_capture_external(&port, &packet->request, &packet->frame) :
                           s9_ddr_capture(&port, &packet->request, &packet->frame);
    switch (result) {
    case S9_DDR_OK:
        if (!IS_EXTERNAL)
            packet->frame.clock_hz = capture_hz;
        return 0;
    case S9_DDR_INVALID:
        return -EINVAL;
    case S9_DDR_TRIGGER_TIMEOUT:
        return -ETIMEDOUT;
    case S9_DDR_FAULT:
        break;
    }
fault:
    pr_err(NAME ": capture stopped (state=%u); do not reprogram PL, reboot from NAND\n",
           port.state);
    return -EIO;
}

static long ddr_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
    void __user *user = (void __user *)arg;
    struct s9_la_capture *packet;
    int ret;

    if (!s9_ddr_ioctl_matches(IS_EXTERNAL, cmd))
        return -ENOTTY;
    packet = kzalloc(sizeof(*packet), GFP_KERNEL);
    if (!packet)
        return -ENOMEM;
    if (copy_from_user(&packet->request, user, sizeof(packet->request))) {
        ret = -EFAULT;
        goto free_packet;
    }
    if (!s9_ddr_request_valid(IS_EXTERNAL, &packet->request)) {
        ret = -EINVAL;
        goto free_packet;
    }
    ret = mutex_lock_interruptible(&operation);
    if (ret)
        goto free_packet;
    ret = lock_fabric();
    if (!ret) {
        ret = capture_packet(packet);
        unlock_fabric();
    }
    mutex_unlock(&operation);
    if (!ret && copy_to_user(user, packet, sizeof(*packet)))
        ret = -EFAULT;
free_packet:
    kfree(packet);
    return ret;
}

static int ddr_open(struct inode *node, struct file *file)
{
    int ret;

    if ((file->f_mode & (FMODE_READ | FMODE_WRITE)) != (FMODE_READ | FMODE_WRITE))
        return -EACCES;
    if (atomic_cmpxchg(&opened, 0, 1))
        return -EBUSY;
    ret = nonseekable_open(node, file);
    if (ret)
        atomic_set(&opened, 0);
    return ret;
}

static int ddr_release(struct inode *node, struct file *file)
{
    atomic_set(&opened, 0);
    return 0;
}

static const struct file_operations ddr_fops = {
    .owner = THIS_MODULE,
    .open = ddr_open,
    .release = ddr_release,
    .unlocked_ioctl = ddr_ioctl,
#ifdef CONFIG_COMPAT
    .compat_ioctl = compat_ptr_ioctl,
#endif
};

static struct miscdevice ddr_node = {
    .minor = MISC_DYNAMIC_MINOR,
    .name = NAME,
    .mode = 0600,
    .fops = &ddr_fops,
};

static int allocate_dma(void)
{
    const struct platform_device_info info = {
        .name = NAME "-noncoherent",
        .id = PLATFORM_DEVID_NONE,
        .dma_mask = DMA_MASK,
    };
    struct device *dev;
    int ret;

    dma_device = platform_device_register_full(&info);
    if (IS_ERR(dma_device))
        return PTR_ERR(dma_device);
    dev = &dma_device->dev;
    /* Audited exact ARM kernel: no OF DMA translation, IOMMU or coherent
     * HP0 snooping. Null DMA ops select dma-direct -> arch_dma_alloc
     * for this non-coherent device, with a noncacheable CPU mapping.
     */
    if (dev_is_dma_coherent(dev) || dev->dma_range_map || get_dma_ops(dev) ||
        device_iommu_mapped(dev) || dev->driver)
        return -ENXIO;
    ret = dma_set_mask_and_coherent(dev, DMA_MASK);
    if (ret)
        return ret;
    port.buffer = dma_alloc_coherent(dev, S9_DDR_ALLOC_BYTES, &dma_handle, GFP_KERNEL);
    if (!port.buffer)
        return -ENOMEM;
    if (!s9_ddr_dma_span_valid(dma_handle))
        return -ERANGE;
    port.dma_base = dma_handle;
    return 0;
}

static int set_inactive_clock_rate(void)
{
    int ret;

    if (!boot_hz || __clk_is_enabled(fclk))
        return -EBUSY;
    ret = clk_set_rate_exclusive(fclk, LA_CLOCK_HZ);
    if (ret)
        return ret;
    exclusive_rate = true;
    capture_hz = clk_get_rate(fclk);
    if (capture_hz < S9_LA_FCLK_MIN_HZ || capture_hz > S9_LA_FCLK_MAX_HZ)
        return -ERANGE;
    return 0;
}

/* Only called before PCAP has been attempted. */
static void unwind_activation(void)
{
    if (!IS_ERR_OR_NULL(dma_device)) {
        if (port.buffer)
            dma_free_coherent(&dma_device->dev, S9_DDR_ALLOC_BYTES, port.buffer, dma_handle);
        platform_device_unregister(dma_device);
    }
    if (window)
        iounmap(window);
    if (exclusive_rate) {
        if (clk_set_rate(fclk, boot_hz))
            pr_warn(NAME ": could not restore inactive FCLK0 rate\n");
        clk_rate_exclusive_put(fclk);
    }
}

static int activate(void)
{
    struct device_node *np;
    int ret;

    /* Hold the FIFO aperture too, so neither module can replace the other's PL. */
    if (!request_mem_region(LA_ARM, FIFO_WINDOW_SIZE, NAME "-excludes-fifo"))
        return -EBUSY;
    if (!request_mem_region(S9_DDR_COMMAND, S9_DDR_SPAN, NAME)) {
        ret = -EBUSY;
        goto release_fifo;
    }
    np = of_find_compatible_node(NULL, NULL, "xlnx,zynq-devcfg-1.0");
    if (!np) {
        ret = -ENODEV;
        goto release_ddr;
    }
    manager = of_fpga_mgr_get(np);
    of_node_put(np);
    if (IS_ERR(manager)) {
        ret = PTR_ERR(manager);
        goto release_ddr;
    }
    ret = lock_fabric();
    if (ret)
        goto put_manager;
    if (manager->state != FPGA_MGR_STATE_OPERATING || __clk_is_enabled(fclk)) {
        ret = -EBUSY;
        goto unlock;
    }
    window = ioremap(S9_DDR_COMMAND, S9_DDR_SPAN);
    if (!window) {
        ret = -ENOMEM;
        goto unlock;
    }
    ret = allocate_dma();
    if (ret)
        goto unlock;
    ret = set_inactive_clock_rate();
    if (ret)
        goto unlock;
    /* Never start clocking the old factory fabric. PCAP uses DevCfg's
     * separate clock; enable FCLK0 only once the new image is configured.
     */
    ret = program_exact_image();
    if (ret)
        goto unlock;
    ret = clk_prepare_enable(fclk);
    if (ret)
        goto unlock;
    usleep_range(1000, 2000);
    ret = check_fabric();
    if (ret)
        goto unlock;
    /* Check the fabric signature first: never read the DMA endpoint when
     * the control endpoint does not identify this exact ABI.
     */
    if (!s9_ddr_cold_signature_matches(IS_EXTERNAL, read_mmio(NULL, S9_DDR_STATUS)) ||
        !s9_ddr_dma_fresh_halted(read_mmio(NULL, S9_DDR_DMASR))) {
        ret = -EIO;
        goto unlock;
    }
    ret = misc_register(&ddr_node);
    if (!ret) {
        unlock_fabric();
        pr_info(NAME ": exact PL active, FCLK0=%lu Hz, fresh S2MM halted\n", capture_hz);
        return 0;
    }
unlock:
    if (pl_touched) {
        /* Keep the module/manager/regions and buffers pinned, with no user
         * device, until reset. insmod success alone must not be treated as
         * activation success; require the node and the live smoke test.
         */
        unlock_fabric();
        pr_err(NAME ": activation quarantined (%d), PCAP source retained=%d; NAND reboot required\n",
               ret, pcap_source != NULL);
        return 0;
    }
    unwind_activation();
    unlock_fabric();
put_manager:
    fpga_mgr_put(manager);
release_ddr:
    release_mem_region(S9_DDR_COMMAND, S9_DDR_SPAN);
release_fifo:
    release_mem_region(LA_ARM, FIFO_WINDOW_SIZE);
    return ret;
}

static int __init ddr_init(void)
{
    struct of_phandle_args spec = { .args_count = 1, .args = { FCLK0_INDEX } };
    u32 reset, shifters, wrctrl, boot_mode;
    int ret;

    static_assert(sizeof(struct s9_la_capture) == 4144);
    if (!of_machine_is_compatible("bitmain,antminer-s9-debian-nand"))
        return -ENODEV;
    if (replace_factory) {
        ret = verify_activation_image();
        if (ret) {
            pr_err(NAME ": no reviewed, valid PCAP image (%d); PS/PL unchanged\n", ret);
            return ret;
        }
    }
    slcr = syscon_regmap_lookup_by_compatible("xlnx,zynq-slcr");
    if (IS_ERR(slcr))
        return PTR_ERR(slcr);
    spec.np = of_find_compatible_node(NULL, NULL, "xlnx,ps7-clkc");
    if (!spec.np)
        return -ENODEV;
    fclk = of_clk_get_from_provider(&spec);
    of_node_put(spec.np);
    if (IS_ERR(fclk))
        return PTR_ERR(fclk);
    ret = -EBUSY;
    if (!request_mem_region(HP0_WRCHAN_CTRL, sizeof(u32), NAME))
        goto put_clock;
    hp0 = ioremap(HP0_WRCHAN_CTRL, sizeof(u32));
    if (!hp0) {
        ret = -ENOMEM;
        goto release_hp;
    }
    boot_hz = clk_get_rate(fclk);
    ret = regmap_read(slcr, SLCR_BOOT_MODE, &boot_mode);
    if (!ret)
        ret = ps_state(&reset, &shifters, &wrctrl);
    if (!ret) {
        pr_info(NAME ": PS audit boot=%#x FCLK0=%lu enabled=%d reset=%#x shifters=%#x HP0_WRCHAN_CTRL=%#x\n",
                boot_mode, boot_hz, __clk_is_enabled(fclk), reset, shifters, wrctrl);
        if (replace_factory)
            ret = (boot_mode & PL_MASK) == NAND_BOOT && !(reset & PL_MASK) &&
                  (shifters & PL_MASK) == PL_MASK && valid_hp0(wrctrl) ? activate() : -ENXIO;
    }
    if (!ret && replace_factory)
        return 0;
    iounmap(hp0);
release_hp:
    release_mem_region(HP0_WRCHAN_CTRL, sizeof(u32));
put_clock:
    clk_put(fclk);
    if (ret)
        pr_err(NAME ": init failed (%d)%s\n", ret,
               pl_touched ? "; NAND reboot required before retry" : "; PL unchanged");
    return ret;
}

module_init(ddr_init);
MODULE_LICENSE("GPL");
#ifdef S9_LA_DDR_EXTERNAL
MODULE_DESCRIPTION("ANT S9 external DDR logic-analyzer, audit-only build");
MODULE_INFO(s9_pcap, "audit-only; no PCAP image");
#else
MODULE_DESCRIPTION("ANT S9 exact internal DDR logic-analyzer with pinned noncoherent HP0 DMA");
#endif
