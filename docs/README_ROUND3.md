# A527 掌机 Batocera v44 移植 —— 第三轮：卡不可启动的真正原因

## 一句话结论

**上一轮写的"符合规范"的 128 项 GPT 分区表，把 boot0 打死了。**

Allwinner 的 GPT 惯例是 **分区项数组只能放在 LBA 2..15**，因为 **boot0 固定从 LBA 16（字节 0x2000 / 8192）开始**。
`gpt2_entries.bin` 是 16384 字节（128 × 128），写在字节 1024，覆盖 **1024..17407**，
正好把 boot0 的头 9216 字节全部清零 —— boot0 前 4 字节是 ARM 跳转指令 `de 04 00 ea`，
一旦为 0，BROM 就认为这张卡没有引导代码，直接跳到 eMMC。所以：

> 插卡 → 震一下（电源管理 IC 的上电震动）→ 黑屏 → 连内核都没跑。

这解释了全部现象：黑屏、没有 `bootlog.txt`、`extra.log` 不存在、WiFi 从来没起来。

## 卡上取证（`rom_dump/head.bin`，32 KiB）

| 位置 | 期望 | 实际 |
|---|---|---|
| LBA 0 字节 510 | `55 AA` | `55 AA` ✓ |
| **LBA 16 / 8192** | `de 04 00 ea "eGON.BT0"` | **全 0** ✗ |
| LBA 1 / 512 | `EFI PART`，CRC 自洽 | `EFI PART`，但 `entrylba=73696` 指向**全 0 区域** ✗ |
| 字节 1024..17407 | 分区项 | **== `gpt2_entries.bin`，CRC 0xDA5DD589** ✓（就是我们写的） |

`ent2.bin`（从 LBA 73696 读 16 KiB）= **全 0**，所以那个 `ecrc=0x043B6E43` 的头部指向空气，
整张分区表在 Linux 眼里是无效的 —— 即使 boot0 还活着，`/dev/mmcblk0pN` 也不会生成。

同时确认：`worker_tf_fix.img` 的 0..16 MiB 里 boot0 是好的（8192 处 `de 04 00 ea "eGON"`），
u-boot 包在 12 MiB 处（`sunxi-package`），第一段非零数据只到 14,267,364 字节。

## 另一个独立的坑：`alternate_lba` 指错

原厂（以及我们的 gpt2）表里 `alternate_lba = 30777343`，那是 15.7 GB 镜像的末尾；
而这张卡实际是 **125,085,155,328 字节 / 244,306,944 扇区**。Linux 5.15 的
`efi_partition()` 会检查这个字段，不匹配就整盘标记为不可分区 —— **一个分区节点都不生成**，
initramfs 自然什么都挂不上，然后卡在 `while [ $boot_root_mounted = n ]` 这个**死循环**里，
永远黑屏。这条也一并修掉了。

## 修法（`apply_v3.ps1`，一次写三样东西）

| 顺序 | 内容 | 位置 | 说明 |
|---|---|---|---|
| 1 | `boot0_uboot_16m.bin` | 0 .. 16,777,216 | 从 `worker_tf_fix.img` 取回，恢复 boot0 + u-boot 包 |
| 2 | `gpt4_*.bin` | LBA 0 / 1 / 2..3 / 倒数 3 扇区 | **8 项 × 128 B = 1024 B，只占 LBA 2..3**，离 LBA 16 有 12 个扇区余量 |
| 3 | `p3_v44c.img` | 88,080,384 .. 188,743,680 | 带日志埋点的 boot 分区 |

**永远不写 LBA 4..73727**，所以 boot0 和 u-boot 包不会再被碰。
分区边界、名字、类型 GUID、磁盘 GUID 全部逐字节沿用原厂（已核对 `stock entries == ours`）。
写完之后不做 `diskpart`、不挂载、不分配盘符 —— 上几轮"写成功但读回来是旧的"就是 Windows 缓存和
`diskpart rescan` 搅的。校验只靠重新打开句柄裸读。

gpt4 自检结果（按 Linux `efi_partition()` 的规则）：

```
primary  mylba=1 alt=244306943 fu=73728 lu=244306940 entrylba=2 n=8 esz=128 hdrcrc_ok=True ecrc=0x2138FEB2
backup   mylba=244306943 alt=1 fu=73728 lu=244306940 entrylba=244306941 n=8 esz=128 hdrcrc_ok=True
分区项 0..6 == 原厂逐字节相同（boot-resource / env / boot / emusystem / rootfs / rootfs-data / UDISK）
```

## 第三个改动：initramfs 里塞了日志探针

p3 换了新的 ramdisk（`rd_v3.gz`，内核与 DTB 一个字节没动，
DTB totalsize 仍然是 173,030，`ramdisk_addr` 仍是 0x43000000）：

1. init 一跑起来（`switch_root` 之前）就去找带 `A527CH` 标记的 FAT32 分区，
   找不到就扫 `/sys/class/block/*` 的所有分区节点；
2. 往 `init.log` 写：`/proc/cmdline`、device-tree compatible、`/proc/partitions`、
   每个块设备的 removable/sectors、**每个盘 LBA0/LBA1/LBA16/p1/p3/p4/p5/p6 的前 16 字节裸数据**、
   `/proc/mounts`、完整 `dmesg`；
3. 每一次 `do_mount` 成功或失败都记一行；
4. **把上游那个无限重试循环改成最多 3 轮**（上游写的是 `while [ $boot_root_mounted = n ]`，
   挂不上就永远循环 —— 这就是"黑屏不动"的机制）；
5. 挂了就**自己扫盘**找 `boot/batocera`，完全不依赖 cmdline 里的 `root=` / `partitions=`
   （U-Boot 环境变量是给 eMMC 写的，很可能指到内置存储去了）；
6. 最后如果还是没起来，记一行然后 `exec /bin/ash`，不再无声卡死。

## 你要做的事

1. 拔卡插读卡器；
2. 右键 `RUN_apply_v3_as_admin.cmd` → 以管理员身份运行；
3. 看到 `RESULT: ALL MATCH - card is bootable + instrumented` 就安全弹出；
4. 插卡开机（这次一定要看到 boot0 跑起来）。

## 结果怎么判读

开机后再把卡插回电脑，跑 `RUN_dump_card_as_admin.cmd`（或直接看 p1 根目录）：

| 现象 | 含义 | 下一步 |
|---|---|---|
| 有 `init.log`，里有 `boot/batocera` | 内核+initramfs 都活着，卡在根文件系统/显示 | 看 log 末尾，大概率是 display/panel |
| 有 `init.log`，但扫不到 `boot/batocera` | 分区表还没被内核接受 | 看 log 里 LBA1/p5 的裸数据对不对 |
| 有 `init.log`，里面 dmesg 末尾是 panic | 内核起来了但崩了 | dmesg 直接给答案 |
| **没有 `init.log`** | 内核根本没跑起来 | boot0/u-boot 阶段问题，下一轮查 `bootcmd` 与 DTB 装载 |
| 屏幕有文字 | fbcon 绑上了，直接把 log 抄下来 | 同上 |

## 本轮产物

| 文件 | 大小 | md5 |
|---|---|---|
| `boot0_uboot_16m.bin` | 16,777,216 | `f3120650353ee646b75ba90b3e430758` |
| `gpt4_mbr.bin` | 512 | `1646a0b89d924ba56739126a11153753` |
| `gpt4_primary_hdr.bin` | 512 | `d55690cc802db27a30f20ba5bbe1b849` |
| `gpt4_entries.bin` | 1,024 | `7ae5f29f9251a9498fa3d0fead4416e5` |
| `gpt4_backup.bin` | 1,536 | `59d5346582f08f17c7d01de5be4da659` |
| `p3_v44c.img` | 100,663,296 | `77f332500a9acf1368c2a2f04d0351a9` |
| `rd_v3.gz` | — | ramdisk（含插桩 init，15,993 B） |

工具链：`cpio_newc.py`（cpio newc 读写，往返字节一致）、`patch_init_v3.py`（生成 `init_v3.sh`）、
`build_p3_v44b.py`（重打 p3）、`make_gpt4.py`（生成 boot0 安全 GPT）、`apply_v3.ps1`（写卡）。

已废弃：`apply_gpt2.ps1` + `gpt2_*`（128 项表，会打掉 boot0）、`apply_patch.ps1`、
`apply_p1sb.ps1`（p1 的 BPB 修正内容已经通过 `p1_patched.img` 落到卡上了）。

---

## 附录：`apply_v3.ps1` 第一次跑报的两个问题（都无害）

```
[16:59:48] p3 written
[16:59:49] verify gpt4_mbr.bin MISMATCH
[16:59:49] verify gpt4_primary_hdr.bin OK
[16:59:49] verify gpt4_entries.bin OK
[16:59:49] ERROR: ... "The drive cannot find the sector requested."
```

**写全部成功了**（boot0 → gpt4 → p3 三步都走完并 Flush），挂掉的是**读回校验**。两个原因：

1. **`MISMATCH` on LBA 0 是假警报。** `gpt4_mbr.bin` 和原厂 MBR 只差 3 个字节 ——
   保护分区的 size 字段：原厂 `0xFFFFFFFF`，我写成 `disk_sectors-1 = 244306943`。
   两个都合法（`0xFFFFFFFF` 就是"整盘"的经典写法，UEFI 规范也接受）。
   现在已经把 `gpt4_mbr.bin` 改成**原厂 MBR 逐字节相同**（md5 `a84dd93b…`），这类误报不会再出现。

2. **`The drive cannot find the sector requested` = ERROR_SECTOR_NOT_FOUND。**
   .NET `FileStream` 默认 4 KiB 缓冲：我只想要 1536 字节（备份 GPT 的 3 个扇区，正好贴着卡尾），
   它内部却发起一次 **4096 字节**读 → 越过介质末尾 → 报错。
   和之前 `dump_card.ps1` 读 tail 那次是同一类错误。
   修法：`FileStream` 用 **bufferSize = 1**（关缓冲，按请求长度精确读）。
   `apply_v3.ps1` 和 `verify_v3.ps1` 都已改。

**结论：卡大概率已经就绪**，只差一次只读复核（`RUN_verify_v3_as_admin.cmd`，读 112 MiB，约 10 秒，
只在必要时补写那 512 字节 MBR）。看到 `RESULT: VERIFIED` 就可以直接开机。

---

# 第四轮：卡在 logo 的真正原因（DTB 偏移错位）

## 症状

boot0/u-boot 已修好（GPT 有效、boot0 就位、7 个分区 Windows 都能认），开机出**原厂 logo**，
然后永久卡住。p1 里**没有 `init.log`** —— 说明 initramfs 的 `/init` 一次都没跑。

## 从 U-Boot 环境变量里挖到的关键事实

p2（`env` 分区）解析成功：`env_t = crc32(4) + flags(1) + data(0x20000-5)`，CRC 校验通过。

```
console=ttyAS0
nand_root=/dev/nand0p4        ← setargs_nand 用的就是这个
mmc_root=/dev/mmcblk0p5
loglevel=4
bootcmd=run setargs_nand boot_normal
boot_normal=sunxi_flash read 45000000 boot;bootm 45000000
setargs_nand=setenv bootargs earlycon=... console=${console} loglevel=${loglevel} \
             root=${nand_root} init=/sbin/init partitions=${partitions} cma=64M ... \
             gpt=1 pd_ignore_unused=1 systemd.debug_shell=${console} console=tty0 panic=20
```

两个结论：
- **`console=tty0` 已经在 bootargs 里**，所以内核只要跑到 fbcon 就该出字。屏幕上一个字都没有
  → 内核死得比 console 初始化还早。
- **`panic=20`**：panic 会在 20 秒后自动重启。屏幕一直不动 = **没有 panic，是直接死/挂**。
- `root=/dev/nand0p4` 指的是**内置 eMMC**，不是 TF 卡（所以 initramfs 必须自己找卡）。

## 根因：`android_image_get_end()` 与 DTB 实际位置差了 2048 字节

vendor U-Boot 的 android loader 是这样定位追加 DTB 的（**不扫 FDT magic，直接算**）：

```
offset = android_image_get_end(hdr) - (ulong)hdr
       = 2048 + ALIGN(kernel_size, 2048) + ALIGN(ramdisk_size, 2048)
```

| | kernel | ramdisk | `android_image_get_end` | DTB 实际位置 | 差 |
|---|---|---|---|---|---|
| **原厂 p3** | 23,095,304 | 2,593,810 | 25,694,208 | 25,694,208 | **0** ✅ |
| **我们之前的 p3** | 25,737,728 | 2,591,229 | 28,334,080 | 28,336,128 | **+2048** ❌ |

我们的 ramdisk 正好让 `ALIGN(r,2048)` 落在 4096 的偶倍数上，于是 DTB 被推到了
`android_image_get_end` 之后 2048 字节。U-Boot 于是把一个**零填充区**当 DTB 传给内核：
没有 FDT → 找不到串口/显示/内存节点 → 内核在 console 初始化之前就死了 →
fbcon 不出字、initramfs 不执行、`panic=` 也没机会触发。**和现象完全吻合。**

原厂镜像之所以没事，纯粹是它的 ramdisk 尺寸刚好让这两个值相等。

## 修法（`p3_v44e.img`，md5 `1694f51b1da54a77c0611b1c8e273978`）

1. **给 ramdisk gzip 尾部补 2048 个 0**（内核 gunzip 到 deflate 流结束就停，尾部字节被忽略），
   使 `android_image_get_end == DTB 偏移 == 28,336,128`，几何与原厂一致。
2. **ramdisk_addr 保持 0x43000000**。v44 内核 `image_size = 26,214,400`，
   实际占用 `0x40080000..0x41980000`；原厂的 0x41900000 会被 BSS 压住 512 KB。
   0x43000000 距内核尾部 23.6 MB，距 `sunxi_flash read` 的装入地址 0x45000000 还有 32 MB。
3. **头部/DTB/厂商字符串表全部取自真正的 `stock/p3_boot.img`**，只改 `kernel_size`/`ramdisk_size`/`ramdisk_addr`。
4. **init_v4.sh**：可移动磁盘（`/sys/block/*/removable == 1`）上带 `boot/batocera` 的分区
   现在**优先于 cmdline 的 `root=`**，保证一定从 TF 卡启动而不是 eMMC（`nand0p4`）；
   拿不到 `partitions=` 时把 userdata 猜成同盘的 p6。

## 开机时请留意

`panic=20` 意味着：**如果屏幕闪了一下、logo 重新出现，就是内核 panic 后重启了** ——
这个信息很重要，请告诉我。一直静止不动则是"死在内核早期"，DTB 之外还有问题。

---

# 第五轮：换对照组——怀疑 p3 根本没被执行

## 为什么换思路

四版 p3（`p3_v44` → `p3_v44_fix` → `p3_v44c` → `p3_v44e`）烧上去，**症状一个字节都没变**：
原厂 logo，永久静止。而改 boot0/GPT 时症状立刻变了（黑屏 → 出 logo）。
这个对比说明：**卡上的 boot0/u-boot 在跑，但卡上的 p3 内容对结果毫无影响。**

所以下一刀不切内核，切**变量隔离**：把**真正的原厂 p3 写回去**，同时给 U-Boot 环境塞两个标记。

## 标记怎么用

环境变量分区 p2 的格式（实测 `env_t = crc32(4) + flags(1) + data[0x20000-5]`，CRC 覆盖 flags+data）：

