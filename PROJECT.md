# A527 / T527 掌机（Batocera v44）项目技术档案

最后更新：2026-11-30
状态：**可用**。母本镜像已定版，中文 / WiFi / ES 全部正常。

---

## 1. 设备概述

| 项 | 值 |
|---|---|
| SoC | Allwinner **T527**（sun55iw3p1），8×Cortex-A55 + HiFi4 DSP + RISC-V |
| GPU | Mali-G57 MC1（panfrost 可用） |
| 内存 | LPDDR3，**2048 MB**（`androidboot.dramsize=2048`），744 MHz |
| 屏幕 | 720×960 MIPI-DSI，4 lane，~60 Hz，pclk 48,451,724 |
| WiFi/BT | **RTL8723DS**（SDIO），外部模块 `8723ds.ko` |
| PMIC | **AXP2202**（+ AXP323 类协电源） |
| 输入 | `adc_gamepad`（`rgp_joypad.ko`），非触摸 |
| 系统 | Batocera v44（`batocera-t527-orangepi-4a-44-20261122`），内核 **5.15.147** BSP |
| 序列号 | `11475b09004207f2356` |
| 存储 | TF 卡启动（无 eMMC 使用） |

> 注意：设备**不是** Orange Pi 4A 开发板，而是同为 T527 的掌机。因为 Batocera 没有独立板型，
> 它跑的是 orangepi-4a 的镜像，但 DTB 是厂商定制的那份（含 panel/joypad/AXP2202）。

---

## 2. 交付物

| 文件 | 说明 | md5 |
|---|---|---|
| `a527_v44_ready.img` | **母本镜像**，15,758,000,128 B，刷任何 16 GB 以上卡 | `80afea4cdafc403a48c8b49317446219` |
| `extra_v29.sh` | extra.sh **v30**（含 LANG 修复） | `5f5b7843a1862c6cb404505c0ecc639c` |
| `k7/bsp-live.dtb` | 运行时 DTB（196,608 B），板级真相 | `0637fa99d01fb9c69e9b4bffebbc8237` |
| `k7/bsp-config.gz` | BSP 内核配置 | `37b8128ac5f0a09ac1be710504034bd4` |
| `archive/panel-t41.dts` | 面板 + 背光节点片段（从 live DTB 提取） | — |
| `k7/p3_orig_disk3.img` | 原厂 p3（96 MB），回滚用 | `02f24b29953c76b19a4c211dff9ae606` |

工具：`write_card.ps1`（整盘写+7 段校验）、`clone_card.ps1`（只读克隆）、
`finalize_golden.py`（重建 GPT）、`patch_p1_extra.py`（FAT 原地替换）、
`a527_ssh.py` / `a527_put.py` / `a527_get.py`（dropbear 无 sftp 的传文件方案）、
`k7/mk_boot.py`（重实现 mkbootimg）、`k7/write_p3.ps1` / `k7/restore_p3.ps1`。

---

## 3. 分区表（GPT，镜像内）

| # | 名称 | 起始 LBA | 偏移 | 大小 | 文件系统 |
|---|---|---|---|---|---|
| p1 | boot-resource | 73728 | 36 MB | 32 MB | **FAT16，卷标 `Volumn`** = 部署通道 `/mnt/ch` |
| p2 | env | 139264 | 68 MB | 16 MB | u-boot env |
| p3 | boot | 172032 | 84 MB | 96 MB | **Android boot image（ANDROID!）** |
| p4 | emusystem | 368640 | 180 MB | 2560 MB | squashfs（`hsqs`） |
| p5 | rootfs | 5611520 | 2740 MB | 1024 MB | ext4，`root=` |
| p6 | rootfs-data | 7708672 | 3764 MB | 10752 MB | ext4 → `/userdata` |
| p7 | UDISK | 29728768 | 14516 MB | 512 MB | 空 |

部署通道机制：镜像内 `/boot/boot-custom.sh`（由 S00bootcustom 调用）遍历
`/dev/mmcblk0p1` 等，挂 vfat 到 `/mnt/ch`，靠 **`A527CH`** 标记文件确认，
然后执行 `/mnt/ch/extra.sh`。所以 **p1 就是从 Windows 能看到的那个 32 MB 小盘**。

---

## 4. 启动链

