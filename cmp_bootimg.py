#!/usr/bin/env python3
"""Dump and compare the Android boot.img headers of the stock p3 and ours,
plus decode the stock U-Boot environment (p2) so we can read the real bootargs.
"""
import struct
import zlib

IMG = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/worker_tf_fix.img"
OURS = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/p3_v44c.img"
P3_OFF = 88080384
P2_OFF = 71303168


def show(h, tag):
    print("=== %s ===" % tag)
    print("  magic        %r" % h[0:8])
    k, ka, r, ra, s, sa, t, p = struct.unpack("<8I", h[8:40])
    print("  kernel_size  %-10d kernel_addr  0x%08x   end 0x%08x" % (k, ka, ka + k))
    print("  ramdisk_size %-10d ramdisk_addr 0x%08x   end 0x%08x" % (r, ra, ra + r))
    print("  second_size  %-10d second_addr  0x%08x" % (s, sa))
    print("  tags_addr    0x%08x   page_size %d" % (t, p))
    print("  name         %r" % h[48:64].rstrip(b"\x00"))
    cmd = h[64:64 + 512].rstrip(b"\x00")
    print("  cmdline      %r (%d B)" % (cmd, len(cmd)))
    print("  id           %s" % h[576:608].hex())
    ram_off = ((2048 + k + 2047) // 2048) * 2048
    dtb_off = ((ram_off + r + 4095) // 4096) * 4096
    end = 2048 + ((k + 2047) // 2048) * 2048 + ((r + 2047) // 2048) * 2048
    print("  layout       kernel@2048 ramdisk@%d dtb@%d  android_image_get_end=%d (dtb +%d)"
          % (ram_off, dtb_off, end, dtb_off - end))
    return dict(k=k, r=r, ra=ra, ka=ka, cmd=cmd, dtb=dtb_off, end=end)


with open(IMG, "rb") as f:
    f.seek(P3_OFF)
    stock = f.read(2048)
    f.seek(P3_OFF + 0x38 if False else P3_OFF + 2048 + 0x38)
    km = f.read(4)

st = show(stock, "STOCK p3 (from worker_tf_fix.img)")
our = show(open(OURS, "rb").read(2048), "OURS p3_v44c.img")

print("\nkernel Image magic (stock) = %r" % km)
with open(OURS, "rb") as f:
    f.seek(2048 + 0x38)
    print("kernel Image magic (ours)  = %r" % f.read(4))

print("\n--- differences that matter ---")
for key in ("k", "r", "ra", "ka"):
    mark = "changed" if st[key] != our[key] else "same"
    print("  %-3s stock=%-12s ours=%-12s %s" % (key, st[key], our[key], mark))
print("  cmdline identical: %s" % (st["cmd"] == our["cmd"]))
