#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
读取 dropbear 端口在设备上运行时导出的 /etc/shadow 快照（check_shadow），
提取 root 行并尝试离线爆破 sha512crypt 密码哈希。

用法:
  python crack_check_shadow.py [shadow文件路径]

默认路径: G:/roms/ports/check_shadow
（即 dropbear 端口启动后写回 SD 卡的 /storage/roms/ports/check_shadow）

说明:
  - 端口以 `dropbear -a` 启动，-a 允许【空密码】登录（前提是 root 的 shadow 密码字段为空）。
  - 若 root 行密码字段为 `!` / `*` / 空，说明账户被锁或无密码，优先用【空密码】试 SSH。
  - 若 root 行为正常 $6$ 哈希，则用本脚本内置弱口令表爆破；爆破不出则只能靠已知凭据或改镜像。
"""
import sys
import os
from passlib.hash import sha512_crypt

DEFAULT_PATH = "G:/roms/ports/check_shadow"

# 掌机 / 嵌入式固件常见弱口令
WORDLIST = [
    "", "root", "admin", "user", "toor", "guest",
    "123456", "1234", "12345", "12345678", "123456789", "0000", "000000", "1111", "111111",
    "password", "passwd", "Password1", "1234pass",
    "batocera", "Batocera", "batocera2", "emuelec", "EmuELEC", "EMUELEC",
    "rocknix", "ROCKNIX", "jelos", "JELOS", "arkos", "ArkOS", "ark", "ARK",
    "linux", "Linux", "retro", "retroarch",
    "rg351", "rg552", "rg503", "rg35xx", "anbernic", "ANBERNIC",
    "handheld", "351", "353", "552", "503", "2023", "2024",
    "letmein", "welcome", "changeme", "default", "root1234", "admin1234",
    "00000000", "123123", "qwerty", "abc123", "iloveyou",
]


def parse_shadow(path):
    rows = {}
    with open(path, "r", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split(":")
            if len(parts) < 2:
                continue
            rows[parts[0]] = parts[1]
    return rows


def analyze(user, pw_field):
    print(f"\n[+] 账户: {user}")
    if pw_field in ("", "!", "*", "x") or pw_field is None:
        print(f"    密码字段 = {pw_field!r}  → 账户被锁/无密码")
        print("    结论: 端口用 `dropbear -a`，可直接以【空密码】SSH 登录 (user=root, 密码直接回车)。")
        return
    if not pw_field.startswith("$6$"):
        print(f"    非 sha512crypt 哈希 ({pw_field[:8]}...)，本脚本仅支持 $6$ 爆破。")
        return
    print(f"    sha512crypt 哈希: {pw_field[:40]}...")
    print("    开始弱口令爆破 ...")
    for w in WORDLIST:
        try:
            if sha512_crypt.verify(w, pw_field):
                print(f"    ✅ 命中密码: {w!r}")
                return
        except Exception:
            pass
    print("    ❌ 内置弱口令表未命中。请尝试【空密码】登录；若不行则需已知凭据或改镜像。")


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_PATH
    if not os.path.exists(path):
        # 也允许直接传入一个已知哈希串
        if os.path.exists(DEFAULT_PATH):
            path = DEFAULT_PATH
        else:
            print(f"找不到 shadow 文件: {path}")
            print("请先在掌机上从 Ports 菜单启动 DropBear，再把卡插回 PC 运行本脚本。")
            sys.exit(1)
    print(f"读取 shadow 快照: {path}")
    rows = parse_shadow(path)
    if "root" in rows:
        analyze("root", rows["root"])
    else:
        print("shadow 中未找到 root 账户。")
    # 额外打印所有含非空哈希的账户
    for u, h in rows.items():
        if u == "root":
            continue
        if h and h.startswith("$"):
            print(f"  (其他) {u}: {h[:30]}...")


if __name__ == "__main__":
    main()
