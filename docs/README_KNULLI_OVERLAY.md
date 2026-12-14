# Knulli rootfs 持久化（overlay 写回）

## 现象

Knulli 的 `/` 是 overlayfs：

```
overlay / overlay rw,lowerdir=/overlay_root/base,upperdir=/overlay_root/overlay,workdir=/overlay_root/work
/dev/loop0 /overlay/base squashfs (ro)   ← 只读底
tmpfs /overlay tmpfs rw,size=262144k     ← 256MB 内存 upper
```

- `/` **可写**，但写进内存 tmpfs，**重启全丢**
- `/boot` 运行时 ro（FAT 本身持久）
- `/userdata` exfat rw，唯一天然持久的分区

所以直接改 `/usr/bin`、`/etc` 重启即失效。

## 官方解法：`knulli-save-overlay`

脚本 `/usr/bin/knulli-save-overlay` 把内存 upper 写回 `/boot/boot/overlay`（ext4 镜像文件），
下次启动 initramfs 自动把它当作 upperdir 挂上 → rootfs 改动持久。

```sh
knulli-save-overlay          # 默认 100MB
knulli-save-overlay 512      # 指定 512MB（单位 M）
```

流程：remount `/boot` rw → 建/重建 ext4 文件 → mount 到 `/overlay/saved` →
`rsync -av --delete /overlay/overlay/ /overlay/saved/` → umount → `/boot` 回 ro。

**参数语义**：带数字参数会**先删掉已有 overlay 文件再重建**（脚本里 `rm -f`），
所以第二次调用必须把第一次已经写进去的内容一并算进去——它 rsync 的是当前内存 upper，
不是旧文件，没问题。

## 容量坑

默认 100MB **不够**。实测当前内存 upper 已 108MB（主要是 PPSSPP 字体资源）：
第一次默认调用 rsync 报 `No space left on device`，脚本回滚。

```sh
knulli-save-overlay 512      # 512MB 够用（实测写入 108MB / 507 文件）
```

`/boot` 是 5GB 分区（p1，2.1G 已用），512MB 无压力。

## 验证（必须重启，不能只看文件）

```sh
echo TEST_$(date +%s) > /usr/rootfs-persist-test.txt
knulli-save-overlay 512
reboot
# 上来后
cat /usr/rootfs-persist-test.txt     # 仍在 → 成功
rm -f /usr/rootfs-persist-test.txt
knulli-save-overlay 512              # 保存清理后的最终状态
```

辅助检查：

```sh
ls -lh /boot/boot/overlay                          # 512M ext4
e2fsck -fn /boot/boot/overlay                      # 干净
debugfs -R 'ls -l /usr/bin' /boot/boot/overlay     # 看保存了什么
```

## 与 custom.sh 的关系

原先所有 rootfs 级补丁都靠 `/userdata/system/custom.sh`（S99）每次开机重写回 `/usr`：

- PPSSPP wrapper（`PPSSPP_DISPLAY_ROTATION`）
- configgen 补丁 / 按键映射 / UID 修复

开启持久 overlay 后这些改动**已经写死在 rootfs**，但 `custom.sh` 保留无害——
它在已正确的基础上幂等重跑。要减少开机开销可以逐步移除，但没必要。

## debug 模式

`/overlay/bootmode.debug` 存在时 `knulli-save-overlay` 直接拒绝（rc=1）。
调试期想避免误写回时用得上。

## 结论

改 rootfs **不需要解包 squashfs / 改 initramfs / 动启动链**。
`knulli-save-overlay <size>` 是官方支持的唯一正确路径。
