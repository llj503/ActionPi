#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
t5241_rg_t41 启动取证脚本：从在线设备拉取 dmesg / /proc/cmdline / mount /
/proc/partitions / lsblk / uname / fstab，落盘并做"boot 走到哪一步"标记分析。

用法:
  python boot_forensics.py            # 自动发现局域网内掌机（扫 8080/22）
  python boot_forensics.py 192.168.0.26
  python boot_forensics.py 192.168.0.26 emuelec
前置: 掌机开机、连 Wi-Fi（与本机同网段）、Ports 菜单启动 DropBear(22)。
      注意：Batocera 远程控制服务 8080 常开，可先于 22 用于"发现设备"。
"""
import sys, socket, datetime, threading
import paramiko

PORT = 22
USER = "root"
CANDIDATES = ["", "emuelec", "linux", "root", "batocera", "rocknix", "EmuELEC", "1234", "admin"]
OUT = r"F:/dropbear-ssh/batocera-fix/boot_forensics_%s.txt" % (
    datetime.datetime.now().strftime("%Y%m%d_%H%M%S"))

COMMANDS = [
    ("uname",        "uname -a"),
    ("cmdline",      "cat /proc/cmdline"),
    ("mount",        "mount"),
    ("partitions",   "cat /proc/partitions"),
    ("lsblk",        "lsblk 2>/dev/null || echo 'no lsblk'"),
    ("fstab",        "cat /etc/fstab 2>/dev/null || echo 'no fstab'"),
    ("dmesg",        "dmesg"),
]

STAGE_MARKERS = [
    ("[4] 内核启动",        ["Booting Linux on physical CPU", "Linux version"]),
    ("[4] DTB/机型加载",     ["Machine model:", "OF: fdt"]),
    ("[5] 时钟/CCU",        ["sunxi-ccu", "clk:"]),
    ("[5] PMIC/稳压轨",      ["x-powers", "axp", "regulator"]),
    ("[5] 显示/面板",        ["panel", "dsi", "sun6i-mipi", "drm"]),
    ("[6] root 切换",        ["Waiting for root device", "VFS: Mounted root", "VFS: Unable to mount root"]),
    ("[7] 用户态 init",       ["Run /init", "Freeing unused kernel memory", "init:", "systemd", "Starting"]),
    ("[X] 内核崩溃",          ["Kernel panic", "Call trace", "Unable to handle kernel"]),
]


def tcp_open(host, port, timeout=0.25):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect((host, port)); return True
    except Exception:
        return False
    finally:
        s.close()


def local_subnet():
    """返回 (本机IP, 子网基址24) 用于扫描。"""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
    except Exception:
        ip = "127.0.0.1"
    finally:
        s.close()
    base = ".".join(ip.split(".")[:3])
    return ip, base


def discover(base, ports=(8080, 22)):
    """扫描 /24，返回 [(ip, {port:bool})]，仅含至少开一个目标端口的。"""
    found = []
    lock = threading.Lock()

    def worker(ip):
        opens = {p: tcp_open(ip, p) for p in ports}
        if any(opens.values()):
            with lock:
                found.append((ip, opens))

    threads = []
    for i in range(1, 255):
        ip = "%s.%d" % (base, i)
        if ip == local_ip:
            continue
        t = threading.Thread(target=worker, args=(ip,), daemon=True)
        threads.append(t)
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=2.0)
    return found


def try_login(host, pw):
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    try:
        c.connect(host, port=PORT, username=USER, password=pw,
                  timeout=8, banner_timeout=8, auth_timeout=8,
                  look_for_keys=False, allow_agent=False)
        return c
    except paramiko.AuthenticationException:
        return None
    except Exception:
        raise


def run(c, cmd, timeout=30):
    _, out, err = c.exec_command(cmd, timeout=timeout)
    return out.read().decode("latin1", "replace"), err.read().decode("latin1", "replace")


def main():
    global local_ip
    local_ip, base = local_subnet()
    print("[*] 本机IP=%s  扫描网段=%s.0/24" % (local_ip, base))

    host = sys.argv[1] if len(sys.argv) > 1 else None
    if len(sys.argv) > 2 and sys.argv[2] != "auto":
        pwds = [sys.argv[2]]
    else:
        pwds = CANDIDATES

    # 解析目标主机
    target = None
    if host:
        if tcp_open(host, PORT):
            target = host
            print("[+] 指定主机 %s:22 可达" % host)
        else:
            print("[!] 指定主机 %s:22 不可达，改自动发现 ..." % host)

    if not target:
        print("[*] 扫描局域网寻找掌机(8080/22) ...")
        found = discover(base)
        # 优先选 22 开的；否则报告 8080 开的(Batocera 在线但未启DropBear)
        ssh_ok = [ip for ip, o in found if o.get(22)]
        web_ok = [ip for ip, o in found if o.get(8080)]
        if ssh_ok:
            target = ssh_ok[0]
            print("[+] 发现 SSH 掌机: %s" % ", ".join(ssh_ok))
        elif web_ok:
            print("[!] 发现 Batocera 设备(8080开)但 22 未开: %s" % ", ".join(web_ok))
            print("    设备在线但未启 DropBear → 请在掌机 Ports 菜单启动 DropBear 后重试。")
            return 3
        else:
            print("[!] 局域网内未发现任何掌机(8080/22 均无响应)。")
            print("    请确认：掌机已开机、连上本机同网段 Wi-Fi、且 IP 在 %s.0/24。" % base)
            return 2

    # 登录
    client = None; used = None
    for pw in pwds:
        label = "(空密码)" if pw == "" else pw
        print("[*] 尝试 %s@%s 密码=%s ..." % (USER, target, label))
        try:
            c = try_login(target, pw)
        except Exception as e:
            print("[!] 连接异常: %s" % e); continue
        if c is not None:
            client, used = c, label; break
    if client is None:
        print("[!] 所有候选口令失败。"); return 2
    print("[+] 认证成功！密码 = %s\n" % used)

    results = {}
    for k, cmd in COMMANDS:
        try:
            o, e = run(client, cmd)
            results[k] = o
            print("[+] 已采集: %s (%d 字节)" % (k, len(o)))
        except Exception as ex:
            results[k] = "[err] %s" % ex
            print("[!] %s 失败: %s" % (k, ex))
    client.close()

    dmesg = results.get("dmesg", "")
    print("\n=== boot 阶段分析（来自 dmesg）===")
    for name, keys in STAGE_MARKERS:
        hit = any(k in dmesg for k in keys)
        print("  %-22s %s" % (name, "✓ 已过" if hit else "✗ 未见"))

    with open(OUT, "w", encoding="utf-8") as f:
        f.write("# t5241_rg_t41 boot 取证  %s\n" % OUT.split("_")[-1].replace(".txt", ""))
        f.write("# HOST=%s  AUTH=root/%s\n\n" % (target, used))
        for k, cmd in COMMANDS:
            f.write("===================== %s  (%s) =====================\n" % (k, cmd))
            f.write(results.get(k, "") + "\n\n")
        f.write("===================== BOOT STAGE ANALYSIS =====================\n")
        for name, keys in STAGE_MARKERS:
            f.write("%-22s %s\n" % (name, "PASS" if any(k in dmesg for k in keys) else "not-seen"))
    print("\n[+] 已落盘: %s" % OUT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
