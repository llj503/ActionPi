#!/usr/bin/env python3
"""Build p2_v6.bin - p2_v5 + a kernel-side kill switch for the 19 s panic.

What we learned from the 12:38 boot
-----------------------------------
init.log (61,565 B) and bootlog.txt (59,124 B) were both written, so the
initramfs ran to completion and switch_root succeeded:

    [7.40] do_mount /dev/mmcblk0p5 OK
    [7.41] rootfs_type=auto real_rootfs=/dev/mmcblk0p4
    [7.43] userdata=/dev/mmcblk0p6
    exec switch_root

The same boot archived logs/extra.log, and that file is the smoking gun:

    [extra] wifi: loading drivers
    [extra] rtw_8723ds modprobe OK      <- in-tree rtw88 SDIO driver
    [extra] 8723ds insmod OK            <- vendor Realtek driver, same chip

Two mac80211 drivers claiming the same SDIO function, on top of
/etc/modules.conf already pulling snd_seq + bcmdhd + vin_v4l2(->vipcore).
Eleven seconds later pipewire exits and trips a use-after-free:

    [19.299533] sunxi_rfkill: exports duplicate symbol sunxi_bluetooth_set_power
    [19.307886] Internal error: Oops 96000061 in eventpoll_release_file+0x44
                Modules linked in: snd_seq 8723ds vipcore rtw_8723ds rtw_8723d
                                   rtw_sdio rtw_core rgp_joypad
    Kernel panic - not syncing: Fatal exception

`sunxi_rfkill` failing with "exports duplicate symbol ... owned by kernel"
proves that one was built into the image, so loading the .ko is always wrong.

Two independent levers, both settable from the U-Boot env
---------------------------------------------------------
1. `module_blacklist=`  - an early_param in kernel/module.c (5.15).  The name
   is matched in check_modinfo()/load_module(), so it blocks an explicit
   `insmod /path/x.ko` too, not just modprobe.  Nothing loads, nothing fights.
   Verified present in this kernel: the literal "module_blacklist" is at
   offset 12902832 of _stock_kernel.bin.

2. `panic_on_oops=0`     - stock .config has CONFIG_PANIC_ON_OOPS=y with
   PANIC_ON_OOPS_VALUE=1, which is exactly why a single bad task turned into
   "Kernel panic - not syncing".  With 0 an oops only kills the offending
   process, so even an unrelated bug cannot stop the boot.

If the param turns out not to be honoured (it is a core_param, so it should
be), extra.sh v6 also does `echo 0 > /proc/sys/kernel/panic_on_oops` at t~9 s
- one boot earlier than the crash.

Nothing else changes: bootcmd, boot_normal, the m3/m4 markers, loglevel and
console=tty0 are carried over byte for byte from p2_v5.bin.
"""
import hashlib
import struct
import zlib

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
SRC = BASE + r"/p2_v5.bin"                  # the env currently on the card
OUT = BASE + r"/p2_v6.bin"
BLOCK = 0x20000

EXTRA = (b"console=tty0 panic_on_oops=0 "
         b"module_blacklist=bcmdhd,vin_v4l2,vipcore,sunxi_rfkill,sunxi_bt,btlpm,"
         b"rtw_8723ds,rtw_8723d,rtw_sdio,rtw_core")
assert len(EXTRA) < 300

NEW = {b"extra": EXTRA}


def main():
    raw = open(SRC, "rb").read()
    assert len(raw) == BLOCK, len(raw)
    crc_old = struct.unpack("<I", raw[:4])[0]
    flags = raw[4]
    assert crc_old == zlib.crc32(raw[4:]) & 0xFFFFFFFF, "source env not self-consistent"

    pairs = [x for x in raw[5:].split(b"\0") if x]
    out = []
    for kv in pairs:
        k, _, v = kv.partition(b"=")
        if k in NEW:
            print("  set  %-12s %s" % (k.decode(), NEW[k].decode()))
            out.append(k + b"=" + NEW[k])
        else:
            out.append(kv)
    have = {kv.partition(b"=")[0] for kv in out}
    for k, v in NEW.items():
        if k not in have:
            print("  add  %-12s %s" % (k.decode(), v.decode()))
            out.append(k + b"=" + v)

    body = b"\0".join(out) + b"\0"
    body += b"\0" * (BLOCK - 5 - len(body))
    assert len(body) == BLOCK - 5

    blk = bytearray(BLOCK)
    blk[4] = flags
    blk[5:] = body
    struct.pack_into("<I", blk, 0, zlib.crc32(bytes(blk[4:])) & 0xFFFFFFFF)
    open(OUT, "wb").write(bytes(blk))

    chk = open(OUT, "rb").read()
    assert struct.unpack("<I", chk[:4])[0] == zlib.crc32(chk[4:]) & 0xFFFFFFFF
    d = {kv.partition(b"=")[0]: kv.partition(b"=")[2] for kv in chk[5:].split(b"\0") if kv}
    print("\nvars     : %d" % len(d))
    for k in (b"extra", b"loglevel", b"console", b"bootcmd", b"boot_normal", b"m3", b"m4"):
        print("  %-12s = %s" % (k.decode(), d.get(k, b"<absent>").decode()[:120]))
    print("\nwritten  : %s  %d B  crc 0x%08x  md5 %s" % (
        OUT, BLOCK, struct.unpack("<I", chk[:4])[0], hashlib.md5(chk).hexdigest()))
    print("bootargs tail will read: ...  %s  panic=20" % EXTRA.decode())


if __name__ == "__main__":
    main()