```
bootcmd     = setenv m1 1;saveenv;run setargs_nand boot_normal
boot_normal = sunxi_flash read 45000000 boot;setenv m2 ${?};saveenv;bootm 45000000
```

`;` 分隔的命令在 U-Boot 里即使前一条失败也会继续，所以标记一定会被写下去。
开机后 dump 一次 p2，四种结果：

| 读到的 | 结论 |
|---|---|
| **没有 `m1`** | 卡的 U-Boot 根本没执行 `bootcmd`（logo 之后卡死） |
| `m1=1`，没有 `m2` | `boot_normal` 没跑（`setargs_nand` 失败） |
| `m1=1`，`m2=0` | `sunxi_flash read 45000000 boot` **成功**，`bootm` 已被调用 → 问题在内核/镜像解析 |
| `m1=1`，`m2≠0` | **读 `boot` 分区失败** → U-Boot 根本没读到我们的 p3（这就是根因） |

额外白捡一个大礼：`saveenv` 会把**运行时展开后的 `bootargs`** 一起存进 p2，
所以这一次 dump 能第一次看到真正的 `partitions=…`（U-Boot 用哪几个 mmc 分区名）、
`root=`、`console=`，不用再靠猜。

## 本次写入

| 目标 | 内容 | 位置 |
|---|---|---|
| p3 | **原厂 `stock/p3_boot.img`**（md5 `7748e9c1…` 的内核那版） | 88,080,384 |
| p2 | `p2_marked.bin`（原厂 env + 两个标记，CRC 重算 `0x4a9e3044`） | 71,303,168 |

boot0 / u-boot / GPT / p1 / p4 / p5 / p6 全部不动。脚本先把当前 p2 dump 到
`rom_dump/p2_before.bin` 存档，出问题可以用 `stock/p2_env.img` 原样还原。

## 结果判读

- 原厂 p3 **能进系统** → 卡上的启动链路完全正常，问题 100% 在我们的 p3 内容（内核/ramdisk/DTB）；
- 原厂 p3 **还是停在 logo** → 卡的 p3 从来没被执行过，方向要转到 U-Boot 的 `bootcmd`/分区名/存储设备选择；
- 配合 `m1`/`m2`/`bootargs` 三者，基本能一次定位到具体哪一步。

---

# 第六轮：CRASHDUMP 屏幕 = 启动链路全通，改用原厂内核

## 这一刻确认的事实

对照实验（原厂 p3）开机后，logo 之后出现：

> **CRASHDUMP NOW, PLEASE CONNECT TO TIGERDUMP TOOL AND KEEP POWER ON**

这是 Allwinner 的崩溃转储界面（TigerDump 是它 PC 端的读取工具）。
它的出现一次性证明了三件事：

1. **卡上的 p3 确实被执行了** —— `boot0 → u-boot → sunxi_flash read 45000000 boot → bootm → 内核跑起来`；
2. **屏幕/面板驱动是通的**（否则画不出这个界面）；
3. 原厂内核**崩了** —— 因为它拿着 `root=/dev/nand0p4`（内置 eMMC 的 p4）去找根文件系统，
   卡上那个位置不是它能用的根。这正是我们 initramfs 要解决的问题。

顺带否掉了之前四版 v44 p3 的困惑：它们只出一个静止 logo，说明 **v44 内核不是崩溃而是更早就挂了**
（连崩溃转储都没触发）。既然原厂内核能跑、能点屏，就不必再纠缠 v44 内核。

## 原厂内核的能力核查（`stock/p3_boot.img` 里的 5.15.147, nas@nas）

字符串检查结果，Batocera 需要的东西全都有：

```
squashfs True   overlayfs True   overlay True   vfat True   ext4 True
sunxi-drm True  sunxidrm True    panel-dsi True
```

没有 `st7703` / `nv3051` / `simple-panel` 字样 —— 面板是由 DTB 里的 `panel-dsi` +
初始化序列驱动的，和 HARDWARE.md 里记的一致。**所以用原厂内核 + 原厂 DTB 是这台机器上
唯一被证明能点屏的组合。**

## 新镜像 `p3_v44f.img`（md5 `02f24b29953c76b19a4c211dff9ae606`）

以**原厂 p3 为基准逐字节复制**，只动两处：

| 项目 | 值 | 与原厂 |
|---|---|---|
| kernel | 原厂 5.15.147（23,095,304 B） | 完全相同 |
| DTB | 原厂 173,030 B @ 25,694,208 | 完全相同 |
| 厂商字符串表 | 原厂 997 B | 完全相同 |
| `ramdisk_addr` | `0x41900000` | 完全相同 |
| `kernel_size` | 23,095,304 | 完全相同 |
| **`ramdisk_size`** | **2,593,285**（原 2,593,810） | 唯一差异 |
| ramdisk 内容 | 我们的 `init_v4` 插桩 initramfs | 唯一差异 |

几何关系与 stock 一模一样：`android_image_get_end == DTB 偏移 == 25,694,208`。
整盘只有 **5068 / 196608 个扇区**与 stock 不同，正好就是 ramdisk 那一段。

也就是说：**除了 initramfs，其它一切都是已经证明能启动的原厂字节。**

## 这次 initramfs 会做什么

1. 找一个带 `A527CH` 标记的 FAT32 分区，把 `/proc/cmdline`、compatible、`/proc/partitions`、
   每个盘的裸 LBA0/LBA1/LBA16/p1/p3/p5/p6、`/proc/mounts`、完整 `dmesg` 写进 `init.log`；
2. **只在 `removable==1` 的磁盘里**找带 `boot/batocera` 的分区（避免误抓 eMMC），
   找到就用它当 `/boot`，走 squashfs + overlay 的 batocera 启动路径；
3. `partitions=` 没值时把 userdata 猜成同盘的 p6；
4. 失败就记一行日志再 `exec /bin/ash`，不再无声卡死。

所以不管成不成，**这次应该能拿到 `init.log`** —— 这是第一次有希望看到内核视角的现场。

---

# 第 7 轮：卡上到底有什么，以及"看不见"的根因

## 一、先把卡上的东西查清（全部用 md5 对比，不是猜）

拿 `rom_dump/` 里 11-25 16:49 的现场转储，和手上所有候选镜像逐段比首 8 KiB：

| 分区 | 卡上 md5(首 8K) | 等于哪个文件 | 判定 |
|---|---|---|---|
| p1 | `144b40e3…` | —（打过 A527CH / wifi.txt 补丁） | FAT32 正常，`G:` 能挂 |
| p3 | `7f84ce58…` | `p3_v44_fix.img` | 早期构建，后来被 p3_v44f 覆盖 |
| p4 | `e0ae5559…` | **`batocera_v44.squashfs`** | 我们拉的 v44 squashfs，`hsqs`，bytes_used 1,770,744,651 |
| p5 | `15fcf385…` | **`p5_v44b.img`** | ext4，卷标 `BATOCERA`，262144×4K = 1 GiB |
| p6 | `e30ae947…` | **`p6_share.img`** | ext4，卷标 `rootfs-data`，2752512×4K = 10.5 GiB |
| p7 | `0829f717…` | 全零（UDISK） | 空 |

**结论：卡上根本不缺分区。** p4 是 squashfs、p5 是 1 GiB ext4、p6 是 10.5 GiB ext4，
全部是合法文件系统 —— 之前"p5/p6 是零、需要 Phase B 补写"的判断是错的
（那是 `worker_tf_fix.img` 里的内容，卡并不是从那个 img 整体烧的）。

顺带把 Batocera 自己的分区逻辑对上了：

```
usr/bin/batocera-part share_internal
  -> 取 /proc/mounts 里挂在 /boot 的设备（= mmcblk0p5）
  -> 分区号 +1（= mmcblk0p6）
```

initramfs 把 `/boot_root` 搬到 `/new_root/boot`，所以 `/boot` = p5 → `/userdata` = p6，
和 `batocera-boot.conf` 里的 `sharedevice=INTERNAL` 完全自洽。**布局是对的。**

## 二、纠正上一轮 env 的结论

`boot_normal` 里我写的是 `setenv m2 ${?}`。卡上读回来 `m2` 缺失，我当时判成
"boot_normal 没执行"。**这个推断不成立**：如果这版 U-Boot 的 hush 不展开 `$?`，
这一行就退化成 `setenv m2`，语义是**删除变量**。缺失无法区分"没执行"和"执行了但自删"。

同时注意卡上存的 `bootcmd` 是 `setenv m1 1;saveenv;run setargs_mmc boot_normal`，
而我们写进去的是 `run setargs_nand …` —— 说明 U-Boot 在主流程里会按实际启动介质
**改写 bootcmd**，然后由我们注入的 `saveenv` 把这个改写后的版本落盘。`boot_normal`
本身没被改写（还带着我们的 m2 行）。

新的标记改成不依赖 `$?` 的两段式：

```
boot_normal = setenv m3 1;saveenv;sunxi_flash read 45000000 boot;setenv m4 1;saveenv;bootm 45000000
  m3=1 -> 进了 boot_normal
  m4=1 -> sunxi_flash read 返回了，马上 bootm
  都有 -> U-Boot 确实把 0x45000000 的镜像交给了内核
```

## 三、"看不见"的根因（本轮最重要的发现）

原厂 env 里三条 setargs 的差别只有一处：

```
setargs_mmc  = … console=${console} … ${extra} gpt=1 rotate=…        <- 没有再追加 console=tty0
setargs_nand = … console=${console} … ${extra} … console=tty0  panic=20
setargs_nor  = … console=${console} … ${extra} … console=tty0  panic=20
```

`console=ttyAS0`，而这块板子的 UART 没有引出。**所以从第 1 轮开始，内核和 initramfs
的所有输出都写进了一个没人看的串口**。于是"卡死"和"启动成功"在屏幕上完全同形：
都只剩 U-Boot 画的原厂 logo。

更糟的是 `CONFIG_LOGO is not set`（下面会证明），内核自己不会画任何 logo，
所以屏幕永远不会变。四轮实验本质上都是在盲飞。

`${extra}` 是厂家留给"追加启动参数"的钩子，而它是空的。把它设成 `console=tty0` 即可，
**不用改厂家任何一条命令字符串**：

```
bootargs = … console=ttyAS0 … specialstr= console=tty0 gpt=1 …
```

内核会把两个 console 都注册，`/dev/console` 取最后一个 → `tty0` → **面板**。

### 内核自带 .config 证明这条路可行

原厂内核镜像里嵌了 `.config`（`IKCFG_ST`…`IKCFG_ED`，gzip），解出来存成
`stock_kernel_config.txt`（181,052 B）：

```
CONFIG_VT=y
CONFIG_VT_CONSOLE=y
CONFIG_VT_HW_CONSOLE_BINDING=y
CONFIG_DRM_FBDEV_EMULATION=y
CONFIG_FRAMEBUFFER_CONSOLE=y
CONFIG_FRAMEBUFFER_CONSOLE_DETECT_PRIMARY=y
# CONFIG_LOGO is not set
CONFIG_SQUASHFS=y            CONFIG_OVERLAY_FS=y
CONFIG_BLK_DEV_INITRD=y      CONFIG_RD_GZIP=y
CONFIG_EXT4_FS=y             CONFIG_VFAT_FS=y
CONFIG_CMDLINE=""            CONFIG_IKCONFIG_PROC=y
```

fbcon 内置、DRM fbdev 模拟打开、`LOGO` 关闭 —— 三点合起来正好解释了一切，
也说明 `console=tty0` 一定会出字。

## 四、新文件 `p2_v5.bin`（md5 `e529f80a6d92ec8d30c6abb577dc5a77`）

以**设备自己 saveenv 落盘的那份 env**（`rom_dump/p2_after.bin`，CRC `0x9e93f45d` 自洽）
为基准，只改动 4 处：

| 变量 | 原值 | 新值 |
|---|---|---|
| `extra` | 不存在 | `console=tty0` |
| `loglevel` | `4` | `7` |
| `boot_normal` | `…setenv m2 ${?};saveenv;…` | 两段式 m3/m4 |
| `bootcmd` | `setenv m1 1;saveenv;run setargs_mmc boot_normal` | `run setargs_mmc boot_normal` |
| `m1` | `1` | 删除（清掉旧标记） |

新 CRC `0xe31acfc5`，仍然只有 1 份副本、`flags=0x61`，写入位置照旧
`71303168`（p2 起点），长度 131,072 B。p3 本次**不动**（卡上的 `p3_v44f` 已验证 OK）。

跑 `RUN_write_p2_v5_as_admin.cmd` → 拔卡 → 开机 → **看屏幕**。

## 五、下一次开机该怎么读屏

| 屏幕表现 | 含义 | 下一步 |
|---|---|---|
| 一堆内核日志滚动，最后停在某处 | 内核在跑，看最后几行 | 按最后一行定位 |
| 出现 `Try to run batocera init: /sbin/init` 或 `BOOTREASON:` | initramfs 跑通并 switch_root 了 | 进 Batocera 主体，查 `/userdata` |
| 出现 `do mount /dev/mmcblk0p5 to /boot_root` | 走到挂载了 | 看挂载是否成功 |
| 只有原厂 logo，一个字都没有 | 内核没跑起来 | 读 p2 的 m3/m4 定位 bootm 之前还是之后 |

配合 `RUN_collect_log_as_admin.cmd` 拿 `init.log`，两边对照。

---

# 第 8 轮：19.3 秒 panic 的真凶找到了（是我们自己）

## 一、`logs/extra.log`（646 B，12:38 那次开机）就是凶案现场

这个文件是**那次 panic 的同一次开机**留下的（设备本地时间 `05:29:29 CET`
＝ 本机 `12:29`，比归档时间 `12:38` 早 9 分钟）。内容在最后三行戛然而止：

```
[extra] start Thu Nov 26 05:29:29 CET 2026
[extra] joypad insmod OK
...
[extra] wifi: loading drivers
[extra] rtw_8723ds modprobe OK      <-- 主线 rtw88 的 SDIO 驱动
[extra] 8723ds insmod OK            <-- 原厂 Realtek 驱动，同一颗芯片
```

后面什么都没有。11 秒后：

```
[19.299533] sunxi_rfkill: exports duplicate symbol sunxi_bluetooth_set_power (owned by kernel)
[19.307886] Internal error: Oops: 96000061  in eventpoll_release_file+0x44
            Modules linked in: snd_seq 8723ds vipcore rtw_8723ds rtw_8723d rtw_sdio rtw_core rgp_joypad
            CPU: 1 PID: 630 Comm: pipewire
Kernel panic - not syncing: Fatal exception
```

结论改写：**不是 v44 的 `bcmdhd`/`vin_v4l2` 打死我们的，是我们自己的
`extra.sh` 把两个 mac80211 驱动塞给了同一个 SDIO function。**
`/etc/modules.conf` 只是又叠了 `snd_seq` + `bcmdhd` + `vin_v4l2`(→`vipcore`)。
slab 被踩坏，pipewire 只是第一个踩到坑的任务。

另外 `sunxi_rfkill: ... owned by kernel` 说明这个驱动**已经编进内核**，
任何 `insmod sunxi_rfkill.ko` 都是错的。

## 二、为什么"Kernel panic - not syncing"，而不是只死一个进程

`stock_kernel_config.txt` 里：

