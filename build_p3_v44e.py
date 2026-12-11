#!/usr/bin/env python3
"""Build p3_v44e.img - the real fix.

Two things change vs. p3_v44c.img:

1. GEOMETRY.  The vendor U-Boot locates the appended DTB with
       offset = android_image_get_end(hdr) - hdr
              = 2048 + ALIGN(kernel_size, 2048) + ALIGN(ramdisk_size, 2048)
   It does NOT scan for the FDT magic.  The stock p3 satisfies
   `android_image_get_end == dtb_offset` exactly; our build did not, so U-Boot
   handed the kernel a pointer 2048 bytes before the real FDT, into zero
   padding.  That kills the kernel before it can say anything: no fbcon (needs
   a valid DTB to find the display), no initramfs, no panic.  Exactly the
   frozen vendor logo we saw.
   Fix: pad the ramdisk gzip with trailing zeros until the geometry matches.

2. INITRAMFS.  init_v4.sh: a removable disk carrying boot/batocera now wins
   over root=/dev/nand0p4, so the SD card is always the boot source.

The header, DTB and the vendor device-name table are taken from the true stock
p3 so their lineage stays intact; only kernel_size / ramdisk_size / ramdisk_addr
are rewritten.
"""
import gzip
import hashlib
import os
import struct
import zlib

import cpio_newc as C

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
STOCK_P3 = r"F:/dropbear-ssh/batocera-fix/a527-port/stock/p3_boot.img"
KERNEL = os.path.join(BASE, "bootfiles", "v44_Image")
RD_SRC = os.path.join(BASE, "p3_ramdisk.gz")
INIT = os.path.join(BASE, "init_v4.sh")
OUT = os.path.join(BASE, "p3_v44e.img")
P3_SIZE = 100663296
PAGE = 2048
KADDR = 0x40080000
RADDR = 0x43000000          # stock was 0x41900000, which the bigger kernel now occupies
STOCK_DTB_OFF = 25694208
STOCK_TRL_OFF = 25868288
DTB_SIZE = 173030
TRL_SIZE = 997


def align(x, a):
    return (x + a - 1) // a * a


def md5(b):
    return hashlib.md5(b).hexdigest()


def main():
    stock = open(STOCK_P3, "rb").read()
    assert len(stock) == P3_SIZE
    hdr = bytearray(stock[:PAGE])
    assert hdr[:8] == b"ANDROID!"
    k0, ka0, r0, ra0, s0, sa0, t0, p0 = struct.unpack("<8I", hdr[8:40])
    print("stock header: kernel %d ramdisk %d @0x%08x second %d@0x%08x tags 0x%08x page %d"
          % (k0, r0, ra0, s0, sa0, t0, p0))
    assert p0 == PAGE and ka0 == KADDR

    kernel = open(KERNEL, "rb").read()
    assert kernel[0x38:0x3C] == b"ARMd"
    img_size = struct.unpack("<Q", kernel[16:24])[0]
    print("v44 kernel: %d B, image_size %d -> footprint 0x%08x..0x%08x"
          % (len(kernel), img_size, KADDR, KADDR + img_size))
    assert KADDR + img_size <= RADDR, "ramdisk address overlaps the kernel BSS"
    print("            ramdisk at 0x%08x leaves a %d B gap"
          % (RADDR, RADDR - (KADDR + img_size)))

    # ---- initramfs with init_v4.sh -------------------------------------
    raw = gzip.decompress(open(RD_SRC, "rb").read())
    ents, consumed = C.parse(raw)
    assert raw[consumed:] == b"\0" * (len(raw) - consumed)
    new_init = open(INIT, "rb").read()
    hit = 0
    for e in ents:
        if e.name == "init":
            assert e.mode == 0o100775
            e.data = new_init
            hit += 1
    assert hit == 1
    cpio = C.pad4_tail(C.emit(ents), 512)
    gz = gzip.compress(cpio, 6, mtime=0)

    # ---- pad until android_image_get_end lands on a 4096 boundary --------
    base = PAGE + align(len(kernel), PAGE)
    r = len(gz)
    while (base + align(r, PAGE)) % 4096:
        r += PAGE
    gz_pad = gz + b"\0" * (r - len(gz))
    end = base + align(r, PAGE)
    dtb_off = align(base + r, 4096)
    assert end == dtb_off, "end=%d dtb=%d" % (end, dtb_off)
    print("initramfs: %d entries, cpio %d B, gz %d -> padded %d (+%d zeros)"
          % (len(ents), len(cpio), len(gz), r, r - len(gz)))
    print("geometry  : android_image_get_end = %d = dtb offset" % end)

    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    plain = d.decompress(gz_pad) + d.flush()
    assert plain[:6] == b"070701" and md5(plain) == md5(cpio)
    print("            padded gzip still yields the same cpio (%d B)" % len(plain))

    dtb = stock[STOCK_DTB_OFF:STOCK_DTB_OFF + DTB_SIZE]
    assert dtb[:4] == b"\x0d\x0d\xfe\xed"[:0] + b"\xd0\x0d\xfe\xed"
    assert struct.unpack(">I", dtb[4:8])[0] == DTB_SIZE
    trl = stock[STOCK_TRL_OFF:STOCK_TRL_OFF + TRL_SIZE]
    assert trl != b"\0" * TRL_SIZE
    trl_off = align(dtb_off + DTB_SIZE, PAGE)
    print("dtb       : %s (%d B) -> offset %d   (stock %d)"
          % (md5(dtb), DTB_SIZE, dtb_off, STOCK_DTB_OFF))
    print("vendor tbl: %s (%d B) -> offset %d   (stock %d)"
          % (md5(trl), TRL_SIZE, trl_off, STOCK_TRL_OFF))

    struct.pack_into("<I", hdr, 8, len(kernel))
    struct.pack_into("<I", hdr, 16, r)
    struct.pack_into("<I", hdr, 20, RADDR)
    out = bytearray(P3_SIZE)
    out[0:PAGE] = hdr
    out[PAGE:PAGE + len(kernel)] = kernel
    out[base:base + r] = gz_pad
    out[dtb_off:dtb_off + DTB_SIZE] = dtb
    out[trl_off:trl_off + TRL_SIZE] = trl
    assert trl_off + TRL_SIZE <= P3_SIZE
    open(OUT, "wb").write(out)
    print("written   : %s  %d B  md5 %s" % (OUT, len(out), md5(bytes(out))))

    # ---- independent re-read -------------------------------------------
    chk = open(OUT, "rb").read()
    k2, ka2, r2, ra2 = struct.unpack("<4I", chk[8:24])
    e2 = PAGE + align(k2, PAGE) + align(r2, PAGE)
    print("\nre-read   : kernel %d ramdisk %d @0x%08x  end=%d  dtb@%d  equal=%s"
          % (k2, r2, ra2, e2, dtb_off, e2 == dtb_off))
    assert chk[dtb_off:dtb_off + 4] == b"\xd0\x0d\xfe\xed"
    assert chk[dtb_off:dtb_off + DTB_SIZE] == dtb
    assert chk[base:base + r2] == gz_pad
    assert ra2 == RADDR
    print("OK: layout mirrors the stock image (dtb exactly at android_image_get_end)")


if __name__ == "__main__":
    main()
