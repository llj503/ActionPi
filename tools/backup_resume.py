#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A527 全量备份（断点续传版）。

针对设备 WiFi 频繁掉线的场景：每个文件用 `<name>.part` 保存进度，
断线后重连并从上次字节位置（MiB 对齐）继续 `dd`，不会前功尽弃。

校验：
  1. 大小必须等于分区容量
  2. 结构自检（squashfs / ext4 魔数）
  3. 设备端 md5（尽力而为，多次重试）与本地 md5 比对
"""
import hashlib
import os
import sys
import time

import paramiko

HOST = os.environ.get("A527_HOST", "192.168.0.26")
PWD = os.environ.get("A527_PWD", "emuelec")
DEST = r"F:\dropbear-ssh\batocera-fix\a527-port\backup"
MiB = 1 << 20

JOBS = [
    # 名字, 设备分区, 期望字节
    ("p5_rootfs.img", "/dev/mmcblk0p5", 1073741824),
    ("p4_system.squashfs", "/dev/mmcblk0p4", 2684354560),
]


def md5_file(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        while True:
            b = f.read(8 * MiB)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def connect(retries=40, gap=4):
    last = None
    for i in range(retries):
        try:
            c = paramiko.SSHClient()
            c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
            c.connect(HOST, 22, "root", PWD, timeout=6, banner_timeout=6,
                      auth_timeout=6, look_for_keys=False, allow_agent=False)
            print(f"    [连接成功]", flush=True)
            return c
        except Exception as e:
            last = e
            if i % 5 == 0:
                print(f"    [重连 {i+1}/{retries}] {type(e).__name__}", flush=True)
            time.sleep(gap)
    raise RuntimeError(f"连不上 {HOST}: {last}")


def try_disable_ps(c):
    """关掉 WiFi 省电（需要 iw），失败无所谓。"""
    for cmd in ("iw dev wlan0 set power_save off",
                "for i in $(ls /sys/class/net); do iw dev $i set power_save off 2>/dev/null; done"):
        try:
            _, o, _ = c.exec_command(cmd, timeout=10)
            o.read()
            break
        except Exception:
            pass
    try:
        _, o, _ = c.exec_command("iw dev 2>/dev/null | grep -E 'Interface|power_save' | head -8", timeout=10)
        t = o.read().decode("utf-8", "replace").strip()
        if t:
            print("    WiFi 状态:", " | ".join(t.split("\n")), flush=True)
    except Exception:
        pass


def fetch_resumable(part, part_dev, expect):
    attempt = 0
    while True:
        done = os.path.getsize(part) if os.path.exists(part) else 0
        if done >= expect:
            return done
        if done % MiB:
            # 只信任 MiB 对齐的进度
            done -= done % MiB
            with open(part, "r+b") as f:
                f.truncate(done)
        skip = done // MiB
        attempt += 1
        print(f"    第 {attempt} 轮: 已有 {done/MiB:.0f}/{expect/MiB:.0f} MiB, skip={skip}", flush=True)
        c = None
        try:
            c = connect()
            cmd = f"dd if={part_dev} bs=1M skip={skip} 2>/dev/null"
            _, out, _ = c.exec_command(cmd, timeout=3600)
            n = done
            t0 = time.time()
            tick = n
            with open(part, "ab") as f:
                while True:
                    try:
                        b = out.read(1 << 20)
                    except Exception as e:
                        print(f"      读取中断: {type(e).__name__}", flush=True)
                        break
                    if not b:
                        break
                    f.write(b)
                    n += len(b)
                    if n - tick >= (64 * MiB):
                        tick = n
                        el = time.time() - t0
                        sp = (n - done) / el / MiB if el > 0 else 0
                        print(f"      {n/MiB:7.0f}/{expect/MiB:.0f} MiB "
                              f"({n*100.0/expect:5.1f}%)  {sp:4.1f} MiB/s", flush=True)
            print(f"      本轮结束于 {n/MiB:.1f} MiB", flush=True)
        except Exception as e:
            print(f"      [!] {type(e).__name__}: {e}", flush=True)
        finally:
            if c:
                try:
                    c.close()
                except Exception:
                    pass
        if os.path.getsize(part) >= expect:
            return os.path.getsize(part)


def remote_md5(dev, tries=8):
    for i in range(tries):
        c = None
        try:
            c = connect()
            _, out, _ = c.exec_command(f"md5sum {dev}", timeout=3600)
            t = out.read().decode().strip()
            if t:
                return t.split()[0]
        except Exception as e:
            print(f"      md5 失败({i+1}): {type(e).__name__}", flush=True)
        finally:
            if c:
                try:
                    c.close()
                except Exception:
                    pass
    return "-"


def structural_check(path, kind):
    with open(path, "rb") as f:
        head = f.read(4096)
    if kind == "squashfs":
        return ("OK" if head[:4] in (b"hsqs", b"sqsh") else "BAD") + f" (magic={head[:4]!r})"
    if kind == "ext4":
        magic = int.from_bytes(head[1080:1082], "little")
        return ("OK" if magic == 0xEF53 else "BAD") + f" (superblock magic=0x{magic:04x})"
    return "?"


def main():
    os.makedirs(DEST, exist_ok=True)
    results = []
    for name, dev, expect in JOBS:
        part = os.path.join(DEST, name + ".part")
        final = os.path.join(DEST, name)
        print(f"\n{'='*64}\n[*] {name}   {expect/MiB:.0f} MiB   <- {dev}\n{'='*64}", flush=True)
        got = fetch_resumable(part, dev, expect)
        if got != expect:
            print(f"    [!] 大小不足 {got} != {expect}")
            results.append((name, got, "-", "-", "SIZE", False))
            continue
        os.replace(part, final)
        local = md5_file(final)
        kind = "squashfs" if name.endswith("squashfs") else "ext4"
        sc = structural_check(final, kind)
        print(f"    本地 md5 = {local}")
        print(f"    结构自检 = {sc}")
        dev_md5 = remote_md5(dev)
        print(f"    设备 md5 = {dev_md5}    {'MATCH' if dev_md5 == local else 'DIFF' if dev_md5 != '-' else '未取到'}")
        results.append((name, got, local, dev_md5, sc, dev_md5 == local))

    print(f"\n{'='*64}\n汇总\n{'='*64}")
    for r in results:
        print(f"  {r[0]:22s} {r[1]:>11d} B  md5={r[2]}  dev={r[3]}  {r[4]}  {'OK' if r[5] else 'CHECK'}")
    with open(os.path.join(DEST, "MANIFEST.txt"), "w", encoding="utf-8") as f:
        f.write(f"# A527 board 5241 backup  host={HOST}  {time.strftime('%Y-%m-%d %H:%M:%S')}\n\n")
        f.write("e9f9da2015e9b19463cd66be80d491d0     4194304  stock/raw_first4m.bin\n")
        f.write("828c00b03fe8c9145b356d479a33178f    33554432  stock/p1_bootresource.img\n")
        f.write("31ed3b9d708a17cfc15fc760b43d7e9e    16777216  stock/p2_env.img\n")
        f.write("7df34d4a8efb77e6d2a232f3c2c0d4fc   100663296  stock/p3_boot.img\n")
        f.write("8d0eee61954896ca79ca23ee2adcc7b9    33554432  backup/gap_4m_36m.bin\n")
        for r in results:
            f.write(f"{r[2]}  {r[1]:>11d}  backup/{r[0]}\n")
    print("清单已写入 MANIFEST.txt")
    return 0


if __name__ == "__main__":
    sys.exit(main())