```
CONFIG_PANIC_ON_OOPS=y
CONFIG_PANIC_ON_OOPS_VALUE=1
CONFIG_PANIC_TIMEOUT=0
```

内核被配成"任何 oops 直接 panic"。所以 pipewire 里的一次 use-after-free
把整台机器带走了。这一条是可以从内核命令行/PROCFS 关掉的。

## 三、`p2_v6.bin`：只用 U-Boot 环境变量做两件事

| 项 | 值 |
|---|---|
| `extra` | `console=tty0 panic_on_oops=0 module_blacklist=bcmdhd,vin_v4l2,vipcore,sunxi_rfkill,sunxi_bt,btlpm,rtw_8723ds,rtw_8723d,rtw_sdio,rtw_core` |
| `loglevel` / `console` / `bootcmd` / `boot_normal` / m3/m4 | 全部沿用 `p2_v5`，一个字节不改 |

两个杠杆都验证过在本内核里存在：

1. **`module_blacklist=`** — `kernel/module.c` 的 early_param。内核镜像里
   字面量 `module_blacklist` 在 `_stock_kernel.bin` 偏移 `12902832`，
   配套错误串 `is blacklisted` 在 `16236175`。它是在
   `check_modinfo()` 里拦的，所以**连 `insmod /路径/x.ko` 也拦得住**，
   不是只管 modprobe。供应商 `8723ds` 故意**没有**进黑名单，留给
   `wifi.on` 后面用。
2. **`panic_on_oops=0`** — `panic.c` 的 core_param，也是
   `/proc/sys/kernel/panic_on_oops`。就算某个驱动还是崩，也只死那一个进程。

CRC `0xbd1a67d6`，md5 `0be7bd4a827b79df3d4b4391e8fca528`，仍是 128 KiB
一份副本、位置 `71303168`。**p3/p4/p5/p6/GPT 全部不动。**

## 四、`extra.sh v6`（卡片 `G:/extra.sh`，md5 `edaf5ef85d7fd623750b980611905506`）

只加了三样，其余与 v5 相同：

```sh
echo 0 > /proc/sys/kernel/panic_on_oops        # t≈9 s，比崩溃早 10 s
log "cmdline: $(tr ' ' '\n' < /proc/cmdline | grep -E '^(console|panic_on_oops|module_blacklist)=')"
log "loaded at t=…: $(lsmod …)"
stage() { … ; echo "### A527 stage: $*" ; }     # 同时打到屏幕，肉眼可见
```

`stage()` 现在**同时写屏幕**，所以开机时能直接看到：

```
### A527 stage: start
### A527 stage: blacklist
### A527 stage: joypad
```

看到这三行就证明钩子跑了、黑名单生效了。`wifi.on` 分支也改成优先
`insmod $CH/8723ds.ko`（原厂驱动才是这板子上唯一出过 `wlan0` 的）。

## 五、这次开机看什么

| 屏幕 | 含义 | 下一步 |
|---|---|---|
| `### A527 stage: ...` 三行 + 继续滚 Batocera 日志 | 黑名单生效、越过 19 s | 等 ES 出画面 |
| 三行 stage + 后面一段 oops 但**没有** `Kernel panic` | `panic_on_oops=0` 生效，只死了个进程 | 看是哪个进程，单独处理 |
| 一张 `Kernel panic` 但没有 stage 行 | `extra.sh` 根本没跑 → 钩子链断了 | 换 initramfs 层做黑名单（重建 p3） |
| 只有原厂 logo | 内核没起来 | 读 `rom_dump/p2_before_v6.bin` 的 m3/m4 |

## 六、`fat_audit.py`：p1 的 FAT16 化验报告（离线，只读 `rom_dump/p1_v3.bin`）

`collect_log.log` 那次（14:08）顺手抓的 32 MiB p1 全镜像 md5
`cd5e26019f051c82ecdcb6ab4fe06ca0`，直接当块设备解析：

```
BPB      : 512 B/sector  4 sec/cluster (2048 B)  rsv 1  fats 2 x 256 sec
           root entries 512 (32 sec)  total sec 65536  label16 [Volumn]
geometry : FAT16, 16247 clusters of 2048 B = 31.7 MiB       <-- 是 FAT16
FAT[0]   : 0xfff8  media 0xf8
FAT[1]   : 0xffff  ClnShutBit=0        <-- Linux 挂载时清掉，未干净卸载
recount  : 10631 free, 5616 allocated, 0 bad
lost     : 1317 clusters = 2634 KiB   cross-linked: 0
```

**结论：FAT 是健康的。** 20.8 MiB 空闲、0 交叉链接、512 个目录项只用 17 个。
所以"14:08 那次开机没留下任何日志"**不是 ENOSPC、也不是目录损坏**。
（1317 个孤立簇是历次 `collect_log.ps1` 复制+删除留下的，不影响写入。）

顺带发现真正的根因候选：**那台机器上 `/mnt/ch` 那次压根没挂上**。
initramfs 的 `chan_try` 和 userspace 的 `find_channel` 用的是同一套
mount 逻辑，两边同时失败就会两边都不写日志 —— 这和"屏幕上还是同一个
panic"完全一致（内核确实从卡启动了，只是没挂上 p1）。

墓碑（`0xE5`）里还有 `INIT.LOG 61449` / `EXTRA.LOG 1542` / `STAGE.TXT 5`
/ `BOOTLOG.TXT 59011`，尺寸与 13:58 那批归档一字不差 —— 是历史上某次
"复制后删除"留下的，`collect_log.ps1` 现在只有 `Copy-Item`，不删。

## 七、`p5_boot_custom.sh` 里两个把诊断搞瞎的 bug（已在 extra.sh v7 修掉）

```sh
sh /tmp/extra.sh > $CH/extra.log 2>&1      # 调用者 truncate 打开，自带偏移
```
而 v5 的 `log()` 是 `>> $CH/extra.log`（O_APPEND）。**两个描述符写同一个
文件**，结果就是那份 646 B、只剩尾巴、`STAGE` 行全丢的 extra.log。
更糟的是 `stage()` 里的 `echo "### A527 ..."` 被这个重定向吞进文件，
**屏幕上根本看不见** —— 于是"钩子跑了没"变成了无法判断的事。

v7 的改法：

| 问题 | v7 的做法 |
|---|---|
| 双写者互相覆盖 | 结构化日志改名 `run.log`，`extra.log` 让给调用者 |
| 挂不上 p1 就全瞎 | `vis() { echo "### A527 $*" > /dev/console ; }`，直写 tty0，**不依赖任何挂载** |
| 不知道通道可不可写 | 开机 `touch $CH/.wtest` 自检，结果同时进 run.log 和屏幕 |

md5 `c41dd7ef6eb89b78f147f388669cbe1f`，9,878 B，`bash -n` + `dash -n` 双通过。

---

# 第 9 轮：panic 走了，卡在 `Starting joycond...`

## 一、第 10 次开机的硬结论（`logs/r10_*`）

| 事实 | 证据 |
|---|---|
| **19.3 s 的 panic 彻底消失** | 屏幕滚到 `S97joycond`，没有再出现 `Kernel panic` |
| **`module_blacklist` 完全生效** | `run.log`: `loaded at t=9.07:` 后面**空的**；t+45 的 `lsmod` 只有 `snd_seq` + `rgp_joypad` |
| **`/etc/modules.conf` 被改掉** | `was [snd_seq bcmdhd vin_v4l2 ] now [snd_seq ]` |
| **p1 通道可写** | `[extra] channel writable`，`run.log`/`snap1..8`/`hb.txt` 全在 |
| **系统活了 8 分钟** | `hb.txt: uptime=485.68 08:14:28` |
| **p6 挂载正常** | `/userdata` 的 15 个目录全部创建成功 |
| **GPU 正常** | `panfrost 1.2.0` @ t=6.4；`/sys/class/drm` = `card0, card0-DSI-1, card0-HDMI-A-1, card1, renderD128`；`fb0=720x960p` |
| **PipeWire 正常** | `pw=725 wp=723`（`S27audioconfig` 那句 Cannot connect 只是时序太早） |

## 二、两个真问题

### 1. rcS 死在 `S97joycond`

`boot.log` 最后一行：`08:07:28,824: /etc/init.d/S97joycond - starting`，
之后再无 `started`。脚本内容是：

```sh
echo "Starting joycond..."
if ! pgrep -x "joycond" > /dev/null; then
    modprobe ledtrig-timer
    nohup /usr/bin/joycond &>/dev/null &
    echo "joycond started."
fi
```

而 dmesg 在 t=17.3~18.0 连续爆了三条 refcount 警告，调用栈全是
`refcount_warn_saturate -> next_tgid -> proc_pid_readdir -> getdents64`：

```
refcount_t: addition on 0; use-after-free.
refcount_t: underflow; use-after-free.
refcount_t: saturated; leaking memory.
```

`pgrep` 走的正是 `getdents64(/proc)` 这条路径。joycond 只服务于
Nintendo Joy-Con，这板子连蓝牙都黑名单了，纯属死重量 → **直接屏蔽成 no-op**。

### 2. ES 从来没启动（真正的拦路虎）

`S31emulationstation` 里启动的是 `labwc-launch &`，而 **ES 是 labwc 的
autostart 拉起来的**。labwc-launch 最后一行是前台跑 labwc：

```sh
WLR_LIBINPUT_NO_DEVICES=1 /usr/bin/labwc -V -C /userdata/system/.config/labwc \
    > /var/log/labwc.log 2>&1
```

`labwc.log` 落在 **tmpfs**，断电即失。`S14labwc` 会把
`/usr/share/labwc/{rc.xml,autostart}` 拷进 `/userdata/system/.config/labwc/`，
所以配置不是问题，问题在 labwc 本身起不来（它一起来就会拿走 DRM master，
控制台文字就不会再往下滚了 —— 而我们看到它一路滚到了 S97）。

## 三、`extra.sh v8`（md5 `bbdbef6f5882ec246bbace3b15c58a9c`，14,183 B）

| 新增 | 目的 |
|---|---|
| 把 `/etc/init.d/S97joycond` 换成 no-op（`joycond.on` 可撤销） | 让 rcS 走到 `S99userservices` |
| `harvest h50 / h95`：把 `labwc.log`、`display.log`、`es_launch_*.log` 原样拷到 p1 | tmpfs 里的东西必须落地 |
| snapshot 增补 `/dev/dri`、`card*-*/status`、`fb0/modes`、`labwc` config、`autostart`、`display.log`、`ps` | 一次拿全 |
| `estart.on` → t+70 若 ES 没在跑，直接用 `SDL_VIDEODRIVER=kmsdrm` 拉起，输出写 `estart_es.log` | 绕过 labwc；成了就是画面，败了就是 ES 自己的报错 |

卡片上已创建空文件 `estart.on`。

---

# 第 10 轮：labwc 死在第一次 DRM 提交

## 一、第 11 次开机（`logs/r11_*`）

`S97joycond` 屏蔽生效，rcS 完整跑完了：

```
08:32:40,462: /etc/init.d/S97joycond - started
08:32:40,479: /etc/init.d/S99userservices - starting
08:32:40,576: /etc/init.d/S99userservices - started
```

`h45_ps.txt` 里最关键的两行：

```
2158 ?  00:00:00 labwc-launch
2241 ?  00:00:02 labwc            <- 活着，吃了 2 秒 CPU
```

## 二、`h45_labwc.log` 读出来的真相

labwc **一路成功**：

```
[libseat] Created VT-bound seat seat0
[backend/drm/backend.c:225] Initializing DRM backend for /dev/dri/card0 (sunxi-drm)
[backend/drm/drm.c:312] Found 2 DRM CRTCs
[backend/drm/drm.c:270] Found 7 DRM planes
[render/egl.c:376] EGL driver name: panfrost
[render/gles2/renderer.c:539] Using OpenGL ES 3.1 Mesa 26.2.5
[render/gles2/renderer.c:541] GL renderer: Mali-G57 MC1 (Panfrost)
... 输入设备 event0/5/7 全部 configuring ...
00:00:01.679 [INFO] [util/env.c:9] Loading WLR_LIBINPUT_NO_DEVICES option: 1
<nothing>
```

日志到这里**永久停住**（h45 与 h100 两份都是 12416 B）。之后一条
`Output DSI-1 ...` 都没有 —— 也就是**第一次 DRM 原子提交就卡死了**。

面板冻结在控制台最后画出的那一屏（用户看到的就是"停在
`Starting joycond...`"），`autostart` 因此永远不执行，ES 永远不启动。
`h45_display.log` 里连 autostart 的 5 秒超时提示都没有，印证了这一点。

`card0-DSI-1/status = connected`，DRM 侧本身是好的。

## 三、两条替代路线都验证可用

| 检查 | 结果 |
|---|---|
| SDL2 有没有 kmsdrm 驱动 | `usr/lib/libSDL2-2.0.so.0` 里有 `kmsdrm` → **ES 可以不走 wlroots** |
| wlroots 0.20 还有没有非原子模式 | `libwlroots-0.20.so` 里有 `WLR_DRM_NO_ATOMIC`（2 处） |
| 工具 | `stdbuf`、`script`、`setsid`、`timeout` 都在 |

## 四、`extra.sh v9`（md5 `c52bc9821f5de0f956494a37708a9606`，371 行）

### A. 给 labwc 打补丁（首选）

labwc-launch 最后一行原本是：

```sh
WLR_LIBINPUT_NO_DEVICES=1 /usr/bin/labwc $LABWC_LOG_LEVEL -C $LABWC_CONF_DIR > "$LABWC_LOG_FILE" 2>&1
```

v9 在 t≈9 s 用 `sed -i` 改成：

```sh
WLR_DRM_NO_ATOMIC=1 WLR_LIBINPUT_NO_DEVICES=1 /usr/bin/labwc ...
```

（写进 overlay upper，不碰 squashfs；`atomic.keep` 可撤销。）这是
Allwinner BSP `sunxi-drm 3.0.0` 与 wlroots 原子路径死锁的经典规避法，
强制走 legacy SetCrtc —— 原厂 Android UI 走的就是这条路。

### B. 自愈级联（备选，`estart.on` 控制，卡上已存在）

- t+60 检查 `pidof emulationstation`
- 有 → `WLR_DRM_NO_ATOMIC` 成功，什么都不做
- 没有 → `killall -9 labwc labwc-launch`（它正握着 DRM master，这也正是上一轮
  kmsdrm 尝试 120 秒没画面的原因），然后
  `stdbuf -o0 -e0 SDL_VIDEODRIVER=kmsdrm ... emulationstation-standalone`
  直接上屏，输出写 `kms_es.log`

### C. 新增探针 `h45_wayland.txt`

为了区分"labwc 没建 socket"和"labwc 活着但 autostart 在 `wlr-randr`
循环里空转"（那个循环只在超时时写日志，而且用 `bc` 做算术）：

```
--- runtime dir / wayland sockets
--- wlr-randr   (XDG_RUNTIME_DIR=/var/run/user/0, timeout 8)
--- which bc
--- labwc threads
```

---

# 第 11 轮：`WLR_DRM_NO_ATOMIC` 无效，改为直接上 KMS

## 一、"READY TO RETRO" 是谁画的

它是 `usr/share/batocera/splash/boot-logo.png`（1080x608，紫/橙三角 + 手柄 +
`BATOCERA` + `READY TO RETRO`）。也就是说：

