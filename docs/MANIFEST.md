# 交付清单与校验方法

生成时间：2026-11-30
目录：`F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44\`

---

## 1. 核心交付物（必须保留）

| 文件 | 大小 | md5 | 用途 |
|---|---|---|---|
| `a527_v44_ready.img` | 15,758,000,128 | `80afea4cdafc403a48c8b49317446219` | **母本镜像**。刷任何 ≥16 GB 的 TF 卡 |
| `PROJECT.md` | — | — | 完整技术档案（硬件/分区/启动链/坑） |
| `k7/KERNEL-REBUILD-CHECKLIST.md` | — | — | **换内核检查清单**：必查两项、完整命令、观测手段、已知不可行项 |
| `extra_v29.sh` | 104,302 | `5f5b7843a1862c6cb404505c0ecc639c` | extra.sh v30 源码（中文修复版） |
| `k7/wsl_mount.log` 等临时日志 | — | — | 可删 |

## 2. 板级真相（可重建驱动的原始数据）

| 文件 | 大小 | md5 | 说明 |
|---|---|---|---|
| `k7/bsp-live.dtb` | 196,608 | `0637fa99d01fb9c69e9b4bffebbc8237` | 运行系统的 DTB，含 panel/AXP2202/rgp_joypad |
| `k7/bsp-config.gz` | 39,068 | `37b8128ac5f0a09ac1be710504034bd4` | BSP 内核 .config |
| `archive/panel-t41.dts` | 54 行 | — | 面板 + 背光节点，可直接改成驱动 |
| `k7/p3_orig_disk3.img` | 100,663,296 | `02f24b29953c76b19a4c211dff9ae606` | 原厂 p3（5.15.147 内核），回滚用 |

## 3. 实验用产物（内核 7.3.6，已验证不可用，留作记录）

| 文件 | 大小 | md5 |
|---|---|---|
| `k7/Image-7.3.6` | 53,242,368 | `fd69a9cb992c9d0d811f9e246da31d41` |
| `k7/t41-test.dtb` | 25,101 | `667f1836b7cb5e84dbd0c9a5b462132d` |
| `k7/boot_stage3.img` | 53,272,576 | `9e3b6d28bb8dde427c026e65a5f412cf` |

> 结论：能在 p3 里写入并让 u-boot 接受，但内核在 USB 枚举前硬挂死；
> 无 UART 无法诊断。详见 PROJECT.md 第 8 节。

## 4. 工具

| 文件 | 作用 | 是否需要管理员 |
|---|---|---|
| `WRITE_CARD.cmd` + `write_card.ps1` | 整盘写母本镜像 + 7 段回读校验 | 是 |
| `CLONE_CARD.cmd` + `clone_card.ps1` | **只读**克隆已知能跑的卡 | 是 |
| `READ_CARD.cmd` + `read_card.ps1` | **只读**分析卡（GPT + 指纹对比） | 是 |
| `k7/WRITE_P3.cmd` + `write_p3.ps1` | 只替换 p3（带 ANDROID! 身份校验） | 是 |
| `k7/RESTORE_P3.cmd` + `restore_p3.ps1` | p3 回滚 | 是 |
| `finalize_golden.py` | 把备份 GPT 挪到镜像真实末尾 | 否 |
| `patch_p1_extra.py` | 在 FAT 里原地替换 extra.sh | 否 |
| `k7/mk_boot.py` | 重实现 mkbootimg（Android boot v2） | 否 |
| `build_full_img.py` | 从分区片段组装完整镜像 | 否 |
| `a527_ssh.py` | 走 dropbear 执行命令（无 sftp/scp） | 否 |
| `a527_put.py` / `a527_get.py` | 上下传文件（stdin/Base64） | 否 |
| `k7/rebuild_bsp.sh` | 用厂商 defconfig 重建 BSP 内核 | 否 |

## 5. 校验方法

**镜像是否完整**
```bash
md5sum a527_v44_ready.img
# 期望 80afea4cdafc403a48c8b49317446219

# 独立确认 GPT 结构（不依赖本项目的任何代码）
7z l a527_v44_ready.img
# 期望 Type = GPT，7 个分区：
#   0.boot-resource.fat 33554432 / 1.env.img / 2.boot.img / 3.emusystem.img
#   4.rootfs.img / 5.rootfs-data.img / 6.UDISK.img
```

**卡上内容是否正确**（需要管理员）
```
WRITE_CARD.cmd  → 结尾必须是 *** CARD WRITTEN AND VERIFIED ***
```

**机器是否正常**
```bash
python a527_ssh.py 'cat /mnt/ch/stage.txt; pidof emulationstation; cat /sys/class/backlight/*/brightness'
# 期望 stage=idle，ES 有 pid，backlight 约 133
```

## 6. 已知的坑（操作时注意）

1. **别用非 Rufus 的烧录工具**。历史上三次「烧完卡是坏的」都不是 Rufus 干的；
   `WRITE_CARD.cmd` 是唯一经过 7 段回读校验的写入方式。
2. **插回电脑时如果 Windows 弹「需要初始化磁盘」，点取消**。
3. 卡的 p3 被改过之后，**不要**直接拿去开机，先确认 `kernel_size`：
   - 23095304 = 原厂（可启动）
   - 53242368 = 7.3.6 实验版（会卡 logo）
4. `extra.sh` 只在开机时由 `boot-custom.sh` 执行一次，改完必须重启。
