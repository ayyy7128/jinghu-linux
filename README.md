# jinghu-linux

**小米平板 7 Ultra（`jinghu`，玄戒 XRING O1）** 的 Arch Linux ARM 桌面移植项目，由 **ayyy** 维护。

通过 Project Silicium UEFI（`O1LinuxBoot`）直接引导 **Linux 6.18.21（`6.18.21-jinghu-linux-ayyy`）**，已完整打通 **Panthor GPU 硬件加速**、**Niri + DankMaterialShell (DMS)** Wayland 桌面、自研 **Goodix GT7997F 120Hz THP 多点触控守护进程**、**8 扬声器 + 内置立体声麦克风**、**Wi-Fi 7**、**MT6639 蓝牙**、**电源键亮灭屏/锁屏**、**虚拟键盘**以及**秒级正常重启**。

---

## 硬件适配状态

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| **UEFI 直接引导（`O1LinuxBoot`）** | 正常 | 从 FAT32 ESP 分区加载 `\LINUX\Image`、`\LINUX\initramfs.img`、`\LINUX\cmdline.txt`，自动继承 ABL LiveFDT |
| **显示与背光（`xring-drm`）** | 正常 | 原生 3200×2136 OLED 屏幕，支持硬件背光调节（`/sys/class/backlight/panel0-backlight`） |
| **GPU 加速（`panthor`）** | 正常 | Mesa Panthor OpenGL/Vulkan 硬件加速，Niri + DMS 桌面流畅运行 |
| **触控屏（`jinghu-touchd`）** | 正常 | 读取 Goodix GT7997F 120Hz THP 原始电容帧并经 `/dev/uinput` 输出标准多点触控 |
| **官方磁吸键盘（`nanosic_driver` / `xiaomi_keyboard_driver`）** | 正常 | 磁吸 Pogo 键盘与触控板均可用 |
| **Wi-Fi 7（MT6639）** | 正常 | `wlan_drv_gen4m_eap_6639` + `wmt_nvram_push` + `/dev/wmtWifi` |
| **蓝牙（MT6639）** | 正常 | 修复 `btmtk_uart_unify.ko`（`pre_cal_mode=2` 卡死问题）+ `uart_launcher` + `jinghu-bt-bridge` -> BlueZ `hci0`（BLE / 经典蓝牙 / PipeWire A2DP） |
| **音频（8 扬声器 + 内置麦）** | 正常 | PipeWire + ALSA 混音初始化（`jinghu-audio-init.service`） |
| **电池与充电** | 正常 | `upower` / `sysfs` 电量上报正常；磁吸笔无线充可上报电量与 MAC |
| **电源键与锁屏** | 正常 | 短按切换亮灭屏（`jinghu-pwrkey.service`）；已屏蔽异常的 S3 深度休眠 |
| **屏幕虚拟键盘** | 正常 | 集成 `squeekboard`，适配 Niri + DMS |
| **USB-C NCM 网卡与 Host** | 正常 | ConfigFS 自动拉起 `usb0`（`172.16.42.1/24`）作为调试与兜底网络 |
| **系统重启** | 正常 | 通过 `/usr/lib/systemd/system-shutdown/99-jinghu-reboot.shutdown` 实现秒级正常重启 |
| **指纹识别（`/dev/xiaomi-fp`）** | 暂不支持 | SPI 传感器与比对算法由 MITEE 安全世界 TA 独占，Linux 侧无法访问 |
| **小米焦点触控笔（主动书写）** | 暂不支持 | 磁吸充电与电量/MAC 读取正常；主动书写依赖小米私有加密 BLE 握手及闭源 `libthp` 解码 |
| **S3 深度休眠** | 已禁用 | 默认屏蔽 `sleep`/`suspend` 目标以避免唤醒卡死，日常使用电源键息屏即可 |

---

## 仓库结构

```text
jinghu-linux/
├── uefi/
│   ├── O1LinuxBoot/                # ARM64 UEFI Linux 直启加载器源码（C + ASM + INF）
│   └── esp-template/LINUX/         # ESP:\LINUX\cmdline.txt 模板
├── kernel/
│   ├── configs/                    # Linux 6.18.21 内核配置片段与完整 .config
│   ├── early-init/                 # 静态 C initramfs /init（支持独立分区与回环镜像启动）
│   └── patches/                    # 外部驱动补丁（含 MT6639 蓝牙 pre_cal_mode=2 修复）
├── tools/
│   ├── jinghu-touchd/              # Goodix GT7997F 120Hz THP 多点触控守护进程
│   ├── wmt_nvram_push/             # MT6639 Wi-Fi NVRAM 推送工具
│   └── jinghu_kms_test/            # 早期 DRM/KMS 显示验证工具
├── rootfs-overlay/
│   ├── etc/                        # systemd 服务、PipeWire/WirePlumber、BlueZ、udev、modprobe、touchd 配置
│   ├── usr/                        # /usr/local/bin 辅助脚本与关机重启钩子
│   └── skel/.config/niri/          # 实测可用的 Niri + DMS 桌面配置
├── scripts/                        # 内核、UEFI、initramfs、外部模块构建脚本及 overlay 安装脚本
└── prebuilt/                       # （已加入 .gitignore，本地存放 Release 产物）
```

---

## 快速部署指南（Arch Linux ARM）

### 方式一：一键全合一单包部署（推荐，开机直接进桌面）

