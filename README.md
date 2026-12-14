# Batocera v44 → A527 掌机（t5241_rg_t41）从零自移植

把掌机固件从 Batocera 42-dev 升级到 **Batocera v44**（官方 T527 构建），
保留厂商 boot0/U-Boot 引导链与全部硬件配置。状态：**可用**，母本镜像已定版。

> 本仓库只含脚本 / 补丁 / 文档。镜像、squashfs、内核源码等大文件不在此（见 `docs/MANIFEST.md`）。

## 目录导航

| 目录 | 内容 | 入口 |
|---|---|---|
| `docs/` | 技术档案、交付清单、分阶段记录 | `README_V44.md`（总览）· `PROJECT.md`（硬件/分区/启动链/坑）· `MANIFEST.md`（md5 校验） |
| `build/` | 镜像构建、GPT 解析、字节级补丁、校验 | `assemble_v44.py` · `build_full_img.py` · `build_p3_v44*.py` · `build_worker_tf.py` |
| `image-patch/` | initramfs 与分区内容补丁 | `init_v4.sh` · `patch_init_v4.py` · `patch_p1_extra.py` · `apply_patches.sh` |
| `device-boot/` | 设备通信 + 各阶段引导链应用脚本 | `a527_put.py` · `apply_*_v44*.ps1` |
| `fw-flash/` | TF/eMMC 刷写、克隆、回读校验 | `write_card.ps1` · `clone_card.ps1` · `verify_v3.ps1` |
| `bootfiles/` | boot 分区配置 | `batocera-boot.conf` · `extlinux.conf` |
| `channel/` | 交付给设备的 channel 文件 | `extra.sh` · `p5_boot_custom.sh` |
| `archive/` | 从 live DTB 提取的面板/板级 DTS | `panel-t41.dts` |
| `azahar/` | 3DS 模拟器 Azahar Qt 移植：设备脚本、崩溃加固补丁、取证 shim | `docs/README_AZAHAR.md`（移植+崩溃修复档案）· `device/azahar-qt-launch.sh` · `patches/patch_round4.py` |
| Knulli rootfs | `/` 是内存 overlay，重启丢失；官方 `knulli-save-overlay` 写回持久化 | `docs/README_KNULLI_OVERLAY.md`（512MB、验证流程、与 custom.sh 关系）|
| `tools/` | 同期诊断、嗅探、备份工具 | `boot_forensics.py` · `collect_bootchain.py` · `backup_system.py` |

## 快速路径

1. **先读** `docs/README_V44.md` — 适配原理、交付物 md5、部署三阶段
2. **查坑** `docs/PROJECT.md` — 分区布局、U-Boot 约束、已知不可行项
3. **校验** `docs/MANIFEST.md` — 母本镜像与各分区的 md5
4. **复现构建** `build/` 下脚本（脚本内路径硬编码到原工作区 `a527-port/v44`，需按实际路径调整）
5. **3DS 模拟器** `docs/README_AZAHAR.md` — Azahar Qt 移植、Vulkan/输入/OSD 适配与游戏内崩溃修复

## 关键结论

- v44 内核 `5.15.147` 与掌机现役同版本同源；板名 `A527-PRO2-AXP717C` 匹配
- 厂商私有 `rgp_joypad.ko` 不在 v44 内核 → 自写兼容模块，`custom.sh` 直载
- v44 initramfs 只支持 squashfs-as-file（boot 分区装不下 1.65GB）→ 保留现役分区模式 initramfs
- `DTB ≤ 173,030 B` 是已验证的安全边界
- **主线内核替换 / 换 ramdisk 均卡 U-Boot logo**，无 UART 无法定位；不要再试

## 硬性规则

- 写盘前先备份、明确目标 TF 卡
- Windows 生成的 `.sh` 推到设备前必须转 LF（`.gitattributes` 已保证仓库内存 LF）
- 固件三重验证：自有工具回读 + 7z 独立解析 + md5
