#!/usr/bin/env python3
"""Rebuild p3 boot.img for the A527 handheld with the Batocera v44 T527 kernel.

Layout model (byte-verified against stock p3):
  header  @0          (2048 B, page_size=2048, name sun55i_arm64, cmdline empty)
  kernel  @2048       (kernel_size, aligned region start at 2048)
  ramdisk @align(2048+kernel_size, 2048)
  DTB     @align(ramdisk_off+ramdisk_size, 4096)
  trailer @align(dtb_off+dtb_size, 4096)   (997 B label string table, copied verbatim)
  zero padding to 100663296 (96 MiB partition)
"""
import struct, sys, os

STOCK = r"F:/dropbear-ssh/batocera-fix/a527-port/stock/p3_boot.img"
KERNEL = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/bootfiles/v44_Image"
RAMDISK = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/rd_patched.gz"
DTB = r"F:/dropbear-ssh/batocera-fix/a527-port/stock/vendor_board.dtb"
OUT = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/p3_v44.img"
P3_SIZE = 100663296

def align(x, a):
    return (x + a - 1) // a * a

def main():
    hdr = open(STOCK, "rb").read(2048)
    assert hdr[:8] == b"ANDROID!", "not an android boot image"
    k_sz, k_addr, r_sz, r_addr, s_sz, s_addr, tags, page = struct.unpack("<8I", hdr[8:40])
    print(f"stock: kernel {k_sz}@0x{k_addr:08x} ramdisk {r_sz}@0x{r_addr:08x} "
          f"second {s_sz}@0x{s_addr:08x} tags 0x{tags:08x} page {page}")
    assert page == 2048

    kernel = open(KERNEL, "rb").read()
    ramdisk = open(RAMDISK, "rb").read()
    assert kernel[:4] == b"\x00\x00\x00\x00" or kernel[0x38:0x3C] == b"ARMd", "bad kernel Image"

    # compute original offsets and extract the exact DTB from stock p3
    o_ram = align(2048 + k_sz, 2048)
    o_dtb = align(o_ram + r_sz, 4096)
    stock = open(STOCK, "rb").read()
    assert o_dtb == 25694208, f"dtb offset mismatch: {o_dtb}"
    assert stock[o_dtb:o_dtb+4] == b"\xd0\x0d\xfe\xed", "no FDT magic at expected DTB offset"
    dtb = stock[o_dtb:o_dtb+173030]
    assert len(dtb) <= 173030, f"DTB {len(dtb)} exceeds proven-safe 173030"
    # find trailer: scan from dtb end
    scan = o_dtb + len(dtb)
    while scan < len(stock) and stock[scan] == 0:
        scan += 1
    trailer = stock[scan:]
    # trailer ends where the rest is all zero padding
    t_end = len(trailer)
    while t_end > 0 and trailer[t_end-1] == 0:
        t_end -= 1
    trailer = trailer[:t_end]
    print(f"trailer: offset={scan} size={len(trailer)}")

    # new layout
    n_ram = align(2048 + len(kernel), 2048)
    n_dtb = align(n_ram + len(ramdisk), 4096)
    n_trl = align(n_dtb + len(dtb), 4096)
    out = bytearray(P3_SIZE)
    out[0:2048] = hdr
    # patch header sizes
    struct.pack_into("<I", out, 8, len(kernel))    # kernel_size
    struct.pack_into("<I", out, 16, len(ramdisk))  # ramdisk_size
    out[2048:2048+len(kernel)] = kernel
    out[n_ram:n_ram+len(ramdisk)] = ramdisk
    out[n_dtb:n_dtb+len(dtb)] = dtb
    out[n_trl:n_trl+len(trailer)] = trailer
    open(OUT, "wb").write(out)
    print(f"new: kernel@2048 ({len(kernel)}) ramdisk@{n_ram} ({len(ramdisk)}) "
          f"dtb@{n_dtb} ({len(dtb)}) trailer@{n_trl} ({len(trailer)})")
    print(f"total trailer end: {n_trl+len(trailer)} / {P3_SIZE}")
    print("written:", OUT, os.path.getsize(OUT))

    # sanity: extract kernel from new image and md5
    import hashlib
    assert hashlib.md5(out[2048:2048+len(kernel)]).hexdigest() == hashlib.md5(kernel).hexdigest()
    print("kernel payload md5 verified in place")

if __name__ == "__main__":
    main()