1. 从本仓库 [Releases](https://github.com/ayyy7128/jinghu-linux/releases) 下载全合一单包 `O1-LinuxPack-jinghu-6.18.21-v*.zip`（已预装 Arch Linux ARM、Linux `6.18.21-jinghu-linux-ayyy` 内核与全部驱动模块、Panthor GPU、Niri + DMS 桌面、PipeWire 音频、BlueZ 蓝牙、`jinghu-touchd` 触控、`squeekboard` 虚拟键盘与 SDDM 自动登录）。
2. 多系统 UEFI 固件请前往 [ayyy7128/Mu-XringO1](https://github.com/ayyy7128/Mu-XringO1) 获取（**本仓库 Release 不包含 UEFI 固件**）。
3. 在 **O1 多系统一键部署工具** 中导入该单包与 UEFI，工具会自动写入 `ESP:\LINUX\*`、刷写并自动扩容 `linux` 分区、从本机 Android 提取专有固件到 `/lib/firmware` 并配置好全部 systemd 服务。
4. 重启在 UEFI 菜单中选择 **Linux**，即可自动登录进入 Niri + DMS 桌面。
   - 默认桌面用户：`jinghu`，默认密码：`123456`（已加入 `wheel` 组支持 `sudo`）。

---

### 方式二：手动从零部署

#### 1. 准备 ESP 引导文件
将 `LINUX/Image`、`LINUX/initramfs.img`、`uefi/esp-template/LINUX/cmdline.txt` 放入 FAT32 ESP 分区：

```text
ESP:\LINUX\Image
ESP:\LINUX\initramfs.img
ESP:\LINUX\cmdline.txt
```

多系统 UEFI 请前往 [ayyy7128/Mu-XringO1](https://github.com/ayyy7128/Mu-XringO1) 获取。

#### 2. 准备 Rootfs
- **方式 A（独立分区）**：创建卷标为 `LINUX`（或 GPT 分区名为 `linux`）的 `ext4` 分区，并解压 `ArchLinuxARM-aarch64-latest.tar.gz`。
- **方式 B（NTFS 回环镜像）**：将 `ext4` 镜像放在 Windows NTFS 分区下的 `\Linux\linux.img`，`early_init` 会自动挂载并切换根文件系统。

#### 3. 安装内核模块、固件与一键桌面
1. 将内核模块树（`/usr/lib/modules/6.18.21-jinghu-linux-ayyy`）解压到目标系统 `/`，执行 `depmod -a 6.18.21-jinghu-linux-ayyy`。
2. 从你**自己设备**的 Android `/vendor/firmware` 与 `/odm/firmware` 复制固件到 `/lib/firmware`（本仓库**不**分发任何闭源厂商固件；关键文件包含 `mali_csffw.bin`、`goodix_*`、`WIFI_MT6639_*`、`BT_RAM_CODE_MT6639_*`、`conninfra.cfg`、`WIFI` NVRAM 等）。
3. 将 `jinghu-touchd`、`jinghu-bt-bridge`、`uart_launcher`、`wmt_nvram_push` 放入 `/usr/local/bin/`。
4. 在系统内执行一键桌面安装脚本（自动装齐 Niri + DMS + Panthor GPU + PipeWire + BlueZ + SDDM + 虚拟键盘，创建用户 `jinghu` / `123456` 并配置自动登录）：
   ```bash
   sudo ./scripts/setup-desktop.sh
   ```

---

## 核心修复说明
- **MT6639 蓝牙修复（`kernel/patches/0001-btmtk-fix-pre-cal-mode-2.patch`）**：`/lib/firmware/conninfra.cfg` 中配置了 `pre_cal_mode=2`（`PRE_CAL_ALL_DISABLED`），导致 `connv3` 跳过 `btmtk_pre_cal_do_cal_cb()`，`btmtk_uart_unify.ko` 里的 `g_sbdev->is_pre_cal_done` 永远为 `FALSE`。补丁在 `pre_cal_mode == 2` 时放行该标志，使 `/dev/stpbt` 正常上电并由 `jinghu-bt-bridge` 挂载 `hci0`。
- **Goodix GT7997F 多点触控（`tools/jinghu-touchd/jinghu-touchd.c`）**：`jinghu` 触控固件仅工作在 THP 原始电容帧模式。`jinghu-touchd` 通过 `/dev/xiaomi-touch` mmap + `POLLPRI` 读取 120Hz `51×76` 帧数据，完成自适应基线跟踪与多点质心提取，再经 `/dev/uinput` 输出标准 Linux MT-B 触控事件。
- **秒级重启（`rootfs-overlay/usr/lib/systemd/system-shutdown/99-jinghu-reboot.shutdown`）**：绕过关机末期平台设备卸载卡死问题，确保 `reboot` 立即回到 UEFI/ABL。

---

## 安全提示
- 刷入 UEFI 前请务必备份原厂 `boot_a` / `boot_b` / `uefi_a` / `uefi_b` 分区。
- 在没有可靠恢复方案前，切勿随意修改 LUN 0 / 1 / 3 或原厂 GPT 分区表。
- 本仓库不包含小米 / 联发科 / 玄戒专有固件，请从你自己的设备提取使用。

---

## 致谢
- [@KiLiminal-Lab](https://github.com/KiLiminal-Lab) — 提供玄戒 XRING O1 Linux 6.18 内核基线、相关补丁及平台驱动模块支持
- **Project Silicium / Mu** — 玄戒 XRING O1 ARM64 UEFI 基础架构
- **Arch Linux ARM**、**Niri**、**DankMaterialShell (DMS)**、**Mesa Panthor** 开源社区
