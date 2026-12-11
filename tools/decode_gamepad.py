#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""取 adc_gamepad 的 KEY capability 位图并本地精确解码出所有键码；查出厂默认 es_input.cfg。"""
import sys
import boot_forensics as bf

# Linux keycode -> 名称（只列掌机相关，便于识别）
NAMES = {
    1:"ESC",2:"1",3:"2",14:"BACKSPACE",15:"TAB",28:"ENTER",57:"SPACE",
    103:"UP",108:"DOWN",105:"LEFT",106:"RIGHT",
    304:"BTN_SOUTH(a)",305:"BTN_EAST(b)",306:"BTN_NORTH(x)",307:"BTN_WEST(y)",
    308:"TL(L1)",309:"TR(R1)",310:"TL2(L2)",311:"TR2(R2)",
    312:"L2?",313:"R2?",314:"SELECT",315:"START",316:"MODE",317:"THUMBL",318:"THUMBR",
    330:"THUMB?_3",331:"THUMB?_4",
}

GET_CMD = (
    "echo '== name =='; cat /sys/class/input/input6/name 2>/dev/null; "
    "echo '== KEY cap =='; cat /sys/class/input/input6/capabilities/key 2>/dev/null; "
    "echo '== ABS cap =='; cat /sys/class/input/input6/capabilities/abs 2>/dev/null; "
    "echo '== find default es_input.cfg =='; find /usr /opt /etc /boot -name 'es_input.cfg*' 2>/dev/null; "
    "echo '== evtest? =='; which evtest 2>/dev/null || echo none; "
    "echo '== handheld map files =='; find /usr/share/emulationstation -iname '*gamepad*' -o -iname '*handheld*' 2>/dev/null | head"
)


def decode_key_bitmap(hexstr):
    hexstr = hexstr.strip().replace("\n", "")
    # 内核 /sys capabilities/key 输出为「高位词在前、低位词(last token)为 word0」的空格分隔 64 位词。
    # 例: "6fdb000000000000 0 0 0 0" → token[0]=word4(bits256-319)，token[4]=word0(bits0-63)。
    # 因此必须反转词序再解，否则会把 word4 误当 word0。
    words = hexstr.split()[::-1]
    codes = set()
    for wi, w in enumerate(words):
        val = int(w, 16)
        for b in range(64):
            if val & (1 << b):
                codes.add(wi * 64 + b)
    return sorted(codes)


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
    print("[*] 扫描网段: %s" % ", ".join(sorted(subnets)))
    found = []
    for b in sorted(subnets):
        bf.local_ip = b + ".1"
        found += bf.discover(b)
    ssh_ok = sorted({ip for ip, o in found if o.get(22)})
    web_ok = sorted({ip for ip, o in found if o.get(8080)})
    if not ssh_ok:
        print("[!] 未发现在线 SSH 掌机。")
        if web_ok:
            print("    [提示] 发现 8080 开的设备 %s（Batocera 在线但未启 DropBear）→ 请在掌机 Ports 菜单启动 DropBear。" % ", ".join(web_ok))
        return 2
    target = ssh_ok[0]
    client = None
    for pw in bf.CANDIDATES:
        c = bf.try_login(target, pw)
        if c: client = c; break
    if not client:
        print("[!] 认证失败。"); return 2
    print("[+] 已连接 %s" % target)

    o, e = bf.run(client, GET_CMD, timeout=25)
    print(o.strip())
    client.close()

    # 从输出里抽出 KEY cap 并解码
    for line in o.splitlines():
        if line.startswith("== KEY cap =="):
            nxt = o.split("== KEY cap ==", 1)[1].split("== ABS", 1)[0].strip()
            codes = decode_key_bitmap(nxt)
            print("\n=== 解码后的键码（input6 支持）===")
            for code in codes:
                print("  code %3d -> %s" % (code, NAMES.get(code, "?")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
