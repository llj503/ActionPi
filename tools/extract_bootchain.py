#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 A527 掌机的启动链原始镜像 dump 到 TF 卡，供 PC 侧分析。

用法:  python extract_bootchain.py [HOST] [PWD]

输出目录（在 TF 卡上）: /media/NO_LABEL/a527dump/
  raw_first4m.bin      eMMC 前 4 MiB（GPT + boot0 + U-Boot + 分区表）
  p1_bootresource.img  p1  boot-resource  32 MiB
  p2_env.img           p2  env            16 MiB
  p3_boot.img          p3  boot           96 MiB   <-- 关键：启动负载
  vendor_blob.bin      /boot/boot/vendor  95 MiB   <-- 与 p3 对比
  boot_rest.tar.gz     /boot 除 vendor 外的内容
  manifest.txt         md5 + 头部字节 + 模块列表
"""
import sys
import paramiko

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.0.26"
PWD = sys.argv[2] if len(sys.argv) > 2 else "emuelec"
DEST = "/media/NO_LABEL/a527dump"

REMOTE = r"""
set -e
DEST=%(dest)s
mkdir -p "$DEST"

echo "### 0. 目标盘校验"
df -h /media/NO_LABEL 2>/dev/null || true
findmnt -no SOURCE /media/NO_LABEL 2>/dev/null || true

echo "### 1. 校验源设备"
ls -l /dev/mmcblk0 /dev/mmcblk0p1 /dev/mmcblk0p2 /dev/mmcblk0p3 2>&1 | head -8

echo "### 2. p3 头部（判定是否 Android boot.img）"
dd if=/dev/mmcblk0p3 bs=1 count=64 2>/dev/null | od -A d -t x1
echo "--- p3 偏移 0x800 起的 misc ---"
dd if=/dev/mmcblk0p3 bs=1 skip=2048 count=64 2>/dev/null | od -A d -t x1

echo "### 3. dump 前 4 MiB"
dd if=/dev/mmcblk0 of="$DEST/raw_first4m.bin" bs=1M count=4 2>&1 | tail -1

echo "### 4. dump p1 / p2 / p3"
dd if=/dev/mmcblk0p1 of="$DEST/p1_bootresource.img" bs=1M 2>&1 | tail -1
dd if=/dev/mmcblk0p2 of="$DEST/p2_env.img" bs=1M 2>&1 | tail -1
dd if=/dev/mmcblk0p3 of="$DEST/p3_boot.img" bs=1M 2>&1 | tail -1

echo "### 5. 复制 /boot/boot/vendor 与 batocera.board"
cp -f /boot/boot/vendor "$DEST/vendor_blob.bin" 2>&1 || echo "copy vendor FAILED"
cp -f /boot/boot/batocera.board "$DEST/batocera.board" 2>&1 || true

echo "### 6. /boot 其余内容打包"
tar czf "$DEST/boot_rest.tar.gz" -C / --exclude=boot/boot/vendor --exclude=boot/lost+found boot 2>&1 || true

echo "### 7. 内核模块 / 已加载驱动"
{ echo "--- ls /lib/modules ---"; ls /lib/modules 2>&1;
  echo "--- lsmod ---"; lsmod 2>&1;
  echo "--- /lib/modules/*/kernel/drivers/net/wireless ---";
  ls -R /lib/modules/*/kernel/drivers/net/wireless 2>/dev/null | head -40;
  echo "--- dmesg mmc/sdio ---"; dmesg 2>/dev/null | grep -iE "mmc|sdio|wlan|8723|aic|xr829|8189" | head -40;
} > "$DEST/manifest.txt" 2>&1

echo "### 8. 校验和"
{ echo "=== md5 ==="; cd "$DEST" && md5sum * 2>/dev/null;
  echo; echo "=== ls -l ==="; ls -l "$DEST";
  echo; echo "=== head hexdump raw_first4m ===";
  echo -n "LBA0  : "; dd if="$DEST/raw_first4m.bin" bs=512 count=1 2>/dev/null | od -A n -t x1 -N 16;
  echo -n "LBA256K(ITB?): "; dd if="$DEST/raw_first4m.bin" bs=1024 skip=256 count=1 2>/dev/null | od -A n -t x1 -N 16;
} >> "$DEST/manifest.txt" 2>&1

echo "### DONE"
cat "$DEST/manifest.txt"
"""


def main():
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    c.connect(HOST, 22, "root", PWD, timeout=10, banner_timeout=10,
              auth_timeout=10, look_for_keys=False, allow_agent=False)
    print(f"[+] 已连接 {HOST}，开始 dump（约 245 MiB 写入 TF 卡，需要几分钟）")
    _, out, err = c.exec_command(REMOTE % {"dest": DEST}, timeout=1800, get_pty=True)
    for line in iter(out.readline, ""):
        sys.stdout.write(line)
        sys.stdout.flush()
    rc = out.channel.recv_exit_status()
    e = err.read().decode("utf-8", "replace").strip()
    if e:
        print("[stderr]", e[-1500:])
    print(f"[*] 退出码 {rc}")
    c.close()
    if rc == 0:
        print("\n[✓] 完成。请把 TF 卡从掌机拔出、插回电脑，然后告诉我。")
    else:
        print("\n[!] 有步骤失败，请把上面的输出发给我。")
    return rc


if __name__ == "__main__":
    sys.exit(main())