```
TOC0 签名 boot0 (LBA 16 附近) → u-boot 2018.07 (boot_package.fex)
   → 读 p3 的 Android boot image（header v2, page 2048）
   → 解压内核到 0x40080000，DTB 由 boot image 的 dtb 字段提供
   → 跳转，内核按 /chosen/bootargs 启动
```

u-boot 实际下的 bootargs（从运行系统 `/proc/device-tree/chosen` 读出）：

```
console=ttyAS0 loglevel=7 earlycon=uart8250,mmio32,0x02500000
root=/dev/mmcblk0p5 init=/sbin/init partitions=boot-resource@mmcblk0p1:...:UDISK@mmcblk0p7
cma=64M gpt=1 rotate=1 module_blacklist=...rtw_8723ds,rtw_8723d,rtw_sdio,rtw_core
androidboot.hardware=sun55iw3p1 androidboot.dramsize=2048
```

**u-boot 不传 framebuffer**（`/chosen` 只有 `initrd-start/end`），所以 `console=tty0` 无设备可用。

---

## 5. 面板参数（`archive/panel-t41.dts`，可直接写驱动）

```
compatible    allwinner,panel-dsi     dsi,lanes 4   dsi,format 0
reset-gpios   <&pio 3 22 0>           reset-delay-ms 20
power0/power1-supply                  来自 AXP2202
timing        720×960 @60Hz  pclk 48,451,724
              hback 35  hfront 40  hsync 4   → htotal 799
              vback 16  vfront 30  vsync 5   → vtotal 1011
backlight     pwm-backlight，168 级，默认 150
init/exit     panel-init-sequence 39 条 DCS 命令 + <0x5140128 0x5500110>
```

---

## 6. 已知问题与踩过的坑（按重要性）

| # | 问题 | 结论 |
|---|---|---|
| 1 | **`worker_tf.img` 是截断的**：只有 30,757,752 扇区，而它自己的 GPT 声称 30,777,343 | 备份 GPT 完全不在文件里，p7 尾部也缺 → Windows 判定磁盘损坏并「修复」，把 GPT 写成 `altLba=0`。**这是早期反复黑屏的真正原因**，与卡无关 |
| 2 | 同一镜像的 p1 FAT16 声称 **128 MB**（`total32=262144`），分区只有 32 MB | Windows/vfat 都认为卷损坏；已在母本镜像里修正为 65536 |
| 3 | 中文界面不生效 | ES 用 gettext 加载 `emulationstation2.mo`，而 `extra.sh` 直接启动二进制、**没 export LANG** → 回落 C locale。v30 已修（`export LANG=$system.language.UTF-8`） |
| 4 | `Clear-Disk` 只清盘首/盘尾 1 MB | 15.7 GB 处的旧备份 GPT 不会被清，Windows 会用它回滚主 GPT |
| 5 | 可移动介质不支持 `Set-Disk -IsOffline` | 校验时无法用 offline/online 丢缓存，只能靠写后 `Flush` + 重读 |
| 6 | PowerShell 变量**不区分大小写** | `$Src`（参数）与 `$src`（流）是同一个变量，会互相覆盖 |
| 7 | 通过 `wsl bash -lc '...'` 传命令时 `$变量` 被外层吃掉 | 必须写成脚本文件再执行 |
| 8 | `scripts/config` 的 `-e` 短选项不可用 | 用 `--enable`；且 `DRM_SIMPLEDRM=y` 要求先 `DRM=y` |

---

## 7. 未验证 / 待办

- [ ] 手柄 A/B/X/Y 与摇杆映射（`es_input.cfg`：a=305 b=304 x=307 y=308，hat=16，轴 0/1/3/4）
- [ ] 横屏方向是否正确（`rotate.cfg=1`，可改 3 翻转）
- [ ] 长时间稳定性（已知可跑 20 分钟以上，建议挂一夜）
- [ ] `system.language=zh_CN` 在 ES 里是否所有菜单都翻译（`zh.xml` 只覆盖主题变量）

---

## 8. 关于升级内核（结论：暂不可行，原因已查实）

Linux 主线 **7.3.6** 里已经有 `sun55i-t527-orangepi-4a.dts`，但：

