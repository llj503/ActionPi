# 第二轮：黑屏根因修复 + FAT32 通道 + userdata

## 1. 上一轮为什么黑屏

`p3_v44.img` 里 v44 的内核 Image 有 **25,737,728 字节**，加载到 `0x40080000` 后
结束于 `0x4190BA00`；而 boot.img 头部仍然写着宿主的 `ramdisk_addr = 0x41900000`
→ **内核尾部被 ramdisk 覆盖了 47,616 字节**。

宿主原厂内核只有 23,095,304 字节，到 `0x41608A88` 结束，留了 2.5 MB 空隙，所以从没暴露。

修复：把头部 `ramdisk_addr` 改成 `0x43000000`（第 20 字节，小端 u32）。

```
kernel   0x40080000 .. 0x4190BA00
ramdisk  0x43000000 .. 0x4327685D     间隙 24,069,632 B
dtb      0x40000100 (173 KB)          在 kernel 之下，未动
```

产物：`p3_v44_fix.img`（md5 `9c1a1945a4c1440cd708c5d53ee0962a`）

## 2. 这一轮新增的三件事

### 2.1 p5 增加 `/boot/boot-custom.sh`（开机钩子）

v44 的 `/etc/init.d/S00bootcustom` 会执行 `/boot/boot-custom.sh`。而 `/boot`
就是 **p5 根目录**，所以这个钩子不依赖 userdata、不依赖 SSH，开机第一秒就跑。

它在后台（不阻塞启动）做四件事：

1. 扫描 `/dev/mmcblk{0,1,2}p1`、`/dev/sd{a,b}1`，找带标记文件 `A527CH` 的 **FAT32 分区**
2. 把 cmdline / 块设备 / 挂载表 / dmesg 全部写到该分区的 `bootlog.txt`
3. 执行该分区上的 `extra.sh`（insmod 手柄 + WiFi，日志写 `extra.log`）
4. 45 秒后再写一份 `bootlog2.txt`（含 ip、/proc/modules、ES 进程、DRM 状态）

**这就是零成本迭代通道**：卡插回电脑，`bootlog.txt` 就在普通盘符里，
不用管理员权限、不用 SSH，改 `extra.sh` 也只是往 FAT32 里换个文件。

### 2.2 p6 格式化成 ext4（10.5 GiB）

v44 的 `S11share` 用 `batocera-part share_internal`（= /boot 的下一个分区 = p6）挂 `/userdata`，
挂不上就退回 256 MB tmpfs —— ES 大概率起不来。所以预先做一个干净的 ext4，
`S12populateshare` 首次启动会自己把 `/usr/share/batocera/datainit` 铺进去。

### 2.3 GPT 修复（让 Windows 能看见 p1）

镜像里的 GPT 头 `AlternateLBA=30777343` 是 **14.68 GiB 原机**的最后 LBA，
而卡是 116 GiB → Windows 判定 GPT 非法，退化成 MBR（于是只看到一个 2 TB 的假分区）。
脚本重写主 GPT 头 + 在卡末尾写入备份 GPT（`AlternateLBA=244306943`），
分区表内容/偏移完全不变，只是让 Windows 认它。

## 3. 怎么写入

**右键 `RUN_apply_patch_as_admin.cmd` → 以管理员身份运行**

脚本会：

| 步骤 | 内容 |
|---|---|
| 身份校验 | 盘大小、`EFI PART`、p3=`ANDROID!`、p4=`hsqs`、p6 抽样全零 |
| 写 GPT | 主头 @512，备份 @125,085,153,792 |
| 写 p3 | 96 MiB 全量（`p3_v44_fix.img`） |
| 写 p5 | 1024 MiB 全量（`p5_v44b.img` = 原 p5 + boot-custom.sh） |
| 写 p6 | 18 个非零块 = 72 MiB（稀疏 ext4） |
| 回读校验 | 每 4 MiB 块比对 md5，共 298 块 |
| 播种通道 | 把 `channel\*` 拷到 p1，日志给出盘符 |

合计写入 **1192 MiB**，日志 `apply_patch.log`，成功标志：
`RESULT: MATCH - all chunks written and verified`

## 4. 插回掌机后怎么判断

| 现象 | 结论 |
|---|---|
| 屏幕亮、出现 Batocera 启动动画 / ES 界面 | 显示链路通了，进第 5 节 |
| 仍然黑屏，但卡里 `bootlog.txt` 有内容 | 内核起来了，userspace 也起来了 → 看 dmesg 里的 panel/drm 报错 |
| 黑屏且 `bootlog.txt` 不存在 | 内核或 initramfs 阶段就挂了 |
| 黑屏且 p1 完全没被动过 | 连 init 都没跑到 |

## 5. 通道文件说明（p1 根目录）

| 文件 | 作用 |
|---|---|
| `A527CH` | 通道标记，删了就不认这个分区 |
| `extra.sh` | 开机执行的脚本，随便改，CRLF 会自动清掉 |
| `wifi.txt` | 第 1 行 SSID、第 2 行密码（当前已写入 `36OJDCWiFi-E378`） |
| `rgp_joypad.ko` | 自编译手柄驱动（vermagic 5.15.147 精确匹配） |
| `8723ds.ko` | 原厂 mac80211 版 WiFi 驱动（3.8 MB，v44 内建了 mac80211/cfg80211） |
| `aic8800_bsp.ko` / `aic8800_fdrv.ko` | 原厂 AIC8800 SDIO 驱动，vermagic 与 v44 一致 |
| `bootlog.txt` / `bootlog2.txt` / `extra.log` | 设备写回来的日志 |

`extra.sh` 按 **rtw_8723ds → 8723ds → aic8800** 三档依次试，哪档能出 `wlan0` 就用哪档。

> v44 自带动 `/usr/sbin/dropbear` 且 `S50dropbear` 默认启动（`system.ssh.enabled` 未设 = 开），
> root 密码 `linux`。所以 WiFi 一通，SSH 就在。DHCP 拿不到地址时会退回静态 `192.168.0.26/24`。

## 6. 还没做的

- 手柄驱动只在 `extra.sh` 里 insmod，adc 通道映射待验证
- eMMC 三个分区（p3/p4/p5）还没写，等 TF 上验证通过后再做分区到分区克隆
