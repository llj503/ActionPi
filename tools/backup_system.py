#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A527 定制固件前的全量备份。

备份内容（写入 F:\\dropbear-ssh\\batocera-fix\\a527-port\\backup\\）：
  gap_4m_36m.bin      4 MiB .. 36 MiB（找 U-Boot 本体用，32 MiB）
  p5_rootfs.img       p5 rootfs  1 GiB   （ext4, overlay 上层）
  p4_system.squashfs  p4 emusystem 2.5 GiB（squashfs 只读层）

已备份、直接跳过（仅校验 md5）：
  raw_first4m.bin / p1_bootresource.img / p2_env.img / p3_boot.img

每个文件都做「本地 md5 == 设备端 md5」逐字节比对。
"""
import hashlib
import os
import sys
import time

import paramiko

HOST = os.environ.get("A527_HOST", "192.168.0.26")
PWD = os.environ.get("A527_PWD", "emuelec")
BASE = r"F:\dropbear-ssh\batocera-fix\a527-port"
STOCK = os.path.join(BASE, "stock")
DEST = os.path.join(BASE, "backup")

# name, remote dd cmd, remote md5 cmd, expect bytes
JOBS = [
    ("gap_4m_36m.bin",
     "dd if=/dev/mmcblk0 bs=64k skip=64 count=512 2>/dev/null",
     "dd if=/dev/mmcblk0 bs=64k skip=64 count=512 2>/dev/null | md5sum",
     32 * 1024 * 1024),
    ("p5_rootfs.img",
     "dd if=/dev/mmcblk0p5 bs=64k 2>/dev/null",
     "md5sum /dev/mmcblk0p5",
     1073741824),
    ("p4_system.squashfs",
     "dd if=/dev/mmcblk0p4 bs=64k 2>/dev/null",
     "md5sum /dev/mmcblk0p4",
     2684354560),
]

ALREADY = [
    ("raw_first4m.bin", 4194304, "e9f9da2015e9b19463cd66be80d491d0"),
    ("p1_bootresource.img", 33554432, "828c00b03fe8c9145b356d479a33178f"),
    ("p2_env.img", 16777216, "31ed3b9d708a17cfc15fc760b43d7e9e"),
    ("p3_boot.img", 100663296, "7df34d4a8efb77e6d2a232f3c2c0d4fc"),
]


def md5_file(path, step=8 << 20):
    h = hashlib.md5()
    with open(path, "rb") as f:
        while True:
            b = f.read(step)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def connect():
    last = None
    for i in range(12):
        try:
            c = paramiko.SSHClient()
            c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
            c.connect(HOST, 22, "root", PWD, timeout=8, banner_timeout=8,
                      auth_timeout=8, look_for_keys=False, allow_agent=False)
            print(f"[+] 已连接 {HOST}", flush=True)
            return c
        except Exception as e:
            last = e
            print(f"    连接失败({i+1}/12): {type(e).__name__}", flush=True)
            time.sleep(5)
    raise RuntimeError(f"无法连接 {HOST}: {last}")


def remote_md5_cmd(c, mcmd):
    _, out, _ = c.exec_command(f"{mcmd} 2>/dev/null", timeout=3600)
    t = out.read().decode().strip()
    return t.split()[0] if t else "-"


def main():
    os.makedirs(DEST, exist_ok=True)

    print("=" * 66)
    print("第 1 步：校验已有备份")
    print("=" * 66, flush=True)
    for name, size, want in ALREADY:
        p = os.path.join(STOCK, name)
        if not os.path.exists(p):
            print(f"  [缺] {name}")
            continue
        got = md5_file(p)
        ok = (os.path.getsize(p) == size and got == want)
        print(f"  {'[OK]' if ok else '[!!]'} {name:24s} {os.path.getsize(p):>11d}  {got}")

    c = connect()

    print()
    print("=" * 66)
    print("第 2 步：备份缺失分区")
    print("=" * 66, flush=True)

    results = []
    for name, cmd, mcmd, expect in JOBS:
        path = os.path.join(DEST, name)
        print(f"\n[*] {name}  ({expect/1048576:.0f} MiB) -> {path}", flush=True)
        try:
            _, out, _ = c.exec_command(cmd, timeout=7200)
            h = hashlib.md5()
            n = 0
            t0 = time.time()
            last_tick = 0
            with open(path, "wb") as f:
                while True:
                    b = out.read(4 << 20)
                    if not b:
                        break
                    f.write(b)
                    h.update(b)
                    n += len(b)
                    if n - last_tick >= (64 << 20):
                        last_tick = n
                        el = time.time() - t0
                        sp = n / el / 1048576 if el else 0
                        pct = n * 100.0 / expect
                        print(f"    {n/1048576:8.1f} / {expect/1048576:.0f} MiB "
                              f"({pct:5.1f}%)  {sp:4.1f} MiB/s", flush=True)
            size_ok = (n == expect)
            local = h.hexdigest()
            print(f"    拉取完成 {n} B  size_ok={size_ok}  local_md5={local}", flush=True)

            print(f"    设备端计算 md5 ...", flush=True)
            dev = remote_md5_cmd(c, mcmd)
            same = (dev == local)
            print(f"    device_md5={dev}  {'MATCH' if same else 'MISMATCH'}", flush=True)
            results.append((name, n, local, dev, size_ok and same))
        except Exception as e:
            print(f"    [!] 失败 {type(e).__name__}: {e}", flush=True)
            results.append((name, 0, "-", "-", False))
            try:
                c.close()
            except Exception:
                pass
            c = connect()

    print()
    print("=" * 66)
    print("第 3 步：汇总")
    print("=" * 66)
    for name, n, local, dev, ok in results:
        print(f"  {'OK  ' if ok else 'FAIL'} {name:22s} {n:>11d} B  {local}")
    with open(os.path.join(DEST, "MANIFEST.txt"), "w", encoding="utf-8") as f:
        f.write(f"# A527 (board 5241) 全量备份  host={HOST}\n")
        f.write(f"# 时间: {time.strftime('%Y-%m-%d %H:%M:%S')}\n\n")
        for name, size, md5 in ALREADY:
            f.write(f"{md5}  {size:>11d}  stock/{name}\n")
        for name, n, local, dev, ok in results:
            f.write(f"{local}  {n:>11d}  backup/{name}\n")
    print(f"\n清单已写入 {os.path.join(DEST,'MANIFEST.txt')}")
    c.close()
    return 0 if all(r[4] for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