| 缺口 | 后果 |
|---|---|
| `sun55i-a523.dtsi` **没有 de/tcon/dsi/combo-phy 节点**，`sun6i_mipi_dsi.c` 无 a523 variant | **屏幕点不亮** |
| 主线**没有 AXP2202 驱动** | 电源/充电/电池不可用 |
| 无 `rgp_joypad`、无音频 codec | 手柄、声音缺失 |
| u-boot 不传 framebuffer，UART0 未引出 | **无任何调试通道** |

实测：把自编 7.3.6 内核写进 p3（写入与校验都通过），开机**卡在 u-boot 的 bootlogo 不动、
不重启、无新 COM 口**，说明内核在 USB gadget 枚举之前硬挂死，且无法观测。

**要继续这条路，前置条件是接 UART（`ttyAS0`，UART0 @0x02500000，115200）。**
接上后现有 p3 镜像无需修改即可出日志。

---

## 9. 操作手册

**刷一张新卡**
1. 插卡 → 跑 `WRITE_CARD.cmd` → 输入 `YES`
2. 等 `*** CARD WRITTEN AND VERIFIED ***`（7 个区域含 36 MB 处 p1、末尾 1 MB 备份 GPT）
3. 拔卡插机器开机

**只改 p1 里的部署文件**
- 卡插电脑会看到 32 MB 的 `Volumn` 盘；`extra.sh` 等直接覆盖即可
- 或 SSH 上去用 `a527_put.py`（dropbear 无 sftp，走 `cat > file` 的 stdin）

**改完 extra.sh 要重启才生效**（它只在开机时由 boot-custom.sh 执行一次）

**恢复 p3**
- `k7/RESTORE_P3.cmd`，源文件 `p3_orig_disk3.img`（原厂 96 MB）

---

## 10. 未来值得做的三件事（按性价比）

1. **把 5.15 这套变成可复现构建**：`orangepi-build` + `linux-orangepi` 分支
   `orange-pi-5.15-sun55iw3`（Makefile 就是 5.15.147）+ `orangepi4a.conf`，
   把我们的板级差异（面板、joypad、axp2202、wifi）做成 patch 集
2. **5.15.147 → 5.15.226**：吃掉 79 个 stable 补丁。5.15 LTS **2026-12-31 EOL**，这是最后窗口
3. 若哪天能接 UART，再回头做主线显示链路（参考 MidG971 的 A523 补丁集，同为 sun55iw3p1）

---

## 11. 可复现构建已验证（2026-11-30 实测）

`linux-orangepi` 分支 `orange-pi-5.15-sun55iw3` 已克隆（1.9 GB，浅克隆），
用厂商 defconfig 编译：

```sh
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- sun55i_t527_bsp_defconfig
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j16 Image dtbs
```

| 产物 | 大小 | 结论 |
|---|---|---|
| `Image` | 21,665,800 B | 与原厂 23,095,304 B 同量级（差异来自编译器版本与 config，属正常） |
| `sun55i-t527-orangepi-4a.dtb` | 184,336 B | **md5 `ae4ea8cf829122ea4b74a933f9d2462b`，与 Batocera 官方 `boot.tar.xz` 里的 dtb 字节完全一致** |

**这意味着构建链是可信的**：改 dts → 重编 dtb → 用 `k7/mk_boot.py` 塞回 p3，这条链路今天就能走通。

板级源码位置：
- `arch/arm64/boot/dts/allwinner/sun55i-t527-orangepi-4a.dts`（89,445 B，BSP 内唯一的 sun55i 板级 dts）
- `sun55iw3p1.dtsi`（SoC 级）
- 其中的 `panel_0: panel_0@0` 节点默认 `status = "disabled"`，`power0/1-supply` 是 `reg_cldo4`/`reg_cldo1`
- **厂商显示驱动源码**：`bsp/drivers/drm/panel/panel-dsi.c`（`panel-dsi-cm.c` 是另一份）

归档文件：`archive/bsp-Image-5.15.147-rebuilt`、`archive/bsp-orangepi-4a.dtb`、`archive/bsp-orangepi-4a.dts`。

---

## 12. 自编内核的尝试与结论（2026-11-30，已停止）

### 12.1 先记住这两个工具，能省几小时

