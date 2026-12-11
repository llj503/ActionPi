#!/usr/bin/env python3
"""Repack the Batocera v44 initramfs with the instrumented /init, then rebuild
p3 boot.img keeping every property that has already been proven on hardware:

  * header copied verbatim from p3_v44_fix.img  (ramdisk_addr = 0x43000000,
    which removed the 47,616-byte kernel/ramdisk overlap)
  * DTB sliced out of p3_v44_fix.img, totalsize stays exactly 173,030
  * trailer (997-byte label string table) copied verbatim
"""
import gzip, hashlib, io, os, struct
import cpio_newc as C

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
P3_IN = os.path.join(BASE, "p3_v44_fix.img")
RD_IN = os.path.join(BASE, "p3_ramdisk.gz")
INIT_NEW = os.path.join(BASE, "init_v3.sh")
RD_OUT = os.path.join(BASE, "rd_v3.gz")
P3_OUT = os.path.join(BASE, "p3_v44c.img")
P3_SIZE = 100663296

KERNEL_OFF = 2048
RD_OFF = 25741312
DTB_OFF = 28327936
DTB_SIZE = 173030
TRL_OFF = 28504064
TRL_SIZE = 997


def align(x, a):
    return (x + a - 1) // a * a


def md5(b):
    return hashlib.md5(b).hexdigest()


def main():
    p3 = open(P3_IN, "rb").read()
    assert len(p3) == P3_SIZE
    hdr = bytearray(p3[:2048])
    assert hdr[:8] == b"ANDROID!", hdr[:8]
    k_sz, k_addr, r_sz, r_addr, s_sz, s_addr, tags, page = struct.unpack("<8I", hdr[8:40])
    print("header: kernel %d@0x%08x ramdisk %d@0x%08x second %d@0x%08x page %d"
          % (k_sz, k_addr, r_sz, r_addr, s_sz, s_addr, page))
    assert page == 2048
    assert r_addr == 0x43000000, "expected the fixed ramdisk_addr"
    assert RD_OFF == align(KERNEL_OFF + k_sz, 2048), "ramdisk offset drifted"
    assert DTB_OFF == align(RD_OFF + r_sz, 4096), "dtb offset drifted"

    kernel = p3[KERNEL_OFF:KERNEL_OFF + k_sz]
    dtb = p3[DTB_OFF:DTB_OFF + DTB_SIZE]
    trailer = p3[TRL_OFF:TRL_OFF + TRL_SIZE]
    assert kernel[0x38:0x3C] == b"ARMd", "kernel Image magic"
    assert dtb[:4] == b"\xd0\x0d\xfe\xed", "FDT magic"
    assert struct.unpack(">I", dtb[4:8])[0] == DTB_SIZE, "dtb totalsize changed!"
    print("kernel md5 %s\n dtb  md5 %s (%d B, totalsize OK)\n trl  md5 %s (%d B)"
          % (md5(kernel), md5(dtb), DTB_SIZE, md5(trailer), len(trailer)))

    # ---- repack the initramfs -------------------------------------------
    raw = gzip.decompress(open(RD_IN, "rb").read())
    ents, consumed = C.parse(raw)
    assert raw[consumed:] == b"\0" * (len(raw) - consumed), "unexpected cpio tail"
    new_init = open(INIT_NEW, "rb").read()
    hit = 0
    for e in ents:
        if e.name == "init":
            e.data = new_init
            hit += 1
    assert hit == 1, "init entry not found"
    for e in ents:
        assert e.name != "init" or e.mode == 0o100775, "init mode changed"
    ps = C.emit(ents)
    ps = C.pad4_tail(ps, 512)
    gz = gzip.compress(ps, 6, mtime=0)
    open(RD_OUT, "wb").write(gz)
    print("initramfs: %d entries, cpio %d -> %d, gz %d -> %d"
          % (len(ents), len(raw), len(ps), len(gzip.decompress(open(RD_IN, "rb").read())), len(gz)))
    # re-read what we just wrote
    back = gzip.decompress(open(RD_OUT, "rb").read())
    ents2, _ = C.parse(back)
    got = [e for e in ents2 if e.name == "init"][0]
    assert got.data == new_init and got.mode == 0o100775
    assert len(ents2) == len(ents)
    print("repack verified: init %d B in ramdisk, md5 %s" % (len(got.data), md5(got.data)))

    # ---- rebuild p3 -----------------------------------------------------
    n_rd = align(KERNEL_OFF + len(kernel), 2048)
    n_dtb = align(n_rd + len(gz), 4096)
    n_trl = align(n_dtb + DTB_SIZE, 4096)
    end = n_trl + len(trailer)
    print("layout: kernel@%d ramdisk@%d dtb@%d trailer@%d end=%d / %d"
          % (KERNEL_OFF, n_rd, n_dtb, n_trl, end, P3_SIZE))
    assert end <= P3_SIZE, "does not fit in the 96 MiB partition"
    assert 0x40080000 + len(kernel) <= r_addr, "kernel still overlaps ramdisk!"
    rd_end = addr = r_addr + len(gz)
    assert addr < 0x45000000, "ramdisk would collide with the bootm load address"

    out = bytearray(P3_SIZE)
    struct.pack_into("<I", hdr, 8, len(kernel))
    struct.pack_into("<I", hdr, 16, len(gz))
    out[0:2048] = hdr
    out[KERNEL_OFF:KERNEL_OFF + len(kernel)] = kernel
    out[n_rd:n_rd + len(gz)] = gz
    out[n_dtb:n_dtb + DTB_SIZE] = dtb
    out[n_trl:n_trl + len(trailer)] = trailer
    open(P3_OUT, "wb").write(out)
    print("written %s (%d B, md5 %s)" % (P3_OUT, len(out), md5(bytes(out))))

    # ---- byte-level self check -----------------------------------------
    chk = open(P3_OUT, "rb").read()
    k_sz2, k_addr2, r_sz2, r_addr2 = struct.unpack("<4I", chk[8:24])
    assert (k_sz2, r_sz2, r_addr2) == (len(kernel), len(gz), 0x43000000)
    assert chk[2048:2048 + k_sz2] == kernel
    assert chk[n_rd:n_rd + r_sz2] == gz
    assert chk[n_dtb:n_dtb + DTB_SIZE] == dtb
    assert chk[n_trl:n_trl + len(trailer)] == trailer
    assert md5(chk[n_dtb:n_dtb + DTB_SIZE]) == md5(dtb)
    print("self-check OK; dtb totalsize still %d" % struct.unpack(">I", chk[n_dtb + 4:n_dtb + 8])[0])


if __name__ == "__main__":
    main()
