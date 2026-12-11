#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从在线 Batocera 设备拉取「系统设置→高级设置→服务」菜单的真实定义与当前状态。"""
import sys, re, datetime
import boot_forensics as bf

OUT = r"F:/dropbear-ssh/batocera-fix/services_menu_%s.txt" % (
    datetime.datetime.now().strftime("%Y%m%d_%H%M%S"))

CMDS = [
    ("es_features", "echo '== size =='; wc -l /usr/share/emulationstation/es_features.cfg 2>/dev/null; "
                    "echo '== service/name/help/enabled lines =='; "
                    "grep -niE 'system\\.[a-z0-9.-]*\\.enabled|<name>|<help>|service|webmanager|virtual|pad-to-keyboard|cloud|samba|netplay|bluetooth|filemanager|scraper|syncthing' "
                    "/usr/share/emulationstation/es_features.cfg 2>/dev/null | head -160"),
    ("initd",       "ls /etc/init.d/ 2>/dev/null | grep -iE 'ssh|dropbear|samba|web|gamepad|pad|cloud|vpn|bt|bluetooth|filemanager|scraper|network|avahi|transmission' "),
    ("settings",    "for k in system.ssh.enabled system.samba.enabled system.webmanager.enabled "
                    "system.virtual-gamepad.enabled system.pad-to-keyboard.enabled system.cloud.sync.enabled "
                    "system.bluetooth.enabled system.filemanager.enabled; do "
                    "printf '%s=' \"$k\"; batocera-settings-get \"$k\" 2>/dev/null || echo '?'; done"),
    ("es_binary",   "F=$(readlink -f /usr/bin/emulationstation 2>/dev/null); echo \"bin=$F\"; "
                    "grep -aoiE 'cloud|sync|virtual|web manager|file manager|netplay' \"$F\" 2>/dev/null | sort -u | head -40; "
                    "echo '== init.d samba/sync/web =='; ls /etc/init.d 2>/dev/null | grep -iE 'samba|sync|cloud|web|smb|ssh|dropbear|bluetooth'; "
                    "echo '== settings keys (sync/web/vpad) =='; for k in system.cloud.sync.enabled system.webmanager.enabled system.virtual-gamepad.enabled system.pad-to-keyboard.enabled system.bluetooth.enabled system.samba.enabled system.ssh.enabled; do printf '%s=' \"$k\"; batocera-settings-get \"$k\" 2>/dev/null || echo '?'; done"),
]


def main():
    local_ip, base = bf.local_subnet()
    bf.local_ip = local_ip
    found = bf.discover(base)
    ssh_ok = [ip for ip, o in found if o.get(22)]
    if not ssh_ok:
        print("[!] 未发现在线 SSH 掌机。"); return 2
    target = ssh_ok[0]
    client = None
    for pw in bf.CANDIDATES:
        c = bf.try_login(target, pw)
        if c:
            client = c; break
    if not client:
        print("[!] 认证失败。"); return 2
    print("[+] 已连接 %s" % target)

    results = {}
    for name, cmd in CMDS:
        o, e = bf.run(client, cmd, timeout=20)
        results[name] = o
        print("\n===== %s =====\n%s" % (name, o.strip()[:3000]))
        if e.strip():
            print("[stderr] %s" % e.strip()[:500])
    client.close()

    with open(OUT, "w", encoding="utf-8") as f:
        for name, cmd in CMDS:
            f.write("===== %s =====\n%s\n\n" % (name, results.get(name, "")))
    print("\n[+] 已落盘: %s" % OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