**① 卡上 `init.log`**：`p3` 里的 ramdisk 是 gzip initramfs，`init` 脚本已带探测代码，
会把整个启动过程写到 **p1 的 `/mnt/ch/init.log`**：`/proc/cmdline`、device-tree、分区表、
dmesg 前 800 行、每个 `do_mount` 的结果、`boot_root_mounted`。
内核只要跑到 userspace 就有日志，**不用 UART、不用拆机**。

**② vermagic 必须与原厂一字不差**：`strings Image | grep -E "^5\.15\.[0-9]+ "`。
git 工作树有改动时 `scripts/setlocalversion` 会追加 `+`，变成 `5.15.147+`，
而 `/lib/modules/5.15.147` 对不上 → **所有模块加载失败**（WiFi 没了、ES 起不来）。
用一个**空的 `.scmversion` 文件**即可彻底屏蔽。

### 12.2 模块在哪

**在 initramfs 里**，不在 squashfs：`lib/modules/5.15.147/` 有 40+ 个 .ko
（`8723ds.ko` 3.8 MB、`aic8800_*`、`vin_v4l2.ko`…）。
`CONFIG_MODVERSIONS` 关闭，所以**只校验 vermagic 字符串**，不校验符号 CRC。
→ 想让新内核跑起来，把版本串设成 `5.15.147` 就不必重打 2.5 GB 的 squashfs。

### 12.3 自编内核能到哪一步（实测）

用「5.15.147 基础代码 + 设备 `.config` + 干净 vermagic」编出的内核：

| 检查项 | 结果 |
|---|---|
| 内核启动 / init / switch_root | ✅ 通过（`init.log` 完整，7.3 s 到 init） |
| WiFi | ✅ 上线，`192.168.0.26`，自动连接 |
| `/dev/dri/card0` `card1` `renderD128` | ✅ 都在 |
| DSI 连接器 | ✅ `card0-DSI-1 status=connected modes=720x960` |
| ES 渲染 | ✅ `GL renderer: Mali-G57 MC1 (Panfrost)`，`OpenGL ES 3.1 Mesa 26.2.5` |
| **屏幕显示** | ❌ 白上黑下，**DE 不出帧** |

故障点：
```
[drm] sunxi_de_atomic_flush timeout     每 67 ms 一次，无限重复
```
`bsp/.../sunxi_de.c:685` 的 flush 等 `hwde->update_finish`（DE 完成中断置位），
等 10 个 vblank 超时 → DE 完成中断与 vblank 都不来。

**决定性对比（同一块卡、同一份 DTB、同一个系统）**：

| 内核 | `dmesg \| grep -c "atomic_flush timeout"` | 屏幕 |
|---|---|---|
| 厂商 `5.15.147 (nas@nas) #64 Jun 28 2025` | **0** | 正常 |
| 自编 `5.15.147 (llj503@...) #1` | 持续增长 | 白上黑下 |

同一个数字、同一套硬件，一边 0 一边无限 —— 这不是配置问题，是驱动代码分叉。

### 12.4 为什么停：厂商源码没公开

| 证据 | 值 |
|---|---|
| 公开分支 `orange-pi-5.15-sun55iw3` HEAD | **2025-04-09**（5b956b750） |
| 另一分支 `-v1.2` | 2024-11-18（更旧） |
| 厂商内核 Image 里的编译时间 | **2025-06-28**（`#64 SMP PREEMPT`） |

差 2.5 个月，**那段改动（很可能含显示修复）没有公开**，无法复现其行为。
这不是配置、合并或工具链的问题。

### 12.5 保留的可复用资产
| 文件 | 说明 |
|---|---|
| `k7/p3_vendor.img` | 原厂 p3，**只读，不再覆盖**，回滚与打包的唯一来源 |
| `k7/initramfs_vendor.cpio` | 从 p3 解出的 initramfs（8.1 MB，含全部模块） |
| `k7/Image-147-clean` | 5.15.147 + 设备配置 + 干净 vermagic（WiFi/ES 可用，显示不可用） |
| `k7/Image-226-v147` | 5.15.226 代码 + 147 版本串（显示不可用） |
| `k7/repack_boot.py` | 只换内核、保留原厂 ramdisk+dtb 的打包器（含自校验） |

### 12.6 一次误判（2026-12-01 已证伪，勿再追）

