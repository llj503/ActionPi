#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""只读：抓全量出厂 es_input.cfg + 设备 python3 可用性 + evdev 设备名，确认 a/b 绑定与匹配关系。"""
import sys, re, subprocess
import boot_forensics as bf

OUT = r"F:/dropbear-ssh/batocera-fix/es_input_full_%s.txt" % (
    __import__("datetime").datetime.now().strftime("%Y%m%d_%H%M%S"))

CMDS = [
    ("full_default", "echo '===== /usr/share/emulationstation/es_input.cfg ====='; "
                     "cat /usr/share/emulationstation/es_input.cfg 2>/dev/null"),
    ("python3",      "which python3 python 2>/dev/null; echo '---'; python3 --version 2>/dev/null; python --version 2>/dev/null"),
    ("by_id",        "ls -la /dev/input/by-id/ 2>/dev/null; echo '--- event6 name ---'; cat /sys/class/input/input6/name 2>/dev/null"),
    ("user_es",      "cat /userdata/system/configs/emulationstation/es_input.cfg 2>/dev/null || echo '<<user es_input.cfg 不存在>>'"),
]


def main():
    subnets = set()
    try:
        out = subprocess.run(["ip", "addr", "show"], capture_output=True, text=True, timeout=8).stdout
        for m in re.findall(r"inet (\d+\.\d+\.\d+\.\d+)/(\d+)", out):
            ip = m[0]
            if ip.startswith("127.") or ip.startswith("169.254"):
                continue
            subnets.add(".".join(ip.split(".")[:3]))
    except Exception:
        _, b = bf.local_subnet(); subnets.add(b)
    found = []
    for b in sorted(subnets):
        bf.local_ip = b + ".1"
        found += bf.discover(b)
    ssh_ok = sorted({ip for ip, o in found if o.get(22)})
    if not ssh_ok:
        print("[!] 未发现在线 SSH 掌机。"); return 2
    target = ssh_ok[0]
    client = None
    for pw in bf.CANDIDATES:
        c = bf.try_login(target, pw)
        if c: client = c; break
    if not client:
        print("[!] 认证失败。"); return 2
    print("[+] 已连接 %s" % target)

    results = {}
    for name, cmd in CMDS:
        try:
            o, e = bf.run(client, cmd, timeout=25)
        except Exception as ex:
            o, e = "", "EXC:%s" % ex
        results[name] = o
        print("\n===== %s =====\n%s" % (name, o.strip()[:8000]))
    client.close()

    with open(OUT, "w", encoding="utf-8") as f:
        for name, cmd in CMDS:
            f.write("===== %s =====\n%s\n\n" % (name, results.get(name, "")))
    print("\n[+] 已落盘: %s" % OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
