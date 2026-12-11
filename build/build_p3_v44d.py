#!/usr/bin/env python3
"""Rebuild p3 so that the appended DTB sits EXACTLY at android_image_get_end().

Why this matters
----------------
The vendor U-Boot 2018.07 android loader locates the appended DTB with

    offset = android_image_get_end(hdr) - (ulong)hdr;
    offset = 2048 + ALIGN(kernel_size, 2048) + ALIGN(ramdisk_size, 2048)

i.e. it does NOT scan for the FDT magic, it just computes where the DTB must
be.  The stock p3 happens to satisfy `android_image_get_end == dtb_offset`
exactly.  Our build did not: the ramdisk gzip was 2,591,229 bytes, so
ALIGN(r, 2048) landed on an even multiple of 2048 and the DTB ended up 2048
bytes PAST android_image_get_end.  U-Boot would therefore hand the kernel a
pointer into the zero padding instead of the FDT -> instant silent death,
frozen vendor logo, no console (fbcon needs a valid DTB), no initramfs, no
panic (nothing to panic about, it never reaches C code that panics).

Fix: pad the gzip with trailing zeros (the kernel's gunzip stops at the end of
the deflate stream and ignores the tail) until the geometry matches the stock
image exactly.
"""
import gzip
import hashlib
import os
import struct
import zlib

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
SRC = os.path.join(BASE, "p3_v44c.img")
OUT = os.path.join(BASE, "p3_v44d.img")
P3_SIZE = 100663296
PAGE = 2048
DTB_SIZE = 173030


def align(x, a):
    return (x + a - 1) // a * a


def md5(b):
    return hashlib.md5(b).hexdigest()


def main():
    src = open(SRC, "rb").read()
    assert len(src) == P3_SIZE
    hdr = bytearray(src[:PAGE])
    k, ka, r, ra, s, sa, t, p = struct.unpack("<8I", hdr[8:40])
    assert hdr[:8] == b"ANDROID!" and p == PAGE
    print("in : kernel %d ramdisk %d @0x%08x" % (k, r, ra))

    kernel = src[2048:2048 + k]
    rd_off = align(2048 + k, PAGE)
    gz = src[rd_off:rd_off + r]
    assert gz[:2] == b"\x1f\x8b"

    # ---- pad the gzip until end lands on a 4096 boundary -----------------
    base = 2048 + align(k, PAGE)
    r_new = r
    while True:
        end = base + align(r_new, PAGE)
        if end % 4096 == 0:
            break
        r_new += PAGE
    gz_new = gz + b"\0" * (r_new - r)
    end = base + align(r_new, PAGE)
    dtb_off = align(base + r_new, 4096)
    assert end == dtb_off, "geometry still off: end=%d dtb=%d" % (end, dtb_off)
    print("out: ramdisk %d (+%d zero padding)  android_image_get_end=%d  dtb=%d  equal"
          % (r_new, r_new - r, end, dtb_off))

    # the padded gzip must still decompress to the very same cpio archive
    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    plain = d.decompress(gz_new) + d.flush()
    assert plain[:6] == b"070701", plain[:6]
    print("gzip still valid: %d B cpio, unused tail %d B" % (len(plain), len(d.unused_data)))
    assert md5(plain) == md5(zlib.decompressobj(16 + zlib.MAX_WBITS).decompress(gz))

    dtb = src[dtb_off:dtb_off + DTB_SIZE]
    assert dtb[:4] == b"\xd0\x0d\xfe\xed", "no FDT at the computed offset"
    assert struct.unpack(">I", dtb[4:8])[0] == DTB_SIZE
    trl_off = align(dtb_off + DTB_SIZE, 4096)
    trl = src[trl_off:trl_off + 997]
    assert trl != b"\0" * 997
    print("dtb md5 %s (%d B)  trailer@%d (%d B)" % (md5(dtb), DTB_SIZE, trl_off, len(trl)))

    out = bytearray(P3_SIZE)
    struct.pack_into("<I", hdr, 8, k)
    struct.pack_into("<I", hdr, 16, r_new)
    struct.pack_into("<I", hdr, 20, ra)
    out[0:PAGE] = hdr
    out[2048:2048 + k] = kernel
    out[rd_off:rd_off + r_new] = gz_new
    out[dtb_off:dtb_off + DTB_SIZE] = dtb
    out[trl_off:trl_off + len(trl)] = trl
    open(OUT, "wb").write(out)
    print("written %s  md5 %s" % (OUT, md5(bytes(out))))

    # ---- independent re-read -------------------------------------------
    chk = open(OUT, "rb").read()
    k2, ka2, r2, ra2 = struct.unpack("<4I", chk[8:24])
    e2 = 2048 + align(k2, PAGE) + align(r2, PAGE)
    print("\nre-read: kernel %d ramdisk %d @0x%08x  end=%d  dtb@%d  match=%s"
          % (k2, r2, ra2, e2, dtb_off, e2 == dtb_off))
    assert chk[dtb_off:dtb_off + 4] == b"\xd0\x0d\xfe\xed"
    assert ra2 == 0x43000000
    print("layout mirrors stock: dtb sits exactly at android_image_get_end")


if __name__ == "__main__":
    main()