换源码、换工具链都失败后，改用**调用图对比**：反汇编两边同名函数，把每条 `bl` 解析成
符号名，只比"调了哪些函数"。脚本 `k7/cmp_calls.py`。

`sunxi_de_enable` 的差异（只列厂商有、我们没有的）：

```
+ sunxi_tcon_top_clk_enable     ← TCON_TOP 时钟使能
+ clk_prepare_enable
+ reset_control_deassert
+ de_top_display_config
+ de_top_set_chn_mux
+ de_bld_output_set_attr
+ de_bld_get_chn_mux_port
+ __pm_runtime_resume
```

对应我们源码 `sunxi_de.c:873`：

```c
if (engine->disp_sys)                              /* disp_sys == NULL */
    sunxi_tcon_top_clk_enable(engine->disp_sys);   /* 永不执行 */
```

`disp_sys` 来自 DE 节点的 `sys` phandle，而厂商 DTB **本来就没有**这个属性
（两边 dmesg 都打印 `de use no display sys`）。所以：

**TCON_TOP 时钟从未使能 → TCON 不出帧 → DE 的 update_finish 不置位 → `atomic_flush timeout`**

#### 下一步（明天）

1. 看 `sunxi_device/sunxi_tcon_top.c` 里 `sunxi_tcon_top_clk_enable()` 的实现，
   确认传 NULL 是否安全
2. 若不能传 NULL：从 tcon_top 节点 `of_find_device_by_node()` 取 device，再无条件使能
3. 重编 → `dmesg | grep -c "atomic_flush timeout"` 应为 **0**
4. `cmp_calls.py` 我们那侧的函数长度算错（出现 rcu/kfree 等无关调用），
   需用 vmlinux 的 nm 邻居修正范围

### 12.7 2026-12-01 补充排除（仍未解决）

在 12.6 的误判证伪后，又做了四组对比，全部排除：

| 检查项 | 方法 | 结果 |
|---|---|---|
| **显示时钟** | `cat /sys/kernel/debug/clk/*/clk_{enable_count,rate,parent}` 两边对比 | **完全一致**：`de`=600M/pll-video3-4x、`dsi0`=150M/pll-peri0-150m、`tcontv`/`vo0-tconlcd0`=1188M、`displl_dsi_hs` en=0 两边都关 |
| **`sw_enable`** | 日志 `sunxi_de_enable finish sw en=%d` | 厂商 1 / 我们 0；但源码显示它只用于日志和 `signal_sw_enable_done`，**不改变 DE 编程** |
| **u-boot 显示移交** | 运行时 `/proc/device-tree` 找 `booting-*` | **两边都没有**该节点 → u-boot 未注入 → 厂商的 `sw_en=1` 来自不同版本逻辑 |
| **寄存器转储** | `/proc/lcd/`、`/dev/mem` MMIO | 厂商内核无 `/proc/lcd/`；`/dev/mem` 读 MMIO 返回 EFAULT（STRICT_DEVMEM） |

#### 走「跳过等待」验证 DE 是否出帧（已做）

`k7/patch_nowait.py` 把 `sunxi_de_atomic_flush` 的等待整段删掉：
`atomic_flush timeout` 归 0、DSI 报 `Configuration complete`、ES 运行 —— **屏幕仍白上黑下**。
证明不是"完成信号坏了"，而是 DE 根本没出帧。

#### 日志差异（不可定性）

```
厂商  sunxi_de_enable finish sw en=1
      [DSI] ..._atomic_enable start  → finish        (20 ms，无 PHY 日志)
我们  sunxi_de_enable finish sw en=0
      [DSI] ..._atomic_enable vrr_setp:0 start
      [PHY] sunxi_dsi_combophy_configure start / phy_config:0 Unset the lvl
      → finish                                        (411 ms)
```
无法判定：厂商的 PHY 驱动可能只是没有打印。

#### 停止理由

六次尝试（orangepi 分支、Tina SDK v1.4.6、REG-Linux 移植、chainsx 2026-05、
全志 v1.5.0、跳过等待改造）+ 厂商同款 Arm 工具链，全部同一现象。
所有可观测的量都已对齐，剩余差异在未公开驱动的寄存器序列里，
**没有 UART / 逻辑分析仪无法继续**。

---

