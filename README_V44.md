# Batocera v44 → A527 掌机 (t5241_rg_t41) 适配包

日期：2026-11-25
目标：把掌机固件从 Batocera 42-dev 升级到 **Batocera v44**（官方 T527 构建），
      保留厂商 boot0/U-Boot 引导链与全部硬件配置，eMMC 出厂备份未受影响。

---

## 1. 适配原理（源码级确认）

| 项 | 结论 |
|---|---|
| v44 上游 | `batocera-t527-orangepi-4a-44-20261122.img.gz`（官方 T527 目标） |
| v44 内核 | **Linux 5.15.147**，与掌机现役内核**同版本同源**（orangepi sun55iw3 树） |
| 板级匹配 | OPi 4A DTS 首行 `board = "A527", "A527-PRO2-AXP717C"` —— 与掌机板名完全一致 |
| 显示 | AW_DRM(DE/TCON) + `allwinner,panel-dsi`（init-sequence 在 DTB 中，HX8394 面板免驱动） |
| GPU | AW_DRM_PANFROST（Mali-G310） |
| PMU | AW_AXP2202_POWER（AXP2202@0x34 + AXP1530） |
| ADC | AW_GPADC（gpadc0 ch2-5，joypad 摇杆） |
| WiFi | AIC8800D80 SDIO 固件 + 内核模块 v44 rootfs 内置 |
| 手柄 | **rgp_joypad 是掌机厂商私有驱动，v44 内核无** → 自写兼容模块解决 |

## 2. 交付物（均在 a527-port/v44/）

| 文件 | 大小 | md5 | 用途 |
|---|---|---|---|
| worker_tf.img | 15,747,969,280 | caeb23498aef84631afdd7a912c46521 | TF worker 启动盘（完整 v44 + 厂商引导链） |
| p3_v44.img | 100,663,296 | 8116b542354cdee3e422ad99d82ce1f7 | eMMC p3 替换件（v44 内核+补丁 initramfs+vendor DTB） |
| batocera_v44.squashfs | 1,770,745,856 | 83aa01df2f0b2e8685da6caf9aea58da | eMMC p4 替换件（v44 主系统） |
| p5_v44.img | 1,073,741,824 | f2c948dbb555e534ee2549e8317dc06b | eMMC p5 替换件（boot 文件+vendor overlay+rufomaculata） |
| joypad/rgp_joypad.ko | 13,808 | 8b1506e5ce476e34b271dabccc87a270 | 手柄模块（vermagic 5.15.147 SMP preempt mod_unload aarch64） |
| p5work/vendor_v44.squashfs | 99,606,528 | fcbbf16559999f18b13e2846ad6e0b74 | 新 vendor overlay（含手柄模块） |
| custom.sh（a527-port-tools/） | — | 见文件 | 开机 insmod 手柄模块 + dropbear + WiFi 省电关闭 |

initramfs 改动（init_patched.sh）：boot_batocera 增加 rufomaculata（v44 独立 MAME 522MB）
作为 overlay 第二 lowerdir，文件缺失时自动跳过。

## 3. 关键设计决策

1. **boot.img 布局字节级重建**：v44 内核 Image 25.7MB > 原 23.1MB，无法原位补丁；
   p3_v44.img 按已验证布局模型整体重建：header(2048) → kernel@2048 →
   ramdisk@align(2048+kernel,2048) → **DTB@align(ramdisk_end,4096)，严格 173,030 B 安全边界** →
   trailer(997B 原样复制) → 零填充到 100,663,296。
2. **initramfs 保留现役版**：v44 自带 initramfs 只支持 squashfs-as-file 模式（boot 分区
   需容纳 1.65GB 文件，p5 仅 1GB 装不下）；现役 initramfs 支持 `emusystem@mmcblk0pN`
   分区模式，与厂商 U-Boot 自动填充的 `${partitions}` 配合工作。
3. **手柄模块无依赖**（input/pwm/gpio 全部内建）→ custom.sh `insmod` 直载，绕过
   modules.dep 依赖表问题。

## 4. 部署流程（⚠️ 写入前先备份、目标 TF 卡确认）

### 阶段 A：TF worker 试运行（eMMC 完全不动）
1. 选 **≥16GB** TF 卡，Rufus **DD 模式**写入 `worker_tf.img`
2. TF 卡插入掌机 → 开机（BROM 优先从 TF 引导，eMMC 不受任何影响）
3. 预期：v44 系统从 TF 运行，验证屏幕/手柄/WiFi/声音
4. 手柄模块由 custom.sh 从 /userdata（eMMC p6 现有副本）insmod
5. 不满意 → 拔卡重启即回 v42，零风险

### 阶段 B：从 TF 系统（或 eMMC 系统）写 eMMC
设备联机后用 flash_partition.py 逐分区写（上传→设备端 md5→dd→回读 md5）：
- p3 ← p3_v44.img（安全：p3 不被挂载）
- p4 ← batocera_v44.squashfs（**需在 TF 系统运行时写 eMMC**，eMMC p4 未挂载才安全）
- p5 ← p5_v44.img（同上）
6. 写完断电、拔 TF → eMMC 直接引导 v44
7. 回滚：write 备份 p3/p4/p5（stock/ 与 backup/ 目录，md5 已记录）逐分区写回

### 阶段 C：首次启动检查清单
- 屏幕点亮（panel-dsi + HX8394 init-sequence）
- 手柄（custom.sh 日志：`rgp_joypad 已加载`；`jstest /dev/input/js0` 验证轴/键）
- WiFi（AIC8800D80，v44 rootfs 自带固件）
- 音频、摇杆轴方向（若 LX/LY 与 RX/RY 互换，改 rgp_joypad.c 的 adc-channel-types
  解析或 DTB 值后重编模块）
- rufomaculata（独立 MAME）应作为 overlay lowerdir 出现在 /usr/bin/mame

## 5. 已知风险与缓解

| 风险 | 缓解 |
|---|---|
| bootm 对移位后的 DTB/trailer 解析失败 → 卡 logo | TF worker 先行验证同样布局；拔卡回退 |
| boot0 dram_para 注入 | DTB 严格 ≤173,030 B（已验证的安全边界） |
| 摇杆轴映射偏差（ABS_RX/RY 与 X/Y 对调） | 模块参数化，jstest 确认后微调重编（5 分钟） |
| v44 期待 FAT boot 分区（OPi 流程） | 已绕过：保留厂商 boot.img 流程 |
| eMMC p4/p5 写入时机 | 必须在 TF 引导的系统中执行，严禁在 eMMC 系统运行时写 eMMC p4 |

## 6. 构建环境复现

- 内核源码：orangepi-xunlong/linux-orangepi @ 5b956b7504（v44 pin），WSL Ubuntu-24.04
  + aarch64-linux-gnu-gcc 13.3.0；`make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- modules_prepare`
  （**必须 rm -rf .git**，否则 vermagic 带 "+" 导致 insmod 失败）
- 模块构建：joypad/ 目录 `make`（Makefile 内含 KDIR/ARCH/CROSS）
- 镜像来源：mirrors.o2switch.fr/batocera/orangepi-4a/stable/rc/（20261122 构建）
- 复现脚本：assemble_v44.py（组包+解压+GPT 解析）、build_p3_v44.py、build_worker_tf.py、
  patch_init.py、v44/bootfiles/（uImage/uInitrd/DTB 提取件）
