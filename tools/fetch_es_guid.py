#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""定位本机 adc_gamepad 的真实 ES GUID：查 ES/Batocera 日志里 joystick 枚举打印的 GUID。"""
import sys, re, subprocess
import boot_forensics as bf

OUT = r"F:/dropbear-ssh/batocera-fix/es_guid_probe_%s.txt" % (
    __import__("datetime").datetime.now().strftime("%Y%m%d_%H%M%S"))

CMDS = [
    ("logs_dir", "echo '== logs dir =='; ls -la /userdata/system/logs/ 2>/dev/null; "
                 "ls -la /var/log/ 2>/dev/null | head; "
                 "ls -la /tmp/*.log 2>/dev/null"),
    ("grep_guid", "echo '== grep GUID/joystick in logs =='; "
                  "grep -riaE 'GUID|joystick|adc_gamepad|Added joystick|Adding joystick' "
                  "/userdata/system/logs/ /var/log/ 2>/dev/null | head -40"),
    ("es_running_cfg", "echo '== es 当前运行参数/环境 =='; "
                       "ps aux 2>/dev/null | grep -iE 'emulationstation|batocera' | grep -v grep | head"),
    ("evdev_id", "echo '== /dev/input/by-id =='; ls -la /dev/input/by-id/ 2>/dev/null; "
                 "echo '== by-path =='; ls -la /dev/input/by-path/ 2>/dev/null"),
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
