#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
厂商引导链取证：确认 boot0 -> U-Boot -> (extlinux/boot.scr) -> kernel+DTB 的真实结构。

用法:
    python collect_bootchain.py [IP] [密码]

默认 IP 192.168.0.26，密码依次尝试 空/emuelec 等候选。
前置：掌机拔掉 TF 卡、正常开机、连上 Wi-Fi。
"""
import sys

import paramiko

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.0.26"
USER = "root"
PWDS = [sys.argv[2]] if len(sys.argv) > 2 else ["emuelec", "", "linux", "root", "batocera"]

SECTIONS = [
    ("uname / os", "uname -a; echo; cat /etc/os-release 2>/dev/null | head -8"),
    ("cmdline", "cat /proc/cmdline"),
    ("model / compatible", "cat /proc/device-tree/model 2>/dev/null; echo; "
                           "tr '\\0' ' ' < /proc/device-tree/compatible 2>/dev/null; echo"),
    ("memory", "head -3 /proc/meminfo; echo; dmesg 2>/dev/null | grep -i -E 'memory:|dram|ddr|bank' | head -12"),
    ("partitions", "cat /proc/partitions; echo; lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINT 2>/dev/null"),
    ("mounts", "df -h 2>/dev/null | head -15"),
    ("boot files", "ls -la /boot 2>/dev/null | head -30"),
    ("boot scripts", "for d in /boot /boot/extlinux /userdata/boot /flash; do "
                     " echo \"## $d\"; ls -la $d 2>/dev/null | head -20; done"),
    ("find boot cfg", "find /boot /userdata /flash -maxdepth 3 \\( -name 'extlinux.conf' "
                      "-o -name 'boot.scr*' -o -name 'uEnv.txt' -o -name '*.dtb' -o -name 'Image' "
                      "-o -name 'zImage' -o -name 'kernel*.img' \\) 2>/dev/null | head -40"),
    ("dtb in use", "ls -la /sys/firmware/fdt 2>/dev/null; "
                   "cat /sys/firmware/devicetree/base/model 2>/dev/null; echo"),
    ("userdata", "ls -la /userdata 2>/dev/null | head -15; echo; ls -la /userdata/system 2>/dev/null | head -15"),
    ("dmesg head", "dmesg 2>/dev/null | head -60"),
]


def connect():
    for pw in PWDS:
        label = "(空密码)" if pw == "" else pw
        c = paramiko.SSHClient()
        c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        try:
            c.connect(HOST, port=22, username=USER, password=pw, timeout=8,
                      banner_timeout=8, auth_timeout=8,
                      look_for_keys=False, allow_agent=False)
            print(f"[+] 登录成功  密码={label}")
            return c
        except paramiko.AuthenticationException:
            print(f"    - 密码 {label} 不对")
            continue
        except Exception as e:
            print(f"[!] 连接失败: {type(e).__name__}: {e}")
            return None
    return None


def main():
    print(f"[*] 连接 {USER}@{HOST}:22 ...")
    c = connect()
    if not c:
        print("[!] 无法登录。确认：拔卡开机 / 已连 Wi-Fi / custom.sh 已拉起 dropbear")
        return 1

    for title, cmd in SECTIONS:
        print(f"\n{'=' * 60}\n== {title}\n{'=' * 60}")
        try:
            _, out, err = c.exec_command(cmd, timeout=25)
            txt = out.read().decode("latin1", "replace").strip()
            e = err.read().decode("latin1", "replace").strip()
            print(txt if txt else "(空)")
            if e:
                print(f"[stderr] {e[:300]}")
        except Exception as ex:
            print(f"(执行失败 {type(ex).__name__}: {ex})")

    c.close()
    print("\n[+] 采集完成")
    return 0


if __name__ == "__main__":
    sys.exit(main())
