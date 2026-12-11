#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
掌机 SSH 连接 / 取证脚本（Batocera / ROCKNIX / EmuELEC 通用）

两种用法:
  A. 指定密码:
       python connect_handheld.py <IP> <密码> [user]
  B. 不指定密码 → 自动逐个尝试候选口令（含空密码）:
       python connect_handheld.py <IP>
       python connect_handheld.py <IP> "" root        # 仅试空密码
       python connect_handheld.py <IP> auto root      # 试候选列表

候选口令（针对本次固件的 dropbear 端口 & 常见厂商默认）:
  空密码, emuelec, linux, root, batocera, rocknix, EmuELEC, 1234, admin

前置条件（本次采用 dropbear PortMaster 端口方案，无需改 boot 分区）:
  1. 已把 dropbear 端口（roms/ports/dropbear + roms/ports_scripts/DropBear.sh）
     拷入 TF 卡 SHARE 分区。
  2. 掌机上从 Ports 菜单启动 “DropBear”（其内部以 `dropbear -a` 启动，
     -a 允许空密码登录）。
  3. 掌机已开机并连上同一 Wi-Fi（与本机同网段），IP 通常是 192.168.0.26。
  4. 端口默认监听 22。
"""
import sys, socket
import paramiko

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.0.26"
USER = sys.argv[3] if len(sys.argv) > 3 else "root"
PORT = 22

# 候选口令：空密码优先（dropbear -a），其次端口作者默认 emuelec，再厂商常见值
CANDIDATES = ["", "emuelec", "linux", "root", "batocera", "rocknix",
              "EmuELEC", "1234", "admin"]

def tcp_up(host, port=22, timeout=4):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect((host, port))
        return True
    except socket.timeout:
        return "timeout"
    except ConnectionRefusedError:
        return "refused"
    except Exception as e:
        return f"err:{type(e).__name__}"
    finally:
        s.close()

def try_login(host, user, password):
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    try:
        c.connect(host, port=PORT, username=user, password=password,
                  timeout=8, banner_timeout=8, auth_timeout=8,
                  look_for_keys=False, allow_agent=False)
        return c
    except paramiko.AuthenticationException:
        return None
    except paramiko.SSHException as e:
        raise
    except Exception as e:
        raise

def forensics(c):
    print("[+] 登录成功！开始取证 ...")
    cmds = {
        "uname": "uname -a",
        "passwd": "cat /etc/passwd",
        "shadow_root": "grep '^root:' /etc/shadow 2>/dev/null || echo 'no shadow read'",
        "dropbear": "which dropbear dbclient sshd ssh 2>/dev/null; ls /etc/init.d/ 2>/dev/null | grep -i ssh",
        "ip": "hostname -I 2>/dev/null; ip addr show 2>/dev/null | grep inet | head",
    }
    for k, cmd in cmds.items():
        try:
            _, out, err = c.exec_command(cmd, timeout=10)
            print(f"\n--- {k} ---\n{out.read().decode('latin1','replace').strip()}")
        except Exception as e:
            print(f"\n--- {k} --- (err {e})")
    c.close()

def main():
    print(f"[*] 探测 {HOST}:{PORT} ...")
    r = tcp_up(HOST)
    print(f"    TCP:{r}")
    if r is not True:
        if r == "timeout":
            print("[!] 主机无响应（离线 / IP 不符 / 未连 Wi-Fi）。")
        else:
            print("[!] 端口未开放（refused）：SSH 未启动。请先在掌机 Ports 菜单启动 DropBear。")
        return 1

    # 决定口令列表
    if len(sys.argv) > 2 and sys.argv[2] not in ("", "auto"):
        pwds = [sys.argv[2]]
    elif len(sys.argv) > 2 and sys.argv[2] == "auto":
        pwds = CANDIDATES
    elif len(sys.argv) == 2:
        pwds = CANDIDATES
    else:  # 显式传了空串 ""
        pwds = [""]

    for pw in pwds:
        label = "(空密码)" if pw == "" else pw
        print(f"[*] 尝试 {USER}@{HOST}  密码={label} ...")
        try:
            c = try_login(HOST, USER, pw)
        except paramiko.SSHException as e:
            print(f"[!] SSH 协议错误（dropbear 可能刚起、未就绪，等 2-3 秒重试）: {e}")
            continue
        except Exception as e:
            print(f"[!] 连接异常: {type(e).__name__}: {e}")
            continue
        if c is not None:
            print(f"[+] 认证成功！密码 = {label}")
            forensics(c)
            return 0
    print("[!] 所有候选口令均失败。建议：在掌机启动 DropBear 后，把卡插回 PC，")
    print("    运行  python crack_check_shadow.py  读取真实 /etc/shadow 哈希并爆破。")
    return 2

if __name__ == "__main__":
    sys.exit(main())
