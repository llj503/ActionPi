#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""一键修复 ES 前端 A/B 反键（v2：单条远端 python 命令，规避大文件写入的连接重置）。
证据：ES 启动环境变量 SDL_GAMECONTROLLERCONFIG=19000000330100008811000000000000,adc_gamepad,a:b0,b:b1
      + INPUT_BTN_A=0/INPUT_BTN_B=1，且硬件物理 A=SDL按钮1、物理 B=SDL按钮0。
因此出厂 es_input.cfg 中 adc_gamepad 块(a->id0,b->id1)未考虑硬件反序，导致 ES 里 A=返回/B=确认。
修复：把 adc_gamepad 块 a/b 的 id 交换(a->id1,b->id0)，写入用户级 es_input.cfg（同 GUID 覆盖系统块）。
"""
import sys, re, base64, subprocess
import boot_forensics as bf

USER_PATH = "/userdata/system/configs/emulationstation/es_input.cfg"
DEFAULT_PATH = "/usr/share/emulationstation/es_input.cfg"
GUID = "19000000330100008811000000000000"
REPORT = r"F:/dropbear-ssh/batocera-fix/ab_fix_report_%s.txt" % (
    __import__("datetime").datetime.now().strftime("%Y%m%d_%H%M%S"))

# 设备上就地执行的 python 脚本（读默认 -> 交换所有 adc_gamepad 块的 a/b -> 写用户级 -> 回读校验）
R_SCRIPT = r'''
import re, os, sys
P = "/usr/share/emulationstation/es_input.cfg"
U = "/userdata/system/configs/emulationstation/es_input.cfg"
try:
    s = open(P).read()
except Exception as e:
    print("READ_FAIL:" + str(e)); sys.exit(1)
blocks = re.findall(r"<inputConfig\b.*?</inputConfig>", s, re.S)
new_blocks = []
for b in blocks:
    if 'deviceName="adc_gamepad"' in b:
        lines = b.split("\n")
        ai = bi = None
        aid = bid = None
        for i, l in enumerate(lines):
            if 'name="a"' in l and "id=" in l:
                m = re.search(r'id="(\d+)"', l)
                if m: ai, aid = i, int(m.group(1))
            if 'name="b"' in l and "id=" in l:
                m = re.search(r'id="(\d+)"', l)
                if m: bi, bid = i, int(m.group(1))
        if ai is not None and bi is not None and aid != bid:
            lines[ai] = lines[ai].replace('id="%d"' % aid, 'id="%d"' % bid)
            lines[bi] = lines[bi].replace('id="%d"' % bid, 'id="%d"' % aid)
            b = "\n".join(lines)
    new_blocks.append(b)
ns = s
for ob, nb in zip(blocks, new_blocks):
    ns = ns.replace(ob, nb, 1)
os.makedirs(os.path.dirname(U), exist_ok=True)
open(U, "w").write(ns)
print("SWAPPED_OK")
vc = open(U).read()
for blk in re.findall(r"<inputConfig\b.*?</inputConfig>", vc, re.S):
    if 'deviceName="adc_gamepad"' in blk:
        for ln in blk.split("\n"):
            if 'name="a"' in ln or 'name="b"' in ln:
                print("  " + ln.strip())
'''


def run_once(target, pw):
    c = bf.try_login(target, pw)
    if not c:
        return None
    b64 = base64.b64encode(R_SCRIPT.encode("utf-8")).decode("ascii")
    cmd = "echo '%s' | base64 -d | python3 -" % b64
    try:
        o, e = bf.run(c, cmd, timeout=40)
    except Exception as ex:
        print("[!] 远端执行异常: %s" % ex); c.close(); return False
    print("[远端输出]\n%s" % o.strip())
    if "SWAPPED_OK" not in o:
        print("[!] 交换未成功（无 SWAPPED_OK）。stderr=%s" % e[:300]); c.close(); return False
    # 重启使 ES 重载
    print("[*] 重启设备加载新映射……")
    try:
        bf.run(c, "reboot", timeout=8)
    except Exception:
        pass
    c.close()
    return True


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
    print("[+] 已连接 %s" % target)

    ok = False
    for pw in bf.CANDIDATES:
        r = run_once(target, pw)
        if r is True:
            ok = True
            break
        if r is None:
            # 该密码不对，换下一个
            continue
        # r is False: 执行失败，重连用下个密码再试一次
        for pw2 in bf.CANDIDATES:
            c2 = bf.try_login(target, pw2)
            if c2:
                b642 = base64.b64encode(R_SCRIPT.encode("utf-8")).decode("ascii")
                try:
                    o2, e2 = bf.run(c2, "echo '%s' | base64 -d | python3 -" % b642, timeout=40)
                    print("[重试远端输出]\n%s" % o2.strip())
                    if "SWAPPED_OK" in o2:
                        try: bf.run(c2, "reboot", timeout=8)
                        except Exception: pass
                        c2.close(); ok = True
                except Exception as ex2:
                    print("[!] 重试异常: %s" % ex2)
                c2.close()
                break
        if ok:
            break

    with open(REPORT, "w", encoding="utf-8") as f:
        f.write("target=%s ok=%s guid=%s\n" % (target, ok, GUID))
        f.write("R_SCRIPT:\n%s\n" % R_SCRIPT)
    print("[+] 报告: %s" % REPORT)
    if ok:
        print("[+] 修复已部署并重启。重启后 ES 前端：物理 A=确认 / 物理 B=返回，对齐 RetroArch。")
    else:
        print("[!] 本次未成功，设备可能连接抖动，请确认在线后重试。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