**纯 KMS 输出是好的 —— 有人成功把一帧图推上了面板。**
坏的只是 wlroots 驱动这块 vendor DRM 的能力。

## 二、v9 的三条结论（两条是错的，必须纠正）

| v9 的说法 | 实际 |
|---|---|
| `WLR_DRM_NO_ATOMIC=1` 能救 labwc | **无效**。patch 确实写进去了（`run.log` 有记录），labwc 仍然停在完全相同的一行（`util/env.c: Loading WLR_LIBINPUT_NO_DEVICES option`，1.741 s），日志 12487 B 不变。wlroots 0.20 早就删了非原子路径，库里那个字符串只是"已废弃选项"提示 |
| "没有任何 Wayland socket" | **探针查错目录**。`/etc/profile.d/xdg.sh` 设的是 `XDG_RUNTIME_DIR=/var/run`，不是 `/var/run/user/0` |
| `killall -9 labwc` 生效了 | **没生效**，t+100 时 `labwc`（2264）还活着。`killall` 在这个镜像里可能根本不存在，被 `2>/dev/null` 吞了 |

## 三、真正的拦路虎（`h100_ps.txt`）

```
 2264 ?  labwc                  <- 抢了 DRM master，不提交、也不退
 3021 ?  emulationstatio        <- emulationstation-standalone 包装脚本
 3029 ?  batocera-resolu        <- 卡在 batocera-resolution
 3030 ?  wlr-randr              <- 等一个永远不来的合成器
```

**`emulationstation-standalone` 这个包装脚本一开头就调 `batocera-resolution`，
而它内部要 `wlr-randr`。没有 Wayland 它永远不返回 —— 真正的 ES 二进制连
exec 都没发生过。**

还有一个隐藏坑：内核 `comm` 只有 **15 字符**，`emulationstation` 和
`emulationstation-standalone` 截断后都是 `emulationstatio`，
所以 v9 里所有 `pidof emulationstation` 判断**永远为假**。

## 四、`extra.sh v10`（md5 `f0b07100aedfe3114ba3b3041fe7890e`，421 行）

1. `kill_by_comm()` —— 遍历 `/proc/*/comm` 精确匹配后 `kill -9`，不用 `killall`
   也不用 `pidof`
2. `es_on_kms()` —— 先干掉所有可能握 DRM master 的进程
   （`labwc` / `labwc-launch` / `splash-mpv` / `mpv` / `fbv` / `emulationstatio`），
   再直接跑 **ES 二进制本身**：
   ```sh
   cd /userdata
   HOME=/userdata/system SDL_VIDEODRIVER=kmsdrm \
     SDL_VIDEO_KMSDRM_DEVICE=/dev/dri/card0 SDL_NOMOUSE=1 \
     timeout 900 /usr/bin/emulationstation --no-splash --debug > kms_es.log
   ```
   全程 `stdbuf -o0 -e0`，不会再出现"0 字节日志"
3. 级联：t+40 先实测 `XDG_RUNTIME_DIR=/var/run wlr-randr`；能连就不动手，
   连不上就直接上 KMS。t+75 若 `es.marker` 不在且 labwc 也没了，再试一次
4. 探针补上 `/var/run/wayland*` 与两个 XDG_RUNTIME_DIR 的对比测试

---

# 第 12 轮：把 labwc 日志读完，并修正三条旧结论

这一轮没开机。卡插在电脑上，纯离线挖掘：把 squashfs 里的脚本全部导出来逐行读，
再看 `h100_labwc.log` 的**中间部分**（以前只看尾部），于是推翻/修正了三条结论。

## 一、`h100_labwc.log` 中间那段是决定性的

```
00:00:01.240 [INFO] [render/egl.c:447] Failed to obtain a high priority context
00:00:01.240 [INFO] [render/gles2/renderer.c:538] Creating GLES2 renderer
00:00:01.240 [INFO] [render/gles2/renderer.c:539] Using OpenGL ES 3.1 Mesa 26.2.5
00:00:01.240 [INFO] [render/gles2/renderer.c:540] GL vendor: Mesa
00:00:01.240 [INFO] [render/gles2/renderer.c:541] GL renderer: Mali-G57 MC1 (Panfrost)
00:00:01.327 [INFO] [../src/input/cursor.c:1624] Cursor theme is missing cursor names, using fallback
00:00:01.381 [INFO] [xwayland/sockets.c:102] Created /tmp/.X11-unix ourselves
00:00:01.717 [INFO] [../src/seat.c:162] configuring input device sunxi-keyboard (event0)
00:00:01.725 [INFO] [../src/seat.c:162] configuring input device axp2202-pek (event5)
00:00:01.732 [INFO] [../src/seat.c:162] configuring input device audiocodec Headphones (event7)
00:00:01.741 [INFO] [util/env.c:9] Loading WLR_LIBINPUT_NO_DEVICES option: 1
<结束，整个日志到此为止>
```

**EGL 起来了，GLES2 renderer 建好了，panfrost 认到了 Mali-G57 MC1，所有输入设备
都配置完了。** 缺的只有"第一帧提交"这一步。以前把它归因为"wlroots 不认厂商 DRM"，
方向对，但证据现在实了：**问题不在渲染栈，在 commit 那一次 ioctl。**

## 二、修正三条旧结论

| 旧结论 | 实际情况 |
|---|---|
| `3021 emulationstatio` 是 ES 包装脚本 | 那是 **v9 自己起的探针** `timeout ... emulationstation`，60 秒后还活着、CPU 0 秒 —— 这是"SDL 也卡在同一个地方"的第一条硬线索 |
| `3029 batocera-resolu` + `3030 wlr-randr` 是卡死 | `batocera-switch-screen-checker` 在**轮询**，`ps` 正好抓到中间态。`wlr-randr` 自己 `h100_wayland.txt` 里明确写着 `failed to connect to display` `rc=1`，是**秒退**不是卡死 |
| 包装脚本卡在 `wlr-randr` | 包装脚本的真实死点是**顶层那行 `BOOT_OUTPUTS=$(batocera-resolution listOutputs)`**：`batocera-resolution` 开头就 `if ! wlr-randr \| grep -q . ; then exit 1`，没有合成器时它**立刻返回 1、输出为空**，于是后面的 display 配置全部拿不到值 |

## 三、`emulationstation-standalone` 关键代码（squashfs 原文）

```sh
BOOT_OUTPUTS=$(batocera-resolution listOutputs)      # <- 顶层就先调，无合成器即空
...
_wait_for_compositor() {
    if [ -z "$WAYLAND_DISPLAY" ]; then return 0; fi  # 这个反而写对了：无 Wayland 直接放行
    ...
}
...
cd /userdata                                          # ES need a PWD
SDL_NOMOUSE=1 dbus-run-session -- emulationstation ${GAMELAUNCHOPT} \
    --exit-on-reboot-required ${EXTRA_OPTS} ${CUSTOMESOPTIONS}
```

结论：**在纯 KMS 系统上这个包装脚本永远走不完**。要 ES 就只有两条路 ——
要么给 `batocera-resolution` 造一个假 `wlr-randr`（它要解析 `Enabled: yes`、
mode 表、transform，工作量大），要么绕开包装脚本直接跑二进制。v11 选后者。

## 四、SDL 2.32 的环境变量名是错的（v10 的 bug）

从镜像里把 `usr/lib/libSDL2-2.0.so.0.3200.10` 拉出来 `strings`：

```
$ strings sdl2.so | grep -E '^SDL_VIDEO_KMSDRM|KMSDRM_'
KMSDRM
KMSDRM_VideoInit()
SDL_KMSDRM_DEVICE_INDEX
SDL_KMSDRM_REQUIRE_DRM_MASTER
```

**没有 `SDL_VIDEO_KMSDRM_DEVICE`** —— v10 设的那个是从别的后端记混的，被静默忽略。
正确的是 `SDL_KMSDRM_DEVICE_INDEX=0`（默认就是 0，所以 v10 只是"没生效"而非"用错卡"）。

## 五、`extra.sh v11`（md5 `a36ffcef4d76e84600f0e5fd24f21dfc`，559 行）

四件事：

1. **首选屏蔽 `S31emulationstation`**（`estart.on` 存在且没有 `s31.on` 时）→
   labwc 根本不启动，不会再和我们抢 DRM master，也不会再有
   `labwc` 活着但没 socket 的半死状态。`/tmp/S31.orig` 留底。
2. **t+12 `drm_probe`（只读）** → `drm_probe.txt`：
   驱动名、`card*/*/status`、`card0-DSI-1/modes`、`fb0/modes`、**debugfs
   `dri/0/state` 与 `summary`**（sunxi 的原子状态全在里面）、`modetest -c/-p`
   的连接器与 CRTC id。**不做 bare modeset** —— 万一 `drm_atomic_commit`
   持锁死锁，fbcon 也会一起停，`/dev/console` 这条唯一的屏幕通道就瞎了。
   需要时在卡上建 `mt.on` 才真的跑 `modetest -s <cid>@<crtc>:#0`（rc 0 / 124 / 1）。
3. **t+40 `es_on_kms`** → 用正确的 `SDL_KMSDRM_DEVICE_INDEX=0`、
   `SDL_KMSDRM_REQUIRE_DRM_MASTER=1`，套 `dbus-run-session --`（ES 的
   gio/gvfs/trash 需要它），`stdbuf -o0 -e0 timeout 300`，日志 `kms_es.log`
   无缓冲、断电也不丢。返回后立刻写 `es_verdict.txt`（rc + dmesg 尾）。
4. **t+55 `es_forensics`** → `es_forensics.txt`：
   - 全进程 `pid / comm / State / wchan` 一览
   - 对 `emulationstatio`、`dbus-run-sessio`、`dbus-daemon`、`stdbuf`、`timeout`
     逐个抓 `/proc/<pid>/stack`、`/proc/<pid>/syscall`、`/proc/<pid>/status`、
     占用的 `/dev/dri` fd
   - `dmesg | tail -60`

判读表：

| `es_forensics.txt` 里 `emulationstatio` 的 stack/wchan | 含义 | 下一步 |
|---|---|---|
| `drm_atomic_commit` / `drm_wait_one_vblank` / `disp_*` | 内核 commit 层死锁 | 改 `SDL_VIDEODRIVER=fbdev` 走 fb0，或回到 DTB/驱动 |
| `poll_schedule_timeout` + CPU 有增长 | ES 在正常跑 | 看屏幕是不是已经出菜单 |
| 根本没有 `emulationstatio` | ES 开机即退 | 读 `kms_es.log` 与 `es_verdict.txt` 的 rc |

---

# 第 13 轮：ES 真的起来了（史上第一次），但帧没上屏

这次开机（`extra.sh v11`）拿到了前 12 轮从未拿到的东西：**EmulationStation
完整启动、拿到真的 GLES 3.1 上下文、活满 300 秒**。但屏幕仍然是开机画。

## 一、ES 启动链，逐行证据（`kms_es.log`，272,514 B）

```
09:17:20  [4132] INFO  EmulationStation - v42, built Nov 20 2026 - 13:11:38
09:17:22  [4132] INFO  Window::init
09:17:22  [4132] INFO  Creating window...              <- SDL kmsdrm 建窗
09:17:25  [4132] INFO  OpenGL ES 3.2 不可用（eglCreateContext EGL_BAD_MATCH），退 3.1
09:17:26  [4132] INFO  GL ES context: 3.1
09:17:26  [4132] INFO  GL renderer: Mali-G57 MC1 (Panfrost)
09:17:26  [4132] INFO  GL shading:  OpenGL ES GLSL ES 3.10
09:17:27  [4132] INFO  fireEvent: start
09:17:27  [4132] INFO  Loading system config file /usr/share/emulationstation/es_systems.cfg
09:17:27  [5455] WARNING System "3do" has no games! Ignoring it.        (×204 个空的系统)
09:17:28  [5359] DEBUG TextureData::load .../es-theme-carbon/art/logos/c64.svg
09:17:29  ... 主题加载完、SVG 全部栅格化
09:20:06 ~ 09:21:47  [5452] batocera-planemode status / batocera-padsinfo 每 5~15 s 一轮
```

`rc=124`（被 `timeout 300` 杀掉，uptime 359.20）。`h100_ps.txt`：
`4132 emulationstatio  TIME 00:00:09` —— 启动 60 秒吃了 9 秒 CPU，之后继续涨。

**关键推论：`Creating window...` 能返回，说明 `drmModeSetCrtc`/atomic 那次调用
是成功的。** 所以上一轮担心的"sunxi-drm commit 层死锁"不成立，modeset 通路是好的。
`dmesg` 从 t=21.55 到 t=340 **一条 DRM 消息都没有**（无超时、无 commit 失败、无
vblank 报错），也印证了这点。

## 二、`S31emulationstation` 屏蔽 + 纯 KMS 方案成立

- `h100_wayland.txt`：`/var/run`、`/run`、`/tmp`、`/run/user/*` 全都没有 wayland
  socket；`wlr-randr` 在两个 XDG_RUNTIME_DIR 下都是 `failed to connect to display` `rc=1`
- `snap9.txt`：`labwc =`（空），`emulationstation = 4132`
- `display.log` 里 3 条 `Wayland compositor not ready. Exiting gracefully.`
  —— 那是 `batocera-resolution` 被别的服务调用，不是 ES

也就是说"绕开合成器、直接跑 ES 二进制"这条路是对的，ES 确实不需要 Wayland。

## 三、两个 v11 自己的测量失误（要记下来）

1. **`es_forensics` 拍早了。** 采样在 `uptime=64.29`，而 ES 的第一行日志在
   `uptime≈90`（ES 在 t+40 启动，光打印 banner 就要 40 秒）。所以那份
   `4132 futex_wait_queue_me` + `drm fds:`（空）**是 ES 还在加载二进制的阶段**，
   不能当"卡住"的证据。v12 把采样点推到 t+130 / t+185。
2. **`drm_probe` 里 `modeset_rc=` 抓到空值** —— `grep -o 'modeset_rc=[0-9]*'`
   遇上 `skip` 这两个字母就什么都不返回。v12 改成 `grep -o 'modeset_rc=.*'`。

## 四、离线挖出的关键事实（这轮没开机时的收获）

| 事实 | 方法 | 意义 |
|---|---|---|
| `libSDL2-2.0.so.0.3200.10` 的环境变量只有 `SDL_KMSDRM_DEVICE_INDEX` / `SDL_KMSDRM_REQUIRE_DRM_MASTER` | `strings` | v10 用的 `SDL_VIDEO_KMSDRM_DEVICE` 是错的，被静默忽略 |
| SDL 的 `NEEDED` 只有 `libm/libc/ld`，动态符号里 **0 个** `drmMode*`/`gbm_*` | `readelf -d` / `--dyn-syms` | libdrm/gbm/EGL 都是**运行时 dlopen** 的（`strings` 里有 `libdrm.so.2`、`libgbm.so.1`、`libEGL.so.1`） |
| ES 二进制 **0 个** `gbm_`、**0 个** `drmMode` 符号 | `nm -D -u` | ES 不做自己的 DRM/GBM，**提交帧完全交给 SDL** |
| ES 用 `SDL_CreateWindow` / `SDL_GL_CreateContext` / `SDL_GL_SwapWindow` | `nm -D -u` | 标准 SDL 路径，`SDL_VIDEODRIVER=kmsdrm` 确实生效了 |
| **ES 有 `--vsync [1/on or 0/off]` 命令行开关** | `strings` | 默认 vsync 开 —— 而 kmsdrm 的 SwapWindow 在 vsync 开着时会**等 page-flip 事件** |
| `sunxi-drm version 3.0.0 at 20230901`，DSI-1 `id=133`，CRTC `id=94`，`720x960 60.00` | `drm_probe.txt` | 下一轮 bare modeset 的参数就是 `133@94:#0` |
| plane 上仍是 `fb=143  allocated by = sunxi_fbdev` | `debugfs dri/0/state` | **屏幕一直是 fbdev 的帧，ES 的 buffer 从来没被扫出去** |
| `fb0=720x960p`，fb 尺寸 `720x1920`（pitch 2880）= 两个 720x960 帧，`rotation=1` | `debugfs state` | fbdev 是双缓冲 + DE 旋转；ES 走 SDL 不会去设 plane 的 rotation |

