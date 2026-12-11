#!/usr/bin/env python3
"""Build p3_v44f.img - the vendor kernel plus our instrumented initramfs.

Rationale
---------
The control boot proved the card chain works: boot0 -> u-boot -> sunxi_flash
read -> bootm -> the kernel runs and the panel lights up (the stock kernel
painted the CRASHDUMP screen).  The stock kernel is also a full Allwinner
5.15.147 build with squashfs, overlayfs, vfat, ext4, sunxi-drm and panel-dsi
compiled in - everything Batocera needs - and it is the only kernel proven to
drive THIS panel.

So the next experiment removes the kernel from the equation entirely:

    stock kernel + stock DTB + stock ramdisk_addr  (all proven)
    only the ramdisk payload changes -> our init_v4 initramfs

Resulting geometry is IDENTICAL to the stock image (dtb at 25,694,208, which is
exactly android_image_get_end), because the stock kernel size is unchanged and
the padded ramdisk lands on the same 4096 boundary.  Only `ramdisk_size` in the
header differs from stock.
"""
import gzip
import hashlib
import os
import struct
import zlib

import cpio_newc as C

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
STOCK_P3 = r"F:/dropbear-ssh/batocera-fix/a527-port/stock/p3_boot.img"
RD_SRC = os.path.join(BASE, "p3_ramdisk.gz")
INIT = os.path.join(BASE, "init_v4.sh")
OUT = os.path.join(BASE, "p3_v44f.img")
P3_SIZE = 100663296
PAGE = 2048
DTB_OFF_STOCK = 25694208
DTB_SIZE = 173030
TRL_OFF_STOCK = 25868288
TRL_SIZE = 997


def align(x, a):
    return (x + a - 1) // a * a


def md5(b):
    return hashlib.md5(b).hexdigest()


def main():
    stock = open(STOCK_P3, "rb").read()
    assert len(stock) == P3_SIZE
    hdr = bytearray(stock[:PAGE])
    k, ka, r0, ra, s, sa, t, p = struct.unpack("<8I", hdr[8:40])
    print("stock: kernel %d@0x%08x ramdisk %d@0x%08x page %d" % (k, ka, r0, ra, p))
    assert p == PAGE
    kernel = stock[PAGE:PAGE + k]
    print("stock kernel md5 %s (Linux %s)" % (
        md5(kernel), kernel[0x38:0x3c]))

    # ---- initramfs with init_v4 ----------------------------------------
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

    base = PAGE + align(k, PAGE)
    r = len(gz)
    while (base + align(r, PAGE)) % 4096:
        r += PAGE
    gz_pad = gz + b"\0" * (r - len(gz))
    end = base + align(r, PAGE)
    dtb_off = align(base + r, 4096)
    assert end == dtb_off == DTB_OFF_STOCK, "geometry drifted: end=%d dtb=%d stock=%d" % (
        end, dtb_off, DTB_OFF_STOCK)
    print("initramfs: %d entries, cpio %d B, gz %d -> padded %d" % (len(ents), len(cpio), len(gz), r))
    print("geometry : ramdisk@%d dtb@%d == stock" % (base, dtb_off))

    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    plain = d.decompress(gz_pad) + d.flush()
    assert plain[:6] == b"070701" and md5(plain) == md5(cpio)

    dtb = stock[DTB_OFF_STOCK:DTB_OFF_STOCK + DTB_SIZE]
    trl = stock[TRL_OFF_STOCK:TRL_OFF_STOCK + TRL_SIZE]
    assert dtb[:4] == b"\xd0\x0d\xfe\xed" and trl != b"\0" * TRL_SIZE

    out = bytearray(stock)                       # start from stock, change almost nothing
    struct.pack_into("<I", hdr, 16, r)           # ramdisk_size only
    out[0:PAGE] = hdr
    out[base:base + r] = gz_pad
    # zero whatever the stock ramdisk occupied beyond our (smaller) payload
    if r < r0:
        out[base + r:base + align(r0, PAGE)] = b"\0" * (align(r0, PAGE) - r)
    # dtb / trailer / header otherwise untouched
    open(OUT, "wb").write(out)
    print("written  : %s  md5 %s" % (OUT, md5(bytes(out))))

    chk = open(OUT, "rb").read()
    k2, ka2, r2, ra2 = struct.unpack("<4I", chk[8:24])
    e2 = PAGE + align(k2, PAGE) + align(r2, PAGE)
    diff = sum(1 for i in range(0, P3_SIZE, 512) if chk[i:i + 512] != stock[i:i + 512])
    print("re-read  : kernel %d ramdisk %d @0x%08x end=%d dtb=%d" % (k2, r2, ra2, e2, DTB_OFF_STOCK))
    print("           %d of %d sectors differ from stock" % (diff, P3_SIZE // 512))
    assert chk[2048:2048 + k2] == kernel, "kernel changed!"
    assert chk[base:base + r2] == gz_pad
    assert chk[DTB_OFF_STOCK:DTB_OFF_STOCK + DTB_SIZE] == dtb
    assert ra2 == 0x41900000
    assert e2 == dtb_off
    print("OK: kernel / dtb / trailer / ramdisk_addr identical to stock;"
          " only the ramdisk payload and its size field differ")


if __name__ == "__main__":
    main()
