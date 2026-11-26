# S9 Debian NAND 启动设计

目标：512 MiB 蚂蚁 S9 在 NAND 跳帽位置、不接 SD 或 JTAG 即可冷启动项目的 Debian armhf。保留已实测可启动的原厂 FSBL 和 U-Boot；不改变现有 SD、JTAG、Vivado 产物。与重刷完整启动链相比，这样保留了已验证的 BootROM 到 U-Boot 路径，首轮只验收 PS、串口、以太网和 Web 服务。

1. 从原厂 U-Boot 只读转存所有 NAND 主区和 OOB，每段比较板端 DDR CRC，最后校验文件 SHA-256。保留原厂坏块记录；校验备份不等于已验证原厂恢复。
2. 用单独的 RAM 探针要求 4 bit/512 B Micron 片上 ECC、只读 MTD，核对原厂 DTB/uImage/UBI 头的读回。仓库默认保护行为不变。
3. 保留厂方 `bootm` 约定：设备树槽 `0x01020000`、legacy ARM uImage 槽 `0x01100000`、`ubi.mtd=1 root=ubi0:rootfs rootfstype=ubifs`。在宿主构建独立 UBI/UBIFS 根文件系统，验证尺寸和 RAM 启动；后续安装工具只开放精确分区，不覆盖 `BOOT.bin`、环境区、升级标记或升级分区。
4. 先验证安装和读回，再做断电启动验收：串口 Debian 登录、根文件系统来自 NAND、网络 DHCP、HTTP 响应。未达到各项实板验收前不把构建产物称为已启动。