## 五、`extra.sh v12`（md5 `55f73083d993c35abf5859638be0eddf`，702 行）

时间线（`estart.on` 存在时）：

| 时刻 | 动作 | 产出 |
|---|---|---|
| t+12 | `drm_probe`（只读：sysfs/debugfs/modetest -c/-p） | `drm_probe.txt` |
| t+40 | `es_on_kms`，**这次带 `--vsync 0`**，`timeout 190` | `kms_es.log` |
| t+95 | `es_forensics`（全进程 `pid/comm/State/wchan` 一览） | `es_forensics.txt` |
| t+130 | `es_deep a` | `es_deep_a.txt` |
| t+185 | `es_deep b` | `es_deep_b.txt` |
| t+210 | 主动杀掉 ES，腾出 DRM master | — |
| t+225 | `drm_modeset_test`：`modetest -M sunxi-drm -s 133@94:#0`（timeout 20） | `drm_modeset_test.txt` |

`es_deep` 抓四样东西：
1. **每个线程**的 `comm / State / utime / stime / wchan / syscall / stack`
   （两次采样对比 utime 增长就知道主线程在不在跑）
2. `/proc/<pid>/fd` **全量**（看它到底有没有 `/dev/dri/*`）
3. 每个 drm fd 的 `/proc/<pid>/fdinfo/N` —— 里面的 `drm-engine-*` 计数器
   能直接证明 GPU 有没有在画
4. `/sys/kernel/debug/dri/0/state`（plane 实际挂的是谁的 fb）

## 六、下一轮的判读表

| `drm_modeset_test.txt` | 屏上现象 | 结论 | 下一步 |
|---|---|---|---|
| `modeset_rc=0` | 出现彩条 | CRTC 接受新 fb，故障 100% 在 SDL 的 SwapWindow / page-flip 等待 | 继续在 SDL 层做（换 SDL 版本 / 强制 legacy flip / 自己写一个最小 GBM 提交程序验证） |
| `modeset_rc=0` | 没变化 | 内核报告成功但面板没换帧 | 怀疑 DE/DSI 层的 fb 切换，回到 DTB |
| `modeset_rc=124` | 没变化 | commit 本身在核里阻塞 | 内核/驱动问题，走 DTB + 内核补丁 |
| `modeset_rc=1` | 没变化 | 抢不到 DRM master / 参数错 | 看文件里的 "/dev/dri 持有者" 一节 |

同时看 `es_deep_a` 与 `es_deep_b` 的差异：`utime` 只涨一点且主线程 `wchan`
是 `do_sys_poll` → 就是卡在等 page-flip；`utime` 暴涨 → 在疯狂重试；主线程
`wchan` 是 `futex_wait` 且有别的线程在跑 → 渲染线程被卡住。

---

# 第 14 轮：ES 的帧确实上了扫描链，卡在"第一次 flip 完成"上

`extra.sh v12` 的开机结果。这一轮把"帧到底有没有送给显示器"这件事查成了铁案。

## 一、决定性证据：plane 上的 fb 换主人了

`es_deep_.txt`（t+194，ES 活着）里的 `debugfs dri/0/state`：

```
plane[89]: plane-0-vch0(0)
	crtc=DE-0
	fb=146
		allocated by = emulationstatio      ← 不再是 sunxi_fbdev
		format=AR24 little-endian (0x34325241)
		size=720x960
		pitch[0]=2880
	crtc-pos=720x960+0+0
	src-pos=720.000000x960.000000+0.000000+0.000000
	rotation=1

crtc[94]: DE-0
	enable=1  active=1  planes_changed=1
	mode: "720x960": 60 48467 720 760 764 799 960 990 995 1011 0x48 0x0
	on: 720x960@60&600Mhz->tcon0 irqcnt=11380 err=0     ← vblank 在跑！
```

两条：
1. **ES 通过 SDL/GBM 分配了自己的 fb 146，并且已经挂到 DE-0 的 plane 0 上**
   —— 模式设置通路完全正常，显示器扫的就是 ES 的 buffer。
2. **`irqcnt=11380 err=0`**：11380 ÷ 60 Hz ≈ 190 s ≈ uptime 194 —— 显示中断
   从开机起一直在按 60 Hz 跳，没有任何错误。所谓"vblank 不来"的假设被否掉。

所以屏幕停住的原因不是"没输出"，而是**画面内容不再更新**：ES 只送上去一帧
（SDL 建窗时的初始 buffer），之后主线程就再也不渲染了。

## 二、主线程卡在 `pthread_cond_timedwait`，不是 poll

`es_deep_.txt` 的线程表（13 个线程，VMRSS 157 MB）：

```
tid=4178 comm=emulationstatio state=S utime=62 stime=344 wchan=futex_wait_queue_me
   syscall: 98 0x36041348 0x189 0x10 ...
tid=4194 ... wchan=do_sys_poll          ← 输入/事件线程，正常
tid=4556..4560 ... futex_wait_queue_me  ← 工作线程池，全都闲置（正常）
```

`syscall 98` 的第一个参数是 futex 地址，第二个 `0x189` = 393 =
**`FUTEX_WAIT_BITSET | FUTEX_CLOCK_REALTIME`** —— 这正是 glibc
`pthread_cond_timedwait` 用的标志。也就是说主线程在**一个带超时的条件变量上
反复等待**，几乎不吃 CPU（154 秒里总共 4 秒 CPU）。

ES 主线程（4178）最后一条日志是：

```
09:31:59  fireEvent: system-selected c64
09:31:59  loadSystemConfigFile : 650ms
09:31:59  Added unconfigured joystick adc_gamepad (GUID 19000000330100008811..., /dev/input/event6)
09:31:59  NetworkThread : Starting
<之后主线程再没输出过任何一行>
```

顺序上，这正好是"视图建好、手柄认到、网络线程起来"之后紧接着的第一帧
`render()` → `SDL_GL_SwapWindow`。所以卡点仍然是**第一次 swap 的完成等待**。

## 三、`--vsync 0` 无效（已排除）

v12 用 `--vsync 0` 跑了一遍，`kms_es.log`（268,472 B）与 v11（272,514 B）
在关键路径上完全同构，同样停在主题加载完、同样在 t+200 采样时主线程
`futex_wait`。所以不是 vsync 门控，v13 已去掉这个变量。

## 四、v12 自己的两个 bug（已修）

1. **`local tag pid th ...` 忘了 `tag=$1`** → 两次 `es_deep` 都写进
   `es_deep_.txt`，后一次覆盖前一次（只剩 t+185 那份）。v13 已改成
   `local tag=$1 ...`。
2. `run.log` 里 `drm: probe done, modeset_rc=modeset_rc=` 仍是空值 ——
   `grep -o 'modeset_rc=[0-9]*'` 遇上 `skip`。v13 用 `modeset_rc=.*`。

## 五、另外两个环境事实

- `modetest -s 133@94:#0` 报 **`failed to set mode: Permission denied`**：
  modetest 的 `-s` 路径不调 `drmSetMaster`，而 ES 退出后内核 `drm_lastclose()`
  会把 master 交还 `sunxi_fbdev` 并恢复 fbdev 模式 —— 所以裸 modeset 这条路
  必须先拿到 master，v13 改走 `modetest -v`（它自己调 `drmSetMaster`）。
- `dmesg` 里出现一次 **TF 卡写错误**：
  `sunxi_mmc_host-4020000.sdmmc:[ERR]: smc 0 p0 err, cmd 25, WR DCE !!`
  （cmd 25 = WRITE_MULTIPLE_BLOCK，数据 CRC 错），随后自愈重发。日志本身
  没坏，但这块卡/接口的写可靠性值得记一笔。
- 手柄已经被 ES 认到：`adc_gamepad`，`/dev/input/event6`，
  GUID `19000000330100008811000000000000`（`rgp_joypad.ko` 生效）。

## 六、`extra.sh v13`（md5 `d64b8c8580a6c4ad445983d317e6a7ac`，816 行）

| 时刻 | 动作 | 产出 |
|---|---|---|
| t+12 | `drm_probe`（只读） | `drm_probe.txt` |
| t+38 | `drm_trace on`：`echo 52 > /sys/module/drm/parameters/debug`（KMS\|ATOMIC\|VBL），并把 `console_loglevel` 降到 1（否则几千行 KERN_DEBUG 会淹掉 tty0；`vis()` 是直写 `/dev/console`，不受影响） | — |
| t+40 | `es_on_kms`（不再带 `--vsync`） | `kms_es.log` |
| t+78 | `drm_trace off` → `dmesg \| grep -iE "vblank\|flip\|atomic\|commit"` | `drm_debug.txt` |
| t+120 / t+200 | `es_deep a` / `es_deep b`（这次 tag 正确） | `es_deep_a.txt` / `es_deep_b.txt` |
| t+130 / t+285 | `irq_check live` / `irq_check idle`，各 3 次采样 | `irq_live.txt` / `irq_idle.txt` |
| t+215 | 杀 ES，腾 DRM master | — |
| t+225 | `drm_modeset_test`（裸 `modetest -s`，预期仍 EACCES） | `drm_modeset_test.txt` |
| t+235 | **`flip_test`：`modetest -s 133@94:#0 -v`** | `flip_test.txt` |

`flip_test` 是这一轮的核心：`modetest -v` 是镜像里唯一会真正做 page flip 的工具，
它自己分配两个 dumb buffer、用 `DRM_MODE_PAGE_FLIP_EVENT` 交替翻转、再 `poll`
等完成事件（3 秒超时），而且**自己调 `drmSetMaster`**。

| `flip_test` 结果 | 含义 | 下一步 |
|---|---|---|
| 打出 `event: flip done ...` 时间戳 | 内核 flip 通路正常，问题在 SDL | 做 LD_PRELOAD / 替换 libdrm 的 shim，把 SDL 的 atomic+fence 提交降级成 legacy flip |
| `flip timeout` | 内核从不发 flip 完成事件 | 写内核/DTB 层结论，考虑换显示后端 |
| 仍旧 EACCES | 抢不到 master | 看文件里的 `/dev/dri` 持有者列表 |
| rc=124（挂住） | commit 在核里阻塞 | 核内问题 |

`drm_debug.txt` 则直接给出内核视角：`drm_crtc_send_vblank_event`、
`drm_atomic_commit`、`drm_crtc_handle_vblank` 这些点有没有落到日志里。

---

# 第 15 轮：v14 的 `rc=2` 是假的，通道被 remount 成只读了

## 一、v14 那一轮到底发生了什么

卡上 `extra.log`（56 KB，847 行）里有 **400 次**同一个错误：

```
/tmp/extra.sh: 214: cannot create /mnt/ch/hb.tmp: Read-only file system
/tmp/extra.sh:  79: cannot create /mnt/ch/run.log: Read-only file system     (×12)
/tmp/extra.sh: 752: cannot create /mnt/ch/kms_es.log: Read-only file system
grep: /mnt/ch/flip_test.txt: No such file or directory
grep: /mnt/ch/drm_modeset_test.txt: No such file or directory
```

`bootlog.txt` 里的挂载表说明了一切：

```
/dev/mmcblk0p1 /mnt/ch vfat rw,...,errors=remount-ro
[7.119375] FAT-fs (mmcblk0p1): Volume was not properly unmounted.
           Some data may be corrupt. Please run fsck.
```

**时间线**：`run.log` 写到 `end of setup`（uptime 9.0）、`hb.txt` 写成（uptime 9.26）
之后就全废了。也就是 t≈9.3 s 时卡报了一次写错误（和 v12 里 t=69 s 那条
`smc 0 p0 err, cmd 25, WR DCE` 同一类），vfat 按 `errors=remount-ro` 把整个
超级块设成只读 —— 已经打开的 `extra.log` fd 还能继续写（所以它长到 56 KB 全是错误），
但**任何新 open 都 EROFS**。

由此产生三个假象，全部要作废：

| 屏幕/日志上的"证据" | 真相 |
|---|---|
| `### A527 ES rc=2 at t=57.89` | `timeout 190 dbus-run-session -- emulationstation > $CH/kms_es.log` 的**重定向失败**，dash 对重定向错误返回 2，ES 根本没被 exec |
| `### A527 DRM modeset:`（空） | `grep -o 'modeset_rc=.*' $CH/drm_modeset_test.txt`，文件不存在 |
| `### A527 flip test:`（空） | 同上，`flip_test.txt` 不存在 |
| `kms_es.log` 只剩 6144 B，末尾断在 `2026-11-` | 那是**上一轮（v13 / 09:58 那次）**的残留，这个文件在本轮从未被写过 |

顺带确认了上一轮（09:57 那次 v14 开机）的真实情况：`es.marker` 写着
`started Thu Nov 26 09:58:02 uptime=57.57`，`kms_es.log` 时间戳
`09:58:33 → 09:58:46`，和 v13 的 `09:48:26 → 09:48:57` 完全同构 —— ES 又是
走到主题加载完就没有下文。**唯一的新信息是：这条路径 100% 可复现。**

## 二、v15 的四个针对性修改

1. **ES 的日志不再写 vfat**。`> /tmp/kms_es.log`（tmpfs），结束后再拷到通道。
   重定向永远成功 → `rc` 一定是 ES 的真实退出码，不会再被 `EROFS` 污染。
2. **`cw()` / `log()` 自带修复**：第一次写失败就 `mount -o remount,rw /mnt/ch`
   再试一次；仍失败则落到 `/userdata/a527/`（ext4，t+19 之后可用）；再不行就
   记一笔放弃，不再刷 400 行。
3. **2 s 心跳删掉**。原来是 `hb.tmp` → `write` → `mv` → `sync` → `delete`，
   每 2 秒一次元数据写，一轮开机 400 次。这多半就是 FAT 被写坏的元凶。
   现在改成 30 秒一次直接覆盖 `hb.txt`、无临时文件、无 rename、无 sync。
4. **`log()` 不再每行 `sync`**。v14 一轮开机做 60 多次全盘 sync，在这块卡上
   就是主动收集写错误。

## 三、交叉编译的两个工具（WSL `aarch64-linux-gnu-gcc` + libdrm）

WSL 的 `Ubuntu-24.04` 里已经有 `aarch64-linux-gnu-gcc`、
`/usr/include/libdrm/`（`xf86drm.h`/`xf86drmMode.h`/`drm_fourcc.h`）、
`/usr/lib/aarch64-linux-gnu/libdrm.a`。所以这一轮不再靠 `modetest` 猜，
直接写客户端。源码在 `kmsfix/`。

