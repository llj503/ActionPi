#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""通过 SSH 流式把 A527 掌机的原始镜像拉回本地（不需要插拔 TF 卡）。

用法: python fetch_raw.py [HOST] [PWD] [DESTDIR]
"""
import hashlib
import os
import sys
import paramiko

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.0.26"
PWD = sys.argv[2] if len(sys.argv) > 2 else "emuelec"
DEST = sys.argv[3] if len(sys.argv) > 3 else r"F:\dropbear-ssh\batocera-fix\a527-port\stock"

JOBS = [
    # (本地文件名, 远程命令, 期望字节数)
    ("raw_first4m.bin", "dd if=/dev/mmcblk0 bs=64k count=64 2>/dev/null", 4 * 1024 * 1024),
    ("p2_env.img", "dd if=/dev/mmcblk0p2 bs=64k 2>/dev/null", 16777216),
    ("p3_boot.img", "dd if=/dev/mmcblk0p3 bs=64k 2>/dev/null", 100663296),
    ("p1_bootresource.img", "dd if=/dev/mmcblk0p1 bs=64k 2>/dev/null", 33554432),
]


def stream(client, cmd, path, expect):
    _, out, err = client.exec_command(cmd, timeout=1200)
    h = hashlib.md5()
    n = 0
    with open(path, "wb") as f:
        while True:
            b = out.read(1 << 20)
            if not b:
                break
            f.write(b)
            h.update(b)
            n += len(b)
            if n % (16 << 20) < (1 << 20):
                sys.stdout.write(f"\r    {n/1048576:7.1f} MiB / {expect/1048576:.0f} MiB")
                sys.stdout.flush()
    sys.stdout.write(f"\r    {n/1048576:7.1f} MiB / {expect/1048576:.0f} MiB   ")
    ok = (n == expect)
    print(f"{'OK' if ok else 'SIZE-MISMATCH'}  md5={h.hexdigest()}")
    return n, h.hexdigest(), ok


def main():
    os.makedirs(DEST, exist_ok=True)
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    c.connect(HOST, 22, "root", PWD, timeout=10, banner_timeout=10,
              auth_timeout=10, look_for_keys=False, allow_agent=False)
    print(f"[+] 已连接 {HOST}")

    results = []
    for name, cmd, expect in JOBS:
        path = os.path.join(DEST, name)
        print(f"[*] {name}  ({expect/1048576:.1f} MiB)")
        try:
            n, md5, ok = stream(c, cmd, path, expect)
            results.append((name, n, md5, ok))
        except Exception as e:
            print(f"    [!] 失败 {type(e).__name__}: {e}")
            results.append((name, 0, "-", False))

    print("\n=== 汇总 ===")
    for name, n, md5, ok in results:
        print(f"  {name:24s} {n:>11d} B  md5={md5}  {'ok' if ok else 'FAIL'}")
    c.close()
    return 0 if all(r[3] for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
