#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""拉取在线设备的 EmulationStation 输入配置 es_input.cfg + 手柄 evdev 信息，定位 A/B 映射。"""
import sys
import boot_forensics as bf

OUT = r"F:/dropbear-ssh/batocera-fix/es_input_dump_%s.txt" % (
    __import__("datetime").datetime.now().strftime("%Y%m%d_%H%M%S"))

CMDS = [
    ("find_esinput", "for p in /userdata/system/configs/emulationstation/es_input.cfg "
                     "/userdata/.emulationstation/es_input.cfg "
                     "/storage/.emulationstation/es_input.cfg "
                     "/storage/.config/emulationstation/es_input.cfg; do "
                     "[ -f \"$p\" ] && echo \"FOUND: $p\"; done; echo '---'; "
                     "ls -la /userdata/system/configs/emulationstation/ 2>/dev/null | head"),
    ("es_input",     "for p in /userdata/system/configs/emulationstation/es_input.cfg "
                     "/storage/.emulationstation/es_input.cfg; do "
                     "[ -f \"$p\" ] && echo \"===== $p =====\" && cat \"$p\"; done"),
    ("input_devices","cat /proc/bus/input/devices 2>/dev/null | head -120"),
    ("batocera_conf","grep -iE 'controller|a/b|a_b|swap|button|face' /userdata/system/batocera.conf 2>/dev/null | head -30; "
                     "echo '--- es settings ---'; batocera-settings-get system.Controllers.configversion 2>/dev/null"),
]


def main():
    local_ip, base = bf.local_subnet(); bf.local_ip = local_ip
    found = bf.discover(base)
    ssh_ok = [ip for ip, o in found if o.get(22)]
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
        o, e = bf.run(client, cmd, timeout=25)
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
