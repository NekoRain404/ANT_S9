# Antminer S9 · Debian armhf + Vivado

目标板为 XC7Z010-1CLG400、512 MiB DDR 的蚂蚁 S9 控制板。使用独立 U-Boot SPL、Linux 6.18 和 Debian 13 armhf，不依赖 PetaLinux。PS 用板卡专用的 SPL 初始化；PL 可选。

## 许可证与致谢

本项目原创源码按 GNU GPL v2.0-only 发布，详见 [`LICENSE`](LICENSE)。参考项目和致谢见 [`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md)；感谢 AtlANTian 与 S9miner_sample 的开发者分享蚂蚁 S9 硬件资料和示例。上游参考树、原理图和生成产物不包含在本仓库中。

## 源码与文档

| 路径 | 内容 |
| --- | --- |
| [`logic-analyzer/`](logic-analyzer/) | 独立的 Zynq 逻辑分析仪：Vivado/Vitis、Debian 实板计数器采集、[网页分析工作台](logic-analyzer/software/linux/README.md#using-the-workbench)、CSV/VCD 与会话回放 |
| [`fpga/`](fpga/) | Vivado 工程生成 Tcl、Zynq PS 配置、引脚与时钟约束、PL RTL 和仿真 |
| [`linux/`](linux/) | Linux 配置、S9 设备树及 NAND 驱动补丁 |
| [`boot/`](boot/) | U-Boot 启动脚本、JTAG 引导、板级探针和 NAND RAM 安装器入口 |
| [`rootfs/`](rootfs/) | Debian armhf 构建环境、系统服务、网络与网页资源 |
| [`web/`](web/) | 板载状态和 LED 控制 API 的 C 源码 |
| [`scripts/`](scripts/) · [`tests/`](tests/) | 构建与部署入口、离线检查及实板验收工具 |
| [`docs/superpowers/`](docs/superpowers/) | 历史设计说明与实施计划 |

## 本地工程与产物

Git 跟踪上表中的源码与文档。`build/` 存放构建工作目录、验收日志和本板备份，`out/` 存放发布镜像和串口凭据。`REF/`、`images/` 和 `S9_SCH.pdf` 是本地参考资料。这些路径由 [`.gitignore`](.gitignore) 排除，下表中列出的本地产物需通过构建生成或从本机备份恢复。

| 路径 | 内容 |
| --- | --- |
| `build/vivado/s9_pl.xpr` | Vivado 2025.1 工程，运行 `scripts/build-fpga.sh` 生成 |
| `out/fpga/s9_pl.bit`、`out/fpga/s9_pl.xsa` | PL 配置、包含 bitstream 的硬件交接文件 |
| `out/boot/` | SPL、U-Boot、Linux、两个 DTB、JTAG 脚本和 RAM 探针 |
| `out/nand/` | NAND 专用 Linux/DTB、UBI 根镜像、RAM 安装包和校验清单 |
| `out/ant-s9-debian.img` | SD 镜像，64 MiB FAT32 + 1 GiB ext4；**不能写入原始 NAND** |
| `out/serial-password.txt` | 本机生成的 `s9` 串口初始密码，权限 0600，不在 FAT 或公开日志内 |
| `build/logs/` | 编译、板上串口、仿真和验收日志 |
| `build/recovery/` | 本板原厂 NAND 与 OOB 备份、上一版 NAND 安装文件 |

## 从 JTAG 测试（不需要 SD）

1. 按板上原理图设置 JTAG 启动拨位，**断电再上电**。连接 JTAG 及电平匹配的 USB-TTL，串口 115200 8N1。不要使用 RS-232 电平。
2. 安装主机 Python 的 `pyserial`，独占串口。先运行基础配置，再断电重上后运行 PL 配置：

   ```bash
   python3 scripts/test-jtag.py base --serial /dev/ttyUSB0
   python3 scripts/test-jtag.py pl --serial /dev/ttyUSB0
   ```

   每次调用都从冷上电后的 JTAG 启动状态开始；不要从正在运行的 Linux 直接重复执行。可用 `XSDB` 或 `--xsdb` 指定工具路径。
3. 脚本先在 OCM 运行 SPL，确认 U-Boot SDRAM 为 512 MiB，再向 DDR 下载内核、DTB 和探针。探针不挂载磁盘，只挂虚拟文件系统。验收要求串口报告进入 PID 1、识别 `eth0` 和 MTD 分区，并对 `ping` 返回 `S9 RAM probe: pong`。PL 模式还检查两路计数变化；旧版 Y3 引脚映射有误，不能用这项检查证明 Y3 正常。

## Debian SD 启动

将 `out/ant-s9-debian.img` 写入**明确识别的空闲 SD 卡**，先校验 `out/ant-s9-debian.img.sha256`。拨到 SD 启动模式后冷启动，或保持 JTAG 拨位、用 `xsdb out/boot/jtag.tcl` 拉起 U-Boot，由它从 SD 读取 `boot.scr`。默认不开启 PL。串口用户是 `s9`，root 密码锁定；物理以太网接入提供 DHCP 的局域网后，可用 `ip -br addr` 查看 nginx 地址。

需要 PL 时，在 U-Boot 倒计时阶段按键，输入：

```text
fatload mmc 0:1 0x03000000 boot-pl.scr
source 0x03000000
```

旧的 PL 诊断通过 50 MHz GP0/AXI GPIO（`0x41200000`）读取两个分频计数器。**它把 Y3 配成 P19，但原理图第 6 页实际连到 N18；Y2 为 K17。** 不要用旧镜像或 `PLCK-12` 豁免来判断 Y3 振荡器是否正常，也不要用它作为采集时钟。见[逻辑分析仪引脚复核](logic-analyzer/docs/PIN-AUDIT.md)。PL DTB 仅用于已经配置匹配 bitstream 的启动。

## 重建与验收

在 Linux 主机上准备 ARM hard-float 交叉工具链（默认 `arm-linux-gnueabihf-`）、Vivado/XSDB、Docker、`mkimage`、`dtc`、`cpio`、e2fsprogs、util-linux。联网构建会下载源码和 Debian 软件包。可用 `VIVADO_BIN_DIR` 指定 Vivado 的 `bin` 目录。

```bash
scripts/build-uboot.sh
scripts/build-linux.sh
scripts/build-fpga.sh
scripts/build-ram-probe.sh
scripts/build-rootfs.sh
scripts/make-image.sh --with-pl
for check in uboot linux fpga image; do bash tests/check.sh "$check" || break; done
tclsh tests/jtag-mock.tcl
(cd out && sha256sum -c ant-s9-debian.img.sha256)
python3 tests/ram-probe-vm.py   # 需 Python pexpect
python3 tests/debian-vm.py     # 使用原 SD 镜像的写时复制快照，不修改产物
```

目前已通过 Vivado 实现、静态时序与 RTL 仿真；SD 镜像已完成文件系统和校验检查，Debian 镜像在 QEMU 通过串口登录、DHCP 与 nginx HTTP 200。实板已通过 JTAG 基础配置：U-Boot、512 MiB DDR、Linux 6.18.64 RAM 用户态、`eth0` 与 MTD 枚举，以及串口 `ping/pong`（`build/logs/s9-jtag-smoke-base-772628589632524.log`）。待完成 PL 实测。实板 SD 读卡、Debian 网络及 HTTP 尚未验收。

## NAND 冷启动（原厂固件）

按 `S9_SCH.pdf` 第 1 页，断电后设 `JP1/JP2/JP3/JP4 = 0/1/0/0`（JP2 短接 1–2，其余短接 2–3），再上电。实板串口日志 `build/logs/s9-nand-coldboot-1795609247.log` 记录到 FSBL 报 `Boot mode is NAND`，原厂 U-Boot 2014.01 启动 Linux 3.14.0，成功挂载 NAND 上的 `ubi0:rootfs`（UBIFS），以太网以千兆全双工连通并获得 DHCP 租约。该测试没有刷入新固件，也不代表本项目 Debian 已从 NAND 启动。

原厂 MTD 布局由启动日志确认：`0–32 MiB` 为启动资产，`32–176 MiB` 为 `angstram-rootfs`，`176–256 MiB` 为 `upgrade-rootfs`。

## Debian NAND 安装

NAND 版保留原厂 FSBL、U-Boot 和 `bootargs`。`out/nand/` 下的 `uImage` 和 `antminer-s9-512-nand.dtb` 适配原厂启动槽；`rootfs.ubi` 含 Debian 13 armhf。原厂启动器给 Linux 留出 496 MiB，硬件 DDR 实测为 512 MiB。NAND 版只开放 `mtd1`（32–176 MiB）供 UBI 使用，启动分区及升级分区在 Linux 下均只读。SD/JTAG 版仍保留原有只读保护，不与 NAND 版混用。

实板 NAND 为 Micron `MT29F2G08ABAEAWP`（`2c:da`），256 MiB。完整原始页数据及 OOB 备份在 `build/recovery/factory-nand-2Y1Nm1S5/`（16 段通过板端 CRC，完整文件通过 SHA-256）。备份已校验，但尚未验证恢复流程，**不能直接用 `dd` 写回**。`build/logs/s9-nand-ecc-1795610358.log` 记录 4 bit/512 B 的片上 ECC，读取的三个区域（原厂 DTB、uImage 和 UBI EC 页）均和原厂 U-Boot CRC 一致。

按下面的顺序构建 NAND 版。`build-nand-rootfs.sh` 使用主机上的 `mkfs.ubifs` 和 `ubinize`，并通过 `sudo -n` 挂载 ext4 镜像。`build-nand-installer.sh` 需要 `bsdtar` 和 `NAND_DEBS` 指定目录中的 Debian armhf `mtd-utils` 与 `busybox-static` 包，包名与 SHA-256 由脚本校验。本机默认目录为 `build/nand-install/verified-debs/`。

```bash
scripts/build-rootfs.sh
scripts/build-linux.sh  # 准备 NAND 构建所需的基础内核源码
scripts/build-nand-linux.sh
scripts/build-nand-rootfs.sh
scripts/build-nand-installer.sh
python3 tests/check-nand-slots.py
```

`scripts/install-nand.py` 默认只做离线检查。显式传入 `--program` 才擦写：在 RAM 中先验证 MTD 边界、ECC 和载荷，然后用 `ubiformat` 安装并回读 `mtd1`，通过后由原厂 U-Boot 写入内核与 DTB 并做 CRC 回读。此流程不覆盖原厂 FSBL、U-Boot、环境、升级标记或升级分区；擦写期间不可断电。脚本适用于这块已经备份和测过 ECC 的板，不是通用的 S9 刷机程序。

实板已完成 NAND 写入与复位启动验证：安装日志 `build/logs/s9-debian-nand-install-1795610719.log` 记录 UBI 逻辑数据 SHA-256、只读 Debian 根挂载检查、内核/DTB 写入回读 CRC，以及原厂 U-Boot 从 NAND 启动至 Debian 登录提示。`build/logs/s9-debian-nand-acceptance-1795611830.log` 验证 Linux 6.18.64、Debian 13.8、`ubi0:rootfs` 对应 `mtd1`、DHCP（`end0`）和 nginx HTTP 200。独立断电冷启动记录见 `build/logs/s9-debian-nand-acceptance-1795611862.log`。复测可在上电前运行 `python3 scripts/check-nand-boot.py --wait-for-cold-boot` 采集串口。

### 含 Web 控制台的 NAND 恢复镜像

`out/nand/rootfs.ubi` 包含 Debian、Web 页面、ARMHF 状态服务和 `ttyPS0` 串口登录配置。`out/nand/uInstallrd` 内嵌同一份 UBI 镜像，配套的 `uImage` 和 `antminer-s9-512-nand.dtb` 沿用已在实板启动验证过的版本。`out/nand/console.sha256` 记录镜像中七个程序和配置文件的摘要。旧版安装文件保存在 `build/recovery/pre-console-nand.woa1CQ8e/`。

在项目根目录核对恢复文件和安装前检查：

```bash
(cd out/nand && sha256sum -c SHA256SUMS)
python3 scripts/install-nand.py \
  --backup build/recovery/factory-nand-2Y1Nm1S5 \
  --probe-log build/logs/s9-nand-ecc-1795610358.log
```

恢复到这块开发板时，在同一条安装命令末尾加 `--program` 会重建 `mtd1` 根卷并写入内核和 DTB。恢复镜像含本板串口账户的密码哈希，应和板级备份一起私下保管。重新制作这一版根镜像时，先运行 `scripts/build-rootfs.sh` 将当前控制台代码、服务启用配置和串口配置写进新 ext4，再运行前述 NAND 打包脚本。

实板固化通过现有 `mtd1` 上的 UBIFS 部署完成。串口日志记录了软件重启时的 `Boot mode is NAND` 和 UBIFS 根挂载，见 `build/logs/s9-nand-flash-acceptance-1795669468.log`。启动后重新通过 `ttyPS0` 登录，核对七个文件的 SHA-256 与恢复镜像一致，并确认 `nginx`、`s9-board-api` 和串口登录都已自启。局域网首页和 `/api/status` 均返回 HTTP 200，见 `build/logs/s9-nand-flash-acceptance-1795669727.log`。新版恢复包已通过离线检查，本次实板重启使用已部署的 NAND 根卷。

## Web 控制台

局域网打开 `http://192.168.1.95/`。页面每 3 秒刷新 Debian 版本、负载、内存、以太网和 NAND 根卷状态。硬件面板显示板载 LED 并可控制白名单内的灯，诊断页支持复制摘要。Nginx 将 `/api/` 转发给回环接口上的 `s9-board-api.service`。

运行 `bash tests/check-board-console.sh` 检查 API、页面资源及 ARMHF 运行时依赖。部署更新可运行 `python3 scripts/deploy-console.py --board 192.168.1.95`。脚本通过 UART 登录 Debian，随后经局域网单次传输压缩包并校验 SHA-256。安装器保留备份，服务健康检查失败时回滚。默认串口为 `/dev/ttyUSB0`，主机地址根据路由选择。可用 `--serial` 和 `--host` 覆盖。

实板 Chromium 验收覆盖总览、诊断页、局域网 HTTP 诊断摘要复制和红灯的开关与状态回读。红灯已恢复原状态。非法灯名和跨来源控制请求分别返回 400 和 403。见 `build/logs/s9-console-browser-acceptance.log`。

软件重启约 3 分钟后，网页与 API 自动恢复。串口记录见 `build/logs/s9-console-reboot-1795668590.log`，重启后 HTTP 检查见 `build/logs/s9-console-http-after-reboot.json`。已将运行系统中的 Docker 标记移入备份并停用第二个 `console-getty`，保留 `ttyPS0` 串口登录。后续构建会在解包时去掉 Docker 标记。修正后已用项目部署脚本重装控制台，并通过串口登录复测，见 `build/logs/s9-console-deploy.log` 和 `build/logs/s9-debian-nand-acceptance-1795668963.log`。
