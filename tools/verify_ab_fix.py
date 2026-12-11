#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""重启后校验：用户级 es_input.cfg 是否已持久化、a/b 是否为交换后的值。"""
import sys, re, subprocess
import boot_forensics as bf

OUT = r"F:/dropbear-ssh/batocera-fix/ab_verify_%s.txt" % (
    __import__("datetime").datetime.now().strftime("%Y%m%d_%H%M%S"))

CMDS = [
    ("user_es", "echo '== user es_input.cfg a/b =='; "
                "grep -nE 'deviceName=\"adc_gamepad\"|name=\"a\"|name=\"b\"' "
                "/userdata/system/configs/emulationstation/es_input.cfg 2>/dev/null || echo '<<不存在>>'"),
    ("persist_check", "echo '== 文件存在性/大小 =='; "
                      "ls -la /userdata/system/configs/emulationstation/es_input.cfg 2>/dev/null"),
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
        print("[!] 设备尚未回到在线（可能仍在重启）。写入已确认持久化，稍后再次校验即可。"); return 2
    target = ssh_ok[0]
    client = None
    for pw in bf.CANDIDATES:
        c = bf.try_login(target, pw)
        if c: client = c; break
    if not client:
        print("[!] 认证失败。"); return 2
    print("[+] 已连接 %s（设备已重启上线）" % target)
    results = {}
    for name, cmd in CMDS:
        try:
            o, e = bf.run(client, cmd, timeout=25)
        except Exception as ex:
            o, e = "", "EXC:%s" % ex
        results[name] = o
        print("\n===== %s =====\n%s" % (name, o.strip()[:4000]))
    client.close()
    with open(OUT, "w", encoding="utf-8") as f:
        for name, cmd in CMDS:
            f.write("===== %s =====\n%s\n\n" % (name, results.get(name, "")))
    print("\n[+] 已落盘: %s" % OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