### `kmsprobe`（静态，851 KB，md5 `9ea52085adfececfc2d6382e59d4b342`）

自己 `drmSetMaster` → 枚举 connector（133 DSI-1）→ `drmModeSetCrtc` 上
**RED**（5 s）→ 再 `SetCrtc` 上 **BLUE**（5 s）→ `drmModePageFlip` 上 **GREEN**
并 `poll` 等 `DRM_MODE_PAGE_FLIP_EVENT` → 连翻 12 次统计速率。

**屏幕上的颜色顺序就是结果**：

| 面板表现 | 结论 |
|---|---|
| 红 → 蓝 → 绿 → 闪 | 内核完全正常，问题 100% 在 SDL 的 flip 等待 |
| 红 → 蓝，绿不出来 | `SetCrtc` 换 fb 有效，`PageFlip` ioctl 无效/不完成事件 |
| 只有红，之后不动 | **只有第一次 `SetCrtc` 生效**，DE 之后不再换 buffer |
| 全黑 | 连第一次 `SetCrtc` 都到不了屏（DTB / DSI / DE 层） |

它的 `SETCRTC RED/BLUE`、`flip_event_first`、`flips_completed`、`fps`、
`events_total` 六行会被 `vis()` 原样打到 `/dev/console`，所以**拍一张最终屏幕
就能拿到结论**，不依赖卡。

### `kmsflipshim.so`（LD_PRELOAD，70 KB，md5 `110eb21f5a30b98472fd57e834c9759c`）

只依赖 `libc`（`GLIBC_2.17/2.34`，Batocera v44 满足），用 `dlsym(RTLD_NEXT)`
挂三个符号：

| 符号 | 行为 |
|---|---|
| `drmModeSetCrtc` | 透传，同时把 `mode` + `connector` 数组缓存下来 |
| `drmModePageFlip` | **不再提交真 flip**：用缓存下来的 mode/connector 做一次同步 `SetCrtc`（内核里就是 plane update），然后直接把完成事件"喂"给应用 |
| `drmHandleEvent` | 记住应用传进来的 `drmEventContext`；有挂起事件就在这里投递并立即返回 0，绝不 `poll()` 阻塞 |

完成事件通过直接调 `ctx->page_flip_handler(fd, ++seq, sec, usec, user_data)` 投递；
若首次 flip 时应用还没调过 `drmHandleEvent`，事件挂起，等下一次调用时补投。

环境变量：`KMSFLIPSHIM_VERBOSE=1`（每次 emulate 打一行到 stderr，会进
`kms_es.log`）、`KMSFLIPSHIM_OFF=1`（A/B 对照）。

## 四、v15 的时序（一条串行链，不再用九个独立 timer）

v14 用九个 `( sleep N ; ... ) &`，因为 `log()` 里的 `sync()` 让每个环节都漂移
（ES 标记落在 uptime 59.99 而不是 47）。v15 改成串行，只有"ES 活着时的采样"
是并行的，且以 ES 启动为基准：

| 相对时刻 | 动作 | 产出 |
|---|---|---|
| t+6 | `vis` 三轮提示 | 面板 |
| t+10 | `kp`：`drmids` → `dri_holders` → `kmsprobe`（`timeout 80`）→ 颜色摘要打屏 | `kmsprobe.txt` |
| ES 启动前 | 等 `/tmp/kp.done`（最多 90 s），绝不让探针和 ES 抢 master | — |
| ES+0 | `drm_trace on`（`drm.debug=52`），`kill_by_comm` 清场，`LD_PRELOAD=kmsflipshim.so`，`timeout -k 5 70` 跑 ES，日志进 `/tmp` | `es.marker` |
| ES+36/43/50/57/64 | `drm_dump 1..5`：环型缓冲区只有几秒容量，所以采 5 次而不是最后采 1 次 | `drm_dump_[1-5].txt` |
| ES+50 | `es_state`：主线程 wchan/syscall、每线程 wchan+cpu、dri clients、plane 归属 | `es_state.txt` |
| ES+71 | `drm_trace off` | — |
| ES 结束 | 抄 `kms_es.log`，写 `es_verdict.txt`（含 shim flips 计数），打屏 `ES rc=` | `kms_es.log` / `es_verdict.txt` |
| 结尾 | `fini`：补杀残留 → `final.txt` → `sync` → 逐行把 `/tmp/res.txt` 打到屏幕 → `ALL DONE` | `final.txt` |

`/tmp/res.txt` 是这一轮的"就地结论"：`probe_done`、`shim=on`、`es_rc=`、
`shim_flips=`，`fini` 会把它整段打到面板上。

## 五、判读表

| 现象 | 结论 | 下一步 |
|---|---|---|
| 红蓝绿都有，`fps≈60` | 内核 flip 正常，SDL 用法/版本问题 | 关掉 shim（`shim.off`）看 ES 是否仍然黑；若黑则查 SDL kmsdrm 的 `SDL_KMSDRM_*` |
| 红蓝有、绿没有、`flip_event_first=0` | flip 完成事件确实不来 | shim 就是正确解法，看 `shim_flips` 是否在涨 |
| 只有红 | 只有第一次 `SetCrtc` 生效 | 核内 DE 更新路径问题，要走驱动/DTB |
| 全黑 | 连第一次 `SetCrtc` 都到不了屏 | 回头看 DTB 的 DE/DSI 配置 |
| `shim_flips` 涨但屏幕仍黑 | SetCrtc 换 buffer 也不上屏 | 与上一条同因 |
| `shim_flips` 涨且 ES 出画面 | **通了**，转入下一阶段（旋转/分辨率/手柄） | 把 shim 固化成 port 的一部分 |
| 又一次 `ES rc=2` | 这次一定是 ES 真退出（日志在 tmpfs，重定向必成功） | 看 `kms_es.log` 末尾 |

---

# 第 16 轮：内核被 kmsprobe 彻底证明清白

## 一、kmsprobe 的结果（开机 01:40:45 CET，用户目视确认红/蓝/绿都出现）

原始输出（`kmsprobe.txt`，本轮卡已清空，以下为当时完整内容）：

```
kmsprobe: opening /dev/dri/card0
kmsprobe: drmSetMaster rc=0 (master)
kmsprobe: 2 connectors 2 crtcs 0 fbs
  connector 133 type=16 status=1 modes=1 encoder=132
  connector 135 type=11 status=2 modes=0 encoder=0
kmsprobe: connector 133 mode 720x960 720x960@60 clock=48467
kmsprobe: crtc 94
kmsprobe: crtc before: fb=143 pos=0x0 mode_valid=1
  RED: fb=145 handle=1 pitch=2880 size=2764800 colour=0xff0000
  BLUE: fb=146 handle=2 pitch=2880 size=2764800 colour=0x0000ff
  GREEN: fb=147 handle=3 pitch=2880 size=2764800 colour=0x00ff00
  WHITE: fb=148 handle=4 pitch=2880 size=2764800 colour=0xffffff

=== TEST 1: SetCrtc with a NEW framebuffer ===
  panel: RED for 5 s
  SETCRTC RED rc=0 ok
  panel: BLUE for 5 s
  SETCRTC BLUE rc=0 ok

=== TEST 2: one page flip with PAGE_FLIP_EVENT ===
  panel: GREEN for 3 s
  green  PAGE_FLIP rc=0 (accepted)
  green  poll=1 revents=0x1 event=1 seq=1542

=== TEST 3: 12 flips ===
  loop   PAGE_FLIP rc=0 (accepted)   (x12)
  loop   poll=1 revents=0x1 event=1 seq=1721 .. 1732
  crtc after: fb=148

=== RESULT (also visible on the panel) ===
  flip_event_first = 1
  flips_completed  = 12/12
  fps              = 60.6
  events_total     = 13
```

四条结论，全部闭合：

1. `drmSetMaster` 成功，**没有别的客户端占着 master**（之前 v13 的 EACCES 是 ES 残留 fd）。
2. **`drmModeSetCrtc` 换新 framebuffer 能上屏，而且换两次都行** —— 用户亲眼看到红、蓝。
   DE 的换帧路径完全正常，之前"只有第一帧上屏"的猜测作废。
3. **`drmModePageFlip(PAGE_FLIP_EVENT)` 被接受，完成事件按时到达。**
4. **seq 严格 +1（1721→1732，无缺口），12/12 完成，60.6 fps** —— vblank 计数、
   IRQ、事件投递全部健康。

`seq=1542` 到 `1721` 之间跳了 179 帧 ≈ 3 s @60 Hz，正好是 TEST 2 到 TEST 3 之间的
`sleep(3)` —— 连"跳号只出现在我们没翻页的空档"这一点都对上了。

**至此 sunxi-drm / vblank / atomic commit / DE 旋转 / DSI 面板全部排除。故障 100% 在
SDL/ES 这一侧。**

## 二、但 v15 的 ES 阶段是废的 —— 而且是我自己造成的

`kms_es.log` 只有 **124 字节**（就一行 dbus 警告），`shim flips=0`，ES 跑满 70 s
被 `timeout` 杀掉（`rc=124`）。shim 一行都没打印，说明 **ES 连一次 libdrm 调用都没走**。

原因：v15 在启动 ES 前打开了 `drm.debug=52`，但**忘了像 v13 那样把 console loglevel 压到 1**。
于是内核在 vblank 中断里每帧 `printk` 一行 `drm_update_vblank_count`，同步写到
`ttyAS0`（115200 串口）和 `tty0`：

| 版本 | vblank 实测间隔 | 等效刷新率 |
|---|---|---|
| v13（`echo 1 > /proc/sys/kernel/printk`） | 0.0168 s | 59.5 Hz |
| **v15（console level 7）** | **0.027 ~ 0.034 s** | **29 ~ 37 Hz** |

整个系统被打到半速，`udevd` 在 t=79.8 报 `worker [548] ... card0 is taking a long
time`。ES 光是打出 banner 就需要约 31 s 的干净 CPU，70 s 的饥饿时间当然走不完。
环型缓冲区也被 vblank 刷满，所以 `final.txt` 里 `dmesg | grep mmc` 是空的（其实本轮
通道有两次写失败）。

## 三、v15 的另外两个 bug

1. **`cw()` 用了一个共享的临时文件 `/tmp/.cwtxt`**，而它会被并行子 shell 调用：
   `es_state.txt` 里最终装的是 `drm_dump_4` 的内容，同时 `drm_dump_4.txt` 报 LOST。
   v16 改成 `/tmp/.cwt.$(basename "$1")`。
2. `drm_dump 1..5` 五份采样纯属浪费（除了 vblank 什么都没抓到），v16 全部删除。

顺带一个好消息：本轮 `cw: remount repaired es_state.txt` —— **`mount -o remount,rw`
修复逻辑在真实故障上生效了一次**，这条兜底是有价值的。

## 四、v16 的改动

| 项 | v15 | v16 |
|---|---|---|
| `drm.debug` | 52，ES 全程开 | **完全关闭**，机器保持干净 |
| console loglevel | 7（默认） | **1**（`echo 1 > /proc/sys/kernel/printk`） |
| ES 窗口 | 70 s | **120 s** |
| `es_state` 采样 | 1 次（t+50） | **2 次（ES+50 / ES+95）**，可区分"还在加载"与"已经卡死" |
| 中途快照 | 无 | **ES+65 拷一份 `kms_es_65s.log`**，机器挂了也有前 60 秒 |
| `cw` 临时文件 | 全局共享 | 按目标文件名唯一 |
| 误杀 | 连系统 `dbus-daemon` 一起杀 | 只杀 `dbus-run-sessio` |
| kmsprobe | 每轮跑 | 默认跳过，需要时建 `probe.on` |
| shim 可观测性 | 只在首次调用时打印 | **构造器在加载时打印 `preloaded into pid N`** |

`es_state` 里新增：每线程 `state/wchan/cpu ticks`、DRM plane 归属、**包括 mali/gpu 的
中断计数**、`/proc/loadavg`、`ps`。两次采样 45 s 间隔，用来分辨：

- 如果 **mali IRQ 不动 + disp IRQ 在动 + 主线程 futex** → 卡在 GPU 作业完成等待
  （Mesa/panfrost），而不是 SDL 的 flip 等待；
- 如果 **shim 打出 `cached SetCrtc` 但没有 `flip #n`** → ES 已经拿到窗口但从未提交第一帧；
- 如果 **shim 打出 `flip #n` 且面板出现画面** → 通了。

## 五、v16 判读表

| `es_verdict.txt` / 面板 | 结论 | 下一步 |
|---|---|---|
| `shim preloaded lines > 0` 且 `flips > 0`，面板出画面 | **通了** | 转旋转/分辨率/手柄/音频 |
| `preloaded > 0`、`setcrtc > 0`、`flips = 0` | ES 卡在第一帧渲染（GL 侧） | 查 panfrost 作业完成；给 Mesa 加 `PAN_MESA_DEBUG=debug` |
| `preloaded > 0`、`setcrtc = 0` | ES 没走到 SDL 建窗 | 回到 ES 自身初始化（对比 v13 日志最后一行） |
| **`preloaded = 0`** | **LD_PRELOAD 没传进去**（`stdbuf` 覆盖了它） | 去掉 `stdbuf`，改用 `LD_PRELOAD` 直接 exec |
| `kms_es.log` 仍只有 124 字节 | ES 在打印 banner 前就停了 | 看 `es_state_a/b` 的 wchan 与 CPU ticks 有没有前进 |

---

# 第 17 轮：v16 的 shim 是被静态库废掉的 —— 改用 ioctl 级示波器

## 一、v16 到底发生了什么（ES 第一次真正跑起来）

ES 这一轮跑满了 120 秒，日志 **268,935 字节**（v15 只有 124 字节，即一行 dbus 警告），
说明进程从头到尾是健康的：

| 时刻 | 事件 |
|---|---|
| 01:52:56 | `EmulationStation - v42, built Nov 20 2026 - 13:11:38` |
| 01:52:57 | `Window::init` / `Creating window...` |
| 01:53:05 | ES 3.2 建不出来（`EGL_BAD_MATCH`），退回 3.1 —— **这一步花了 8 秒** |
| 01:53:06 | `GL ES context: 3.1` / `Mali-G57 MC1 (Panfrost)` / `Mesa 26.2.5` |
| 01:53:07 | `WatchersManager : Starting` / `fireEvent: start` |
| 01:53:08 | 主题解析完、`adc_gamepad` 加入、`NetworkThread` + `HttpServerThread` 起来 |
| 01:53:08 | `fireEvent: system-selected c64`、help SVG 光栅化 ← **主线程最后一行** |
| 01:53:08 → 01:54:09 | 3638 号线程每 5 s 轮询 `batocera-padsinfo` / `batocera-planemode` |

`es_state_b`（uptime 104）：
主线程 `syscall=98`（arm64 的 `futex`），724 ticks；ES 持有 `/dev/dri/card0` ×3 +
`renderD128` ×3；`panfrost-job` 中断 3,075 次。

主线程停在 futex 上，正是 `SDL_WaitEventTimeout()` 在空闲 UI 里的样子 —— ES 已经进入
渲染循环，在等输入。

## 二、v16 那个 shim 的读数为什么一文不值

`setcrtc=0 flips=0` 曾经被我读成"ES 从没调用 libdrm"。错。看 Batocera 的 SDL2：

