#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""取设备出厂默认 es_input.cfg（/usr/share 那份 ES 当前在用的），看清 A/B 原厂绑定。"""
import sys
import boot_forensics as bf

OUT = r"F:/dropbear-ssh/batocera-fix/es_input_default_%s.txt" % (
    __import__("datetime").datetime.now().strftime("%Y%m%d_%H%M%S"))

CMDS = [
    ("default_esinput", "echo '===== /usr/share/emulationstation/es_input.cfg ====='; "
                        "cat /usr/share/emulationstation/es_input.cfg 2>/dev/null"),
    ("user_esinput",    "echo '===== /userdata/system/configs/emulationstation/es_input.cfg ====='; "
                        "cat /userdata/system/configs/emulationstation/es_input.cfg 2>/dev/null || echo '<<不存在>>'"),
    ("es_input_dir",    "echo '===== ls user es dir ====='; "
                        "ls -la /userdata/system/configs/emulationstation/ 2>/dev/null || echo '<<目录不存在>>'"),
    ("evdev_a_b",       "echo '===== evtest 抓 A/B (5s, 按 A 再按 B) ====='; "
                        "timeout 5 evtest --query /dev/input/event6 EV_KEY 304 2>/dev/null; "
                        "echo 'code304 done'; "
                        "timeout 5 evtest --query /dev/input/event6 EV_KEY 305 2>/dev/null; "
                        "echo 'code305 done'"),
]


def main():
    import subprocess, re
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
        o, e = bf.run(client, cmd, timeout=30)
        results[name] = o
        print("\n===== %s =====\n%s" % (name, o.strip()[:6000]))
    client.close()

    with open(OUT, "w", encoding="utf-8") as f:
        for name, cmd in CMDS:
            f.write("===== %s =====\n%s\n\n" % (name, results.get(name, "")))
    print("\n[+] 已落盘: %s" % OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
