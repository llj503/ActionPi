#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""第二轮取证：/boot 布局、U-Boot env、boot 分区、真实 DTB、板级节点。"""
import base64
import gzip
import io
import sys

import paramiko

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.0.26"
USER = "root"
PWD = sys.argv[2] if len(sys.argv) > 2 else "emuelec"
OUT_DTB = r"F:\dropbear-ssh\batocera-fix\a527-port\stock\vendor_board.dtb"

CMDS = [
    ("boot tree", "ls -laR /boot/boot 2>/dev/null | head -60"),
    ("batocera-boot.conf", "cat /boot/batocera-boot.conf 2>/dev/null | head -80"),
    ("preinstall/postshare", "ls -la /boot/preinstall 2>/dev/null; echo '--- postshare.sh ---'; "
                             "head -60 /boot/postshare.sh 2>/dev/null"),
    ("uboot env (p2)", "dd if=/dev/mmcblk0p2 bs=4096 count=64 2>/dev/null | strings -n 4 | head -70"),
    ("p3 boot head", "dd if=/dev/mmcblk0p3 bs=4096 count=16 2>/dev/null | strings -n 6 | head -40"),
    ("p1 boot-resource", "ls -la /media/Volumn 2>/dev/null | head -30"),
    ("dt top nodes", "ls /proc/device-tree | head -60"),
    ("dt dram/memory", "for n in dram memory reserved-memory; do echo \"## $n\"; "
                       "ls /proc/device-tree/$n 2>/dev/null | head -20; done"),
    ("dmesg filtered", "dmesg 2>/dev/null | grep -iE 'sunxi|panel|dsi|lcd|disp|drm|mmc0|nand|emmc' | head -50"),
    ("input/touch", "ls /proc/device-tree/soc*/ 2>/dev/null | head -5; "
                    "cat /proc/bus/input/devices 2>/dev/null | head -40"),
]


def main():
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    c.connect(HOST, port=22, username=USER, password=PWD, timeout=8,
              banner_timeout=8, auth_timeout=8, look_for_keys=False, allow_agent=False)
    print(f"[+] 已连接 {HOST}")

    for title, cmd in CMDS:
        print(f"\n{'=' * 62}\n== {title}\n{'=' * 62}")
        try:
            _, out, err = c.exec_command(cmd, timeout=40)
            t = out.read().decode("utf-8", "replace").strip()
            print(t if t else "(空)")
        except Exception as e:
            print(f"(失败 {type(e).__name__}: {e})")

    # ---- 取真实 DTB（gzip+base64 传输）----
    print(f"\n{'=' * 62}\n== fetch /sys/firmware/fdt\n{'=' * 62}")
    try:
        _, out, err = c.exec_command("gzip -c /sys/firmware/fdt | base64 -w0", timeout=60)
        b64 = out.read().decode("ascii", "replace").strip()
        raw = gzip.decompress(base64.b64decode(b64))
        with open(OUT_DTB, "wb") as f:
            f.write(raw)
        print(f"[+] DTB 已保存 {OUT_DTB}  {len(raw)} 字节  (base64 {len(b64)} 字符)")
    except Exception as e:
        print(f"[!] DTB 获取失败: {type(e).__name__}: {e}")

    c.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