## 13. 2026-12-01 下午：游戏启动链路（结论：仍不可用，但排除了全部外围）

### 13.1 修好的四处（都保留）

| 问题 | 根因 | 修法 | 持久化 |
|---|---|---|---|
| 启动器崩 `int('')` | `batocera-resolution` 按 **Wayland/wlr-randr** 写的，本机 ES 跑在 KMSDRM 上、没有合成器 | 前置检查、`_detect_primary_screen`、`currentResolution`、`currentMode`、`listOutputs` 全改为读 `/sys/class/drm` | `/mnt/ch/batocera-resolution.patched` → extra.sh 开机复制 |
| `[KMS] Error when switching mode` | ES 占着 DRM master | 试过 `video_driver=fbdev` → **该驱动没编译进 RetroArch**，无效 | — |
| 无 emulator 核心 | 镜像里一个 `*_libretro.so` 都没有 | 装 `mgba_libretro.so`（libretro buildbot aarch64） | `/userdata/system/cores/` → extra.sh 开机复制 |
| "缺少 BIOS" 警告 | mGBA 核心选项 `mgba_use_bios=ON` | 改 `mgba_use_bios=OFF` + `mgba_skip_bios=ON` | `/userdata/system/configs/retroarch/cores/` |

### 13.2 为什么仍然不能运行游戏（重要结论）

三次实验，结论一致：

1. ES 运行时 RetroArch → `[KMS] Error when switching mode`（拿不到 master）
2. 停掉 ES 后 RetroArch 用 `gl` → **整机挂死**（两次复现，ping 通但 sshd 不响应）
3. ES 自己**从不做 modeset**，它直接继承 u-boot 初始化好的显示状态

**⇒ 这块屏的 DE 只在 u-boot 初始化那一次是正确的，任何第二个 KMS 客户端重新 modeset 都会让显示管线崩掉。**

这与第 12 节"自定义内核点不亮"是**同一个根因**。游戏能否运行，卡在和内核升级完全相同的障碍上——与启动器 / BIOS / 核心 / 视频驱动无关，这些已全部排除。

### 13.3 事故与恢复（教训）

为静音启动，我改了 `/etc/init.d/rcS` 第一行：

```sh
exec >>/var/log/rc-boot.log 2>&1     # 错误写法
```

`/var/log` 未就绪时这个重定向失败会**终止整个 rcS**，随后 `batocera-save-overlay` 把它存进
`/boot/boot/overlay`（squashfs），开机由 initramfs 展开 → 每次开机 rcS 立即退出 → 无服务、
只有登录提示，且 PAM 因 `/run` 缺失而报 `could not obtain user info (root)`。

**恢复**：`k7/FIX_BOOT.cmd` 用母本镜像的 p5（1 GiB）覆盖回去，顺带删掉那个 overlay。
数据分区 p6/p8 不受影响。

**教训**：
- 不要再改 `rcS`。静音应该只改 initramfs —— 在 `switch_root` 前 `exec >>/dev/null 2>&1`，
  子进程继承即可，失败面小得多。
- 写 `/etc` 之前先想清楚它会不会被 `batocera-save-overlay` 持久化。

### 13.4 u-boot env 的 CRC 算法（本次逆出，很有用）

```
p2 (env 分区) 布局：
  byte 0..3              crc32(小端)，覆盖 byte 4 .. 0x20000
  byte 4 ..              NUL 分隔的 key=value
  ENV_SIZE               0x20000（128 KiB），已验证与存储值完全吻合
```

工具 `k7/patch_env_loglevel.py`：备份 `/mnt/ch/env_backup_1201.bin`，等长替换
`loglevel=7`→`loglevel=0`，重算 CRC 回写。**已应用**，`/proc/cmdline` 确认生效。

有了这个算法，以后改 cmdline（`quiet`、`init=`、`console=`）都可以安全进行。

### 13.5 启动静默的最终状态

- env `loglevel=0`：内核从 0 秒起不打印（**已生效**）
- initramfs：`switch_root` 前把 init 的 stdout 重定向到 `/dev/null`（**已刷进 p3**）
- 仍有少量文字：来自 u-boot 自身。要彻底清除需改 env 的 `bootdelay`/u-boot 静默参数，
  现在有 CRC 算法可以安全操作。
