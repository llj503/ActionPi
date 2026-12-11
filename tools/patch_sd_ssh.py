#!/usr/bin/env python3
"""
一键给 Batocera 掌机 TF 卡开启 SSH（并设 root 密码）。
适用：本机已把掌机 TF 卡的 boot 分区挂为某个盘符（FAT32）。
用法：
  python patch_sd_ssh.py                      # 扫描所有盘符，找到 batocera-boot.conf 后应用（带备份）
  python patch_sd_ssh.py --drive E:            # 指定盘符
  python patch_sd_ssh.py --password Linux      # 指定 root 密码（默认 Linux）
  python patch_sd_ssh.py --dry-run             # 只预览改动，不写盘
  python patch_sd_ssh.py --apply               # 强制写盘（默认就是写，这里仅显式）

行为：
  - 自动去重：若文件里已有 system.ssh.enabled= / system.security.passwd= （含被 # 注释的行），
    先整行删除，再在末尾追加干净的一行，避免重复/冲突。
  - 写盘前自动备份为 batocera-boot.conf.bak.<时间戳>
  - 保留原文件换行风格（LF / CRLF 自适应）
"""
import os, sys, re, glob, datetime, shutil

CONF_NAME = "batocera-boot.conf"
SSH_KEY = "system.ssh.enabled"
PW_KEY = "system.security.passwd"
DEFAULT_PW = "Linux"

def find_conf(drive=None):
    if drive:
        for cand in (f"{drive}", f"{drive}\\", f"{drive}:"):
            p = os.path.join(cand, CONF_NAME) if not cand.endswith("\\") else os.path.join(cand, CONF_NAME)
            if os.path.isfile(p):
                return p
        # 也试着在盘根直接拼
        p = f"{drive}:\\{CONF_NAME}" if not drive.endswith(":") else f"{drive}\\{CONF_NAME}"
        return p if os.path.isfile(p) else None
    # 扫描 A:..Z:
    found = []
    for d in "ABCDEFGHIJKLMNOPQRSTUVWXYZ":
        p = f"{d}:\\{CONF_NAME}"
        try:
            if os.path.isfile(p):
                found.append(p)
        except Exception:
            pass
    return found[0] if found else None

def detect_newline(text):
    if "\r\n" in text: return "\r\n"
    if "\r" in text: return "\r"
    return "\n"

def patch_text(text, password):
    nl = detect_newline(text)
    lines = text.splitlines()
    kept = [ln for ln in lines if not re.match(rf"^\s*#*\s*{re.escape(SSH_KEY)}\s*=", ln)
                                and not re.match(rf"^\s*#*\s*{re.escape(PW_KEY)}\s*=", ln)]
    body = "\n".join(kept)
    # 结尾补两行（确保文件末尾有换行）
    additions = f"{SSH_KEY}=1{nl}{PW_KEY}={password}"
    if body.strip() == "":
        new_text = additions + nl
    else:
        new_text = body + nl + additions + nl
    return new_text, nl

def main():
    args = sys.argv[1:]
    drive = None; password = DEFAULT_PW; dry = False; apply = True
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--drive":
            drive = args[i+1]; i += 2
        elif a.startswith("--drive="):
            drive = a.split("=",1)[1]; i += 1
        elif a == "--password":
            password = args[i+1]; i += 2
        elif a.startswith("--password="):
            password = a.split("=",1)[1]; i += 1
        elif a == "--dry-run":
            dry = True; apply = False; i += 1
        elif a == "--apply":
            apply = True; i += 1
        else:
            print(f"[!] 未知参数: {a}"); sys.exit(2)
    conf = find_conf(drive)
    if not conf or not os.path.isfile(conf):
        print(f"[!] 没找到 {CONF_NAME}。")
        if not drive:
            print("    已扫描 A:..Z: 盘根均未发现。请确认 TF 卡 boot 分区已挂载，或用 --drive E: 指定。")
        else:
            print(f"    指定盘符 {drive} 下没有该文件，确认盘符是否正确。")
        sys.exit(1)
    print(f"[+] 找到配置: {conf}")
    with open(conf, "r", encoding="utf-8", errors="replace") as f:
        text = f.read()
    new_text, nl = patch_text(text, password)
    print("\n--- 将要写入的内容（新增/保留的两行） ---")
    print(f"    {SSH_KEY}=1")
    print(f"    {PW_KEY}={password}")
    if dry:
        print("\n[DRY-RUN] 未写盘。用不带 --dry-run 的命令实际应用。")
        # 也展示被删除的冲突行（如果有）
        removed = [ln for ln in text.splitlines()
                   if re.match(rf"^\s*#*\s*{re.escape(SSH_KEY)}\s*=", ln)
                   or re.match(rf"^\s*#*\s*{re.escape(PW_KEY)}\s*=", ln)]
        if removed:
            print("    将被移除的旧行：")
            for r in removed: print("      - " + r.strip())
        sys.exit(0)
    # 备份
    ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    bak = conf + f".bak.{ts}"
    shutil.copy2(conf, bak)
    print(f"[+] 已备份原文件 -> {bak}")
    with open(conf, "w", encoding="utf-8", newline="") as f:
        f.write(new_text)
    print("[+] 已写入。安全弹出 TF 卡，插回掌机开机即可；开机联网后：")
    print(f"    python connect_handheld.py 192.168.0.26 {password} root")

if __name__ == "__main__":
    main()