```
$ readelf -d usr/lib/libSDL2-2.0.so.0.3200.10
    NEEDED  libm.so.6
    NEEDED  libc.so.6
    NEEDED  ld-linux-aarch64.so.1        <- 没有 libdrm.so.2
$ nm -D libSDL2-2.0.so.0.3200.10 | grep drm
    (空)
```

`strings` 里那一堆 `drmModeSetCrtc` 只是 SDL 拼错误提示用的字符串，不是符号。
结论：**libdrm 被静态链进了 libSDL2**。库内部的 `drmModeSetCrtc()` 在链接期就解析成
PC 相对调用，永远不走 PLT，所以用 LD_PRELOAD 换掉同名符号**从原理上不可能拦到**。
56 行 `preloaded into pid N` 只证明预加载穿透了 dbus 子树，与 DRM 无关。

## 三、另一条"证据"也被自己否掉了

"DSI 中断 60 Hz，说明 ES 的画面在扫描"——不成立：

| 时刻 | `5506000.dsi0`（IRQ 19）累计 | 折算 |
|---|---|---|
| uptime 59（ES 刚起步，尚未 modeset） | 3,387 | 3,387 / 59 = **57 次/秒** |
| uptime 104（ES 跑了 45 s） | 6,099 | 45 s 内 +2,712 = **60.2 次/秒** |

两个数字一样。CRTC 从开机起就一直开着扫描控制台/logo，所以 DSI 的速率对"谁拥有
CRTC"毫无信息量。这是个反例，必须记下来。

## 四、源码给出的判读基准

Batocera 的 ES 主循环（`es-app/src/main.cpp`）：

```cpp
while (running) {
    int screenSaverTimeout = screensaver.getNextUpdateTimeout();
    bool screenSaverWait = screenSaverTimeout > 0;
    bool ps_standby = !screenSaverWait && PowerSaver::getState() && ...;

    if (screenSaverWait)  eventResult = SDL_WaitEventTimeout(&event, screenSaverTimeout);
    else if (ps_standby)  eventResult = SDL_WaitEventTimeout(&event, PowerSaver::getTimeout());
    else                  eventResult = SDL_PollEvent(&event);
    ...
    if (window.isSleeping()) { lastTime = SDL_GetTicks(); SDL_Delay(1); continue; }
    ...
    window.update(deltaTime);
    window.render();          // 只画后备缓冲，不 swap
    Renderer::swapBuffers();  // <-- 每帧无条件
}
```

`Window::render()` 不换缓冲，`Renderer::swapBuffers()` 才是唯一的提交点，而且**没有
任何条件门控**（只有 `isSleeping()` 会 `continue` 跳过整帧）。

于是判读基准变得非常硬：**只要 ES 进了这个循环，就必然每帧一次
`SDL_GL_SwapWindow`**（该符号在 ES 的导入表里）。所以 `PAGE_FLIP` 的计数是这件事
唯一的仲裁者。

## 五、v17 的三件新仪器

### 1. `kmsiotrace.so` —— ioctl 级 DRM 示波器

拦 `ioctl()`。`ioctl` 在 libc 里，而 libSDL2 的 libc 是**动态**链接的，所以静态
libdrm 挡不住它。每类 DRM 命令计数 + 前 24 次明细 + 每 10 s 一行累计 `SUM`：

```
[ 12.34] SETCRTC crtc=94 fb=145 conns=1 mode=720x960@60 "720x960" -> rc=0
[ 12.35] PAGE_FLIP crtc=94 fb=146 flags=0x0 -> rc=0
[ 20.00] SUM pid=1608 setcrtc=1(ok1) pageflip=0(ok0) atomic=0(ok0) addfb2=0 ...
```

用 `syscall(SYS_ioctl)` 转发，不需要 dlsym，不会递归；`errno` 跨日志保存。
请求号是 LP64 UAPI 常量（arm64 与 x86_64 编码一致），从 `<drm/drm.h>` 生成，
不依赖交叉编译头文件。

**自带冒烟测试**：ES 启动前先用它跑 `modetest -M sunxi-drm -c`，只有看到
`KMSIOTRACE armed` 才真的 `export LD_PRELOAD`。仪器坏了就不会污染整轮实验，
而是直接退回无预加载状态，并在 `run.log` 里留一行。

### 2. `uipress` —— uinput 按键注入

`CONFIG_INPUT_UINPUT=y`（虽然 `CONFIG_INPUT_JOYDEV` 没开）。在 ES+25 s 和 ES+70 s
各建一个虚拟键盘按一次键。作用有二：验证 ES 是不是仅仅在等输入；如果是，这一下
就把第一帧逼出来。

### 3. `dri_state_*.txt` —— 整份 `state` 原样落盘

v16 里那两段空的原因是复合的：

- 脚本从头到尾**没挂载过 debugfs**（v15 恰好是挂着的），所以读不到文件；
- 即使读到，`grep -E "^crtc\\["` 也**永远匹配不到** —— sunxi-drm 的 `state` 文件
  只有 `plane[...]` 段，没有 `crtc[...]` 段。

v17 显式 `mount -t debugfs`，把挂载状态、文件字节数、plane 归属、`clients` 和整份
`state` 一起写盘。`plane[89]` 的 `fb=` 与 `allocated by` 就是"扫描链上到底是什么"
的地面真相。

### 4. 末尾的活体标记

ES 被杀掉之后，`kmsprobe` 再画一遍红/蓝/绿/白。这是给人眼看的：如果末尾有颜色闪，
说明面板通路一直活着，那么 ES 阶段的黑屏就真的属于 ES。

## 六、v17 判读表

| `kms_io.log` / `dri_state` | 结论 | 下一步 |
|---|---|---|
| `pageflip > 0` | ES 在正常出帧，画面就在扫描链上 | 黑屏另有原因：查 GBM/EGL surface 与实际扫描 buffer 是否同一块 |
| `pageflip > 0` 且 `plane[89]` 的 `allocated by = emulationstatio` | 内容确定上屏 | 就是旋转/缩放/裁切问题，转 `--screenrotate` |
| `setcrtc = 1`、`pageflip = 0` | ES 卡在循环之前，或 `isSleeping()` 一直为真 | CRTC 停在 SDL 的哑 fb 上 → 查 `Window::isSleeping` 与 powersaver |
| `setcrtc = 0`、所有计数为 0 | 示波器没装上（冒烟测试会先在 `run.log` 里报 `tracer smoke test`） | 看 `run.log` 那行 rc/armed |
| 按键后 `pageflip` 从 0 变正 | ES 只是在等输入 | 找"为何首帧不画"，同时可用注入作为临时方案 |

## 七、v17 开关文件

| 文件 | 作用 |
|---|---|
| `estart.on` | 跑 kmsdrm 实验（必需） |
| `iotrace.off` | 不预加载 `kmsiotrace.so` |
| `nouinput.off` | 不注入按键 |
| `endprobe.off` | 跳过末尾的颜色闪烁 |
| `s31.on` | 保留真的 `S31emulationstation`（labwc） |
| `joycond.on` | 保留真的 `S97joycond` |
| `joypad.off` | 不 `insmod rgp_joypad.ko` |
| `wifi.on` | `insmod` 厂商 `8723ds.ko` |
| `noaudio.on` | 屏蔽 `S06audio` |
| `hb.off` | 不写心跳 |

## 八、卡上产物校验（v17）

| 文件 | 字节 | md5 |
|---|---|---|
| `extra.sh` (v17) | 25,570 | `6270c521226b38339a5b948b3504e00d` |
| `kmsiotrace.so` | 71,520 | `9e1d27e0906f9fcbee9f507dd7ca36ee` |
| `uipress` | 635,656 | `f7ba8552fb1aaeb2d119ec3a3a3cd41c` |
| `kmsprobe` | 851,344 | `9ea52085adfececfc2d6382e59d4b342` |

`kmsiotrace.so` 只依赖 `libc.so.6` + `ld-linux-aarch64.so.1`，GLIBC 最高 2.17；
`uipress` 是静态 aarch64。两者都是 `-Wall -Wextra` 零警告编译。

---

# 第 18 轮：modeset 从来不是问题 —— 是 ES 在 futex 上死锁，画面内容是黑的

## 一、v17 的三条硬读数

### 1. ioctl 示波器装上了，ES 一生只有一次 flip

冒烟测试 `armed=1`（仪器可信）。ES（pid 1673）在整整 170 秒里只发了这些 DRM 命令：

```
[ 36.037] SETCRTC crtc=94 fb=143 conns=1 mode=720x960@60 "720x960" -> rc=0
[ 36.054] SETCRTC crtc=94 fb=145 conns=1 mode=720x960@60 "720x960" -> rc=0
[ 36.057] PAGE_FLIP crtc=94 fb=146 flags=0x1                      -> rc=0
```

之后 **133 秒一条 DRM 命令都没有**。累计行：

```
[ 37.161] SUM pid=1673 setcrtc=2(ok2) pageflip=1(ok1) atomic=0(ok0)
          addfb=0 addfb2=2 setplane=0 dirtyfb=0 rmfb=0
          getres=2 getconn=2 getcrtc=1 getplane=0 other=4016
```

`getplane=0` 顺带证明 SDL 走的是 legacy 路径（不碰 plane 资源），这也解释了为什么
它只用 SetCrtc + PageFlip。

`fb=143` 是 `sunxi_fbdev` 的（720×1920 双帧 ypan），145/146 是 SDL 自己的两块
（`addfb2=2` 对应）。

### 2. 扫描链上确实是 ES 的 buffer，而且 TCON 一切正常

`/sys/kernel/debug/dri/0/state` 在 uptime 76 / 116 / 161 三次采样完全一致：

```
plane[89]: fb=146
    allocated by = emulationstatio
    format=AR24  size=720x960  pitch=2880  modifier=0
crtc[94]: enable=1 active=1  mode "720x960": 60 48467 ...
    on: 720x960@60&600Mhz->tcon0 irqcnt=4248 err=0
connector[133]: DSI-1  crtc=DE-0
```

**结论：modeset、DE、DSI、TCON 全部正常工作，平面上挂的就是 ES 的 framebuffer。
黑的是 fb 146 的内容，不是通路。** 从 v11 到 v16 追的"没上屏"整条线到此关闭。

### 3. 主线程是死锁，不是等输入

三次采样间隔 85 秒，除一个线程 tick 3→4→8 之外**逐字节相同**：

| 项 | uptime 74 | uptime 114 | uptime 159 |
|---|---|---|---|
| 主线程 1673 wchan | `futex_wait_queue_me` | 同 | 同 |
| 1673 cpu ticks | **763** | **763** | **763** |
| `voluntary_ctxt_switches` | **9534** | **9534** | **9534** |
| `VmRSS` | 158232 kB | 158232 kB | 158232 kB |
| Threads | 13 | 13 | 13 |

85 秒里 0 个 tick、0 次自愿上下文切换，不可能是 `SDL_WaitEventTimeout`（那会走
时钟）。这是一个**永远不会被唤醒的条件变量**。

## 二、时间轴把死点夹死了

| 时刻 | uptime | 事件 |
|---|---|---|
| 02:19:59 | 15.98 | `es.marker` —— ES exec（**比 /userdata 挂载早 4 秒**）|
| 02:20:11 | ~20.1 | `EXT4-fs (mmcblk0p6) mounted`，/userdata 才可用 |
| 02:20:35 | ~52 | SetCrtc ×2 + 唯一那次 PageFlip（第一帧出去了）|
| 02:20:50 | ~67 | 主线程**最后一行日志**（`/help/F1.svg` 光栅化）|
| 02:20:51 → 02:22:50 | | 主线程停在 futex，再也不动 |

**第一帧在 02:20:35 就已经上屏，之后 ES 又正常跑了 15 秒（继续懒加载贴图），
然后才死在 `update()` / `render()` 里面。** 死点不在 swap 上。

而 Batocera 的 ES 主循环里，`window.update()` 每帧都会调 `AudioManager::update()`
——ES 链接 `libpulse`，这台板子没有任何可用声卡。**一个永不唤醒的音频锁，症状恰好
就是"第一帧成功 + 主线程 futex + 零 CPU"。**

## 三、末尾颜色标记为什么没亮（这是个独立的坑）

```
kmsprobe: drmSetMaster rc=-1 Device or resource busy
SETCRTC RED rc=-13 Permission denied
```

不是面板死了，是**拿不到 master**。原因是 `drm_file` 在 fork 后是共享的：ES 派生的
子进程（`batocera-padsinfo`、`batocera-planemode` …）**继承了 ES 的 DRM fd**，
父进程被 `kill -9` 之后，那个 master `drm_file` 还被这些子进程的 dup 引用着。
证据：ES 被 kill 之后 `plane[89] fb=146` 依然存在（fb 随 drm_file 释放）。

所以 v17 那轮"黑屏"里**不包含**末尾的颜色测试，那一测根本没执行。

## 四、v18 一次上四件事

### 1. 自动定位（若仍死锁）

- 每线程 `comm`（libpulse 会给自己的线程起名）
- 完整 fd 表（pulse socket 会露出来）+ `/proc/net/unix` 里的 pulse/dbus 项
- 整份 `/proc/PID/maps` 存盘（`es_maps_*.txt`），配合 `/proc/PID/syscall` 里的
  futex uaddr 就能定位到"这把锁属于哪个 .so"

### 2. 破锁（三条互相独立，任一条成立就活）

| 改动 | 理由 |
|---|---|
| 默认屏蔽 `S06audio` | 板上无可用声卡，去掉 ALSA 半初始化 |
| `SDL_AUDIODRIVER=dummy` | 把 libpulse 从 ES 里摘出去 |
| `vblank_mode=0` | 关掉 Mesa 自己的换帧节流 |
| 等 `/userdata/system` 就绪再启 ES | v17 早 4 秒启动，设置全读默认值 |

### 3. 把像素本身读出来（`fbdump`）

`drmModeGetFB2` → `drmPrimeHandleToFD` → `mmap`，不需要 master，可以在 ES 运行时读。

- 统计：整块 buffer 的非零字节比例、min/max/mean、非黑像素比例、32px 网格上的
  不同颜色数
- 原始帧落盘 `fb_shot.raw`（720×960×4 = 2,764,800 B），本地转 PNG 直接看：

```sh
ffmpeg -f rawvideo -pix_fmt bgra -s 720x960 -i fb_shot.raw -frames:v 1 fb_shot.png
```

（pitch 2880 = 720×4，无 padding；ARGB8888 在内存里就是 BGRA 字节序。）

### 4. 修好末尾标记

`dri_kill_all()`：ES 死后反复扫描 `/proc/*/fd`，把所有仍持有 `/dev/dri` 的进程
`kill -9`，最多重试 12 秒，然后才跑 `kmsprobe`。端到端把 `clients` 表也一起记下来。

## 五、v18 判读表

| 读数 | 结论 | 下一步 |
|---|---|---|
| 面板出现 ES 界面 | 音频锁就是死因 | 收尾：旋转/分辨率/手柄/音频 |
| 仍黑，但 `fbdump` 报 `non-black > 0` | 像素有内容却没上屏 → 内存/格式问题 | 查 modifier、CMA、DE 读地址 |
| 仍黑，`fbdump` 报 `non-black = 0` | ES 那帧确实是黑的 | 看 `es_maps` + 线程 `comm` 定位锁；对比 `[pulse]`/`[gpu]` 线程 |
| 有 flip 但只有一个，且 `fbdump` 两次一样 | 画面冻结在第一帧 | 同上，锁在 ES 内部 |
| 末尾红蓝绿白闪了 | 面板通路活着，且 master 问题已修好 | 以此为基线继续 |
| `endprobe.txt` 仍 `drmSetMaster rc=-1` | 还有别的 holder | 看端到端 `dri_holders` 与 `clients` |

## 六、卡上产物校验（v18）

| 文件 | 字节 | md5 |
|---|---|---|
| `extra.sh` (v18) | 29,069 | `7562c72b3aab3dd66dd19faa8caa7bb4` |
| `kmsiotrace.so` | 71,520 | `9e1d27e0906f9fcbee9f507dd7ca36ee` |
| `uipress` | 635,656 | `f7ba8552fb1aaeb2d119ec3a3a3cd41c` |
| `fbdump` | 850,656 | `a5f2eea8d232a146418a0b42203d4e41` |
| `kmsprobe` | 851,344 | `9ea52085adfececfc2d6382e59d4b342` |

## 七、v17 产物归档

`logs/r18_*`，18 个文件。另外卡上出现过 `FOUND.000/FILE0000.CHK`（2048 B，内容是
v16 那次 `kms_es.log` 的一段），是 Windows chkdsk 恢复的丢失簇 —— 再次证明 vfat
通道偶发写入损伤，日志一律先写 tmpfs 再拷的策略是对的。

---

# 第 19 轮：不拔卡了 —— 把 OTG 口变成网卡，把 ssh 挂上去

用户原话：「出现了ES界面，你看看现在能不能通过USB线连接掌机」。

这一轮不改显示，只解决一件事：**从今以后不再靠拔卡换文件**。

## 一、先回答「能不能」：内核侧是齐的，缺的只是没人去配

`squashfs` 里没有的、内核里全都有（`stock_kernel_config.txt` 原文）：

| 配置 | 值 |
|---|---|
| `CONFIG_USB_GADGET` | `y` |
| `CONFIG_USB_LIBCOMPOSITE` | `y` |
| `CONFIG_USB_CONFIGFS` | `y` |
| `CONFIG_CONFIGFS_FS` | `y` |
| `CONFIG_USB_CONFIGFS_RNDIS` / `CONFIG_USB_F_RNDIS` | `y` / `y` |
| `CONFIG_USB_CONFIGFS_ECM` / `CONFIG_USB_F_ECM` | `y` / `y` |
| `CONFIG_USB_CONFIGFS_ACM` / `CONFIG_USB_F_ACM` | `y` / `y` |
| `CONFIG_USB_CONFIGFS_MASS_STORAGE` / `CONFIG_USB_F_MASS_STORAGE` | `y` / `y` |
| `CONFIG_USB_CONFIGFS_F_FS` / `CONFIG_USB_CONFIGFS_F_HID` | `y` / `y` |
| `CONFIG_USB_SUNXI_UDC0` | `y` |
| `CONFIG_USB_SUNXI_USB_MANAGER` | `y` |
| `CONFIG_USB_SUNXI_TYPEC` | `y` |
| **`CONFIG_USB_SUNXI_GADGET`** | **未设置** |

启动日志（`logs/r18_bootlog.txt`）里的四行，是这一轮的全部依据：

```
[    0.492632] sunxi_usb_udc 4100000.udc-controller: sunxi:sunxi_usb_udc UDC Inner DMA Feature - wordaddr: -1, extend: disabled
[    6.709244] sunxi:ehci_sunxi:[INFO]: [sunxi-ehci0]: probe, pdev->name: 4101000.ehci0-controller
[    6.744638] sunxi:ehci_sunxi:[INFO]: [sunxi-ehci0]: Not init ehci0
[    6.812106] sunxi:ohci_sunxi:[INFO]: [sunxi-ohci0]: Not init ohci0
[    6.836110] sunxi:sunxi_usbc:[INFO]: OTG can't find bcten-gpio, use default mode.
[    6.861081] sunxi:sunxi_usbc:[INFO]: get id is fail, -84
```

读法：**设备侧控制器在 0.49 s 就 probe 完并注册了 UDC；主机侧那对 EHCI/OHCI 反而
主动 `Not init` 了。** 一个「主机控制器拒绝初始化」的口子，不是在当主机用。
角色管理器读不到 ID 脚（`-84`），退回默认，默认是 device。

唯一缺的东西，是内核永远不会自己做的那一步：**没有任何脚本写过
`/sys/kernel/config/usb_gadget/`**。所以在 v19 之前，插线必然毫无反应。

## 二、`# CONFIG_USB_SUNXI_GADGET is not set` 反而是好消息

Allwinner 老 BSP 的私有 gadget 框架（`usb_gadget_register_driver()` 那一套）
没有编进去，说明这颗 `sunxi_usb_udc` 是走标准 `usb_add_gadget_udc()` 注册的，
也就是**通用的 configfs / LibComposite 栈能直接驱动它**。如果反过来
`CONFIG_USB_SUNXI_GADGET=y`，configfs 那条路才真的要犯难。

## 三、rootfs 里两个符号链接决定了一切

用 `unsquashfs -ll` 读出来的原话（7z 在 Windows 上建不了符号链接，只会给 0 字节文件，
这一点误导过一次判断）：

```
lrwxrwxrwx root/root  21  squashfs-root/etc/dropbear -> /userdata/system/.ssh
lrwxrwxrwx root/root  22  squashfs-root/etc/shadow   -> ../run/batocera.shadow
-rw-r--r-- root/root 657  squashfs-root/etc/passwd
```

`root:x:0:0:root:/userdata/system:/bin/bash`

三条推论，每一条都改了实现：

1. **真正被读的口令文件在 tmpfs 上**（`/run/batocera.shadow`），可写，但每次
   启动都会重建 —— 所以补口令必须每次开机做一遍，不能「改一次就好」。
2. **dropbear 的 host key 目录和 root 的 `~/.ssh` 是同一个目录**
   （`/userdata/system/.ssh`，因为 `$HOME=/userdata/system`）。host key 放这里，
   PC 端指纹就不会每次开机都变。
3. root 的 shell 是 `/bin/bash`、家目录存在，除此之外没有别的门槛。

还有一条不是文件问题：**dropbear 的 `checkusername()` 在挑认证方式之前就先看口令
字段，以 `!` 或 `*` 开头直接判 locked，根本轮不到看公钥。** 所以只丢一个
`authorized_keys` 是不够的，root 必须有一个真口令。给的明文是 `linux`（和原厂一致）。

## 四、地址为什么给两个

rootfs 里**没有** busybox、`udhcpc`、`udhcpd`、`dnsmasq`（这是查 squashfs 文件清单
得出的，不是猜的），所以设备侧起不了 DHCP 服务端。于是 `usb0` 同时挂两个地址：

| 地址 | 给谁用 |
|---|---|
| `10.0.0.2/24` | 文档路线：PC 适配器设 `10.0.0.1/24`，`ssh root@10.0.0.2` |
| `169.254.99.99/16` | **零配置路线**：Windows 拿不到 DHCP 一定自配 `169.254.x.y`（APIPA），同在一个 `/16` 里，什么都不用设就能连 `ssh root@169.254.99.99` |

`.99.99` 是故意挑在 Windows 分配区间（`169.254.1.0`–`169.254.254.255`）里极少撞的位置。

## 五、v19 改了什么

| 文件 | 作用 |
|---|---|
| `kmsfix/a527-usbnet.sh` | 新，509 行。configfs + RNDIS(+ACM) + 固定 MAC + MS OS 描述符 + 地址 + dropbear |
| `extra_v19.sh` | `ES_SECS` 默认 **0（不再上链，ES 一直跑）**；新增 USB 段；ES 日志镜像改成「体积变了才写」 |
| `deploy_v19.ps1` + `RUN_push_v19.cmd` | 先按内容找卡（不看盘符）→ md5 校验归档 → 才删卡上产物 → 备份 `extra.sh` → 推 4 个文件 → 逐个 md5 复核 |
| `usb_ip.ps1` + `RUN_usb_ip_as_admin.cmd` | PC 侧把 RNDIS 适配器设成 `10.0.0.1/24`，顺带清掉残留 APIPA |

gadget 失败是分级的，不会一次就死：`rndis+acm` → `rndis` → `acm`，每一级都写日志。
另外 **`usbnet.log` 同时写卡上和 `/userdata/a527/`**，因为这条 vfat 通道已经因为
写入失败坑过一轮（`FOUND.000` 那个 chkdsk 产物）。

`usbwatch.txt` 每 20 s 整份重写一次，随便什么时候拔卡都能看到最新状态。

## 六、卡上产物校验（v19）

| 文件 | 字节 | md5 |
|---|---|---|
| `extra.sh` (v19) | 29,746 | `e9b913b2399450932381be22394a62d6` |
| `a527-usbnet.sh` | 22,917 | `a070ea1e170c31e320a4c2281e58955c` |
| `id_ed25519.pub` | 95 | `8a5077942770235dfa31bbc694476d27` |
| `id_ed25519` | 399 | `7ee1c8e8c27fb0a88fb75e53342281c7` |

## 七、判读表

| 读数（`usbwatch.txt` / `usbnet.log`） | 结论 | 下一步 |
|---|---|---|
| `usb0` 出现 + 两个地址都在 | gadget 绑上了 | PC 侧直接 `ssh root@169.254.99.99` |
| `UDC=[]`，日志里 `BIND FAILED` | 角色没切到 device | 看 `recon` 段里 `node .../usbc0` 的属性表，找 `otg_role` / `usb_device` 真实名字 |
| `NO UDC -- /sys/class/udc is empty` | UDC 没注册 | 回到 DTB / `sunxi_usb_udc` probe 时间点 |
| `usb0` 在但 `state=[not attached]` | 线没通到 device，或口是 host 口 | 换 USB-C 口 / 换数据线（很多线只有电源） |
| 适配器出现但拿不到地址 | PC 侧没配 | 跑 `RUN_usb_ip_as_admin.cmd` |
| Windows 设备管理器黄色感叹号 | MS OS 描述符没生效 | 日志里看 `os_desc interface.rndis` 那段 |
| `dropbear` 有 pid 但连不上 | 口令/firewall | 看 `shadow:` 那几行的前后值 |


---

# 第 20 轮：横屏（以及串口 shell 的常驻重生）

用户原话：「现在还是竖屏显示，改成横屏显示」。

## 一、旋转从哪来

面板只有 720x960 一个 mode，KMS 给 ES 的就是竖屏，ES 也就按 720x960 竖着排版。
不动 DTB、不装合成器的办法只有一个：**ES 自己的旋转开关**。

ES 二进制里直接搜得到三串证据：

```
--screenrotate
Invalid screenrotate supplied.
ScreenRotate
```

`ScreenOffsetX / ScreenOffsetY / --screenoffset` 就在它旁边，是同一组参数。
语义是 0/1/2/3 = 0/90/180/270 度；ES 保留 720x960 的 KMS mode，把渲染转过来，
于是逻辑分辨率变成 960x720 —— 不用新 mode，不用 labwc，不用 `araca`。

页面上新增一行：

```
stdbuf -o0 -e0 timeout -k 5 $ES_SECS dbus-run-session -- \
    /usr/bin/emulationstation --no-splash --debug --screenrotate $ROT
```

`$ROT` 来自 boot 分区上的 **`rotate.cfg`**（一个字符）：`1` 默认横屏、`3` 反方向、
`0` 回竖屏。改这一个字节不用重刷任何东西。

还加了防黑屏兜底：如果 ES 打印 `Invalid screenrotate supplied.` 并退出，
脚本会自动**不带该参数重启一次 ES**，最坏结果是"又变回竖屏"，绝不会黑屏。

## 二、顺手修掉的串口坑（v19 的设计缺陷）

v19 在 `/dev/ttyGS0` 上挂了一个**一次性**的 `sh -i`：

```sh
setsid sh -c 'exec sh -i </dev/ttyGS0 >/dev/ttyGS0 2>&1' </dev/null >/dev/null 2>&1 &
```

后果很直接：**任何人解绑 ACM function，tty 消失，`sh -i` 读到 EOF 就退出**；
重新绑回之后 tty 又回来了，但没有进程读它，于是往 COM22 写任何东西都超时：

```
使用"1"个参数调用"Write"时发生异常:"信号灯超时时间已到"
```

这一轮在现场就吃了一次：为了验证 gadget 把 UDC 切到 `rndis1`，切完串口就再也回不来。

修法：换成常驻重生循环，tty 消失再出现会自动重新接管。

```sh
while : ; do
    [ -c /dev/ttyGS0 ] && sh -i < /dev/ttyGS0 > /dev/ttyGS0 2>&1
    sleep 1
done
```

## 三、这一轮查清的 Windows RNDIS 事实

gadget 本身完全成功：`VID_1D6B&PID_0104\A527BAT000001` 枚举出来了，`MI_02` 认成
COM22（OK），RNDIS 那一路 `MI_00` 是 `CM_PROB_FAILED_INSTALL`。根因不是描述符：

| 查的东西 | 结果 |
|---|---|
| 全盘搜 `MS_COMP_RNDIS` | **没有任何 INF 包含它** |
| `netrndis.inf` 的 models 段 | 只匹配合成 ID `ms_rndisusb` / `ms_rndisusb6` |
| `usb8023.sys` / `usb80236.sys` / `rndismp6.sys` | 全部存在 |
| `UsbNcm.sys` | **不存在** → Windows 11 26300 没有 NCM |

真正的入口在 `wceisvista.inf`：

```
%WindowsCeDevice% = RNDIS.NT.5.1, USB\Class_E0&SubClass_01&Prot_03
include = netrndis.inf
needs   = Usb_Rndis.NT.5.1
```

也就是说**单功能 RNDIS（设备级 `bDeviceClass=0xE0/0x01/0x03`）会免驱自动装**。
Linux 的 `f_rndis` 把控制接口报成 `02/06/00`（CDC-ECM 形状），所以复合设备里
`MI_00` 只能拿到 `USB\Class_02&SubClass_06`，永远匹配不上 —— 这就是失败的真正原因。

设备级 0xE0 这条路留到下一轮用已经稳定的串口去实测，本轮先不换（换了就没有 ACM
退路，一旦不认就只剩拔卡）。

## 四、卡上产物校验（v20）

| 文件 | 字节 | md5 |
|---|---|---|
| `extra.sh` (v20) | 32,495 | `88af546c04689699e644e87e94ba26f4` |
| `a527-usbnet.sh` | 23,361 | `98631fd9685675bdc953216b12c9fa16` |
| `rotate.cfg` | 1 | 内容 `1` |
| `id_ed25519.pub` | 95 | `8a5077942770235dfa31bbc694476d27` |
| `id_ed25519` | 399 | `7ee1c8e8c27fb0a88fb75e53342281c7` |

## 五、判读表

| 现象 | 结论 | 下一步 |
|---|---|---|
| 菜单横向、方向正确 | `--screenrotate 1` 对了 | 继续收尾：手柄映射 / 音频 / WiFi |
| 菜单横向但上下颠倒 | 方向反了 | 把 `rotate.cfg` 改成 `3` |
| 还是竖屏，`run.log` 里有 `REJECTED --screenrotate` | 这个 ES 分支不认该参数 | 看 `/tmp/kms_es.log` 第一行 usage |
| 黑屏 | ES 启动即退 | `cat /tmp/kms_es.log` |
