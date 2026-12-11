#!/usr/bin/env python3
"""Build a marked U-Boot environment so that one boot tells us where the chain
dies, without needing a UART.

env_t layout on this board (verified against the stock dump):
    u32 crc32          CRC over flags + data
    u8  flags          (0)
    u8  data[131067]   "k=v\0" pairs, NUL padded

The two changes:
    bootcmd    = setenv m1 1; saveenv; run setargs_nand boot_normal
    boot_normal= sunxi_flash read 45000000 boot; setenv m2 ${?}; saveenv; bootm 45000000

`saveenv` also commits the *expanded* `bootargs` (with partitions= filled in at
runtime) to p2, so one dump of the env partition afterwards reveals:

    m1 absent        -> bootcmd never executed
    m1=1, m2 absent  -> setargs_nand/boot_normal never ran
    m1=1, m2=0       -> "sunxi_flash read boot" succeeded, bootm was invoked
    m1=1, m2=1       -> the boot partition could not be read -> that is the bug
    plus the real bootargs (partitions=, root=, console=) U-Boot passes on
"""
import os
import struct
import zlib

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
STOCK_ENV = r"F:/dropbear-ssh/batocera-fix/a527-port/stock/p2_env.img"
OUT = os.path.join(BASE, "p2_marked.bin")
BLK = 0x20000
DATA_LEN = BLK - 5

NEW = {
    b"bootcmd": b"setenv m1 1;saveenv;run setargs_nand boot_normal",
    b"boot_normal": b"sunxi_flash read 45000000 boot;setenv m2 ${?};saveenv;bootm 45000000",
}


def main():
    raw = open(STOCK_ENV, "rb").read(BLK)
    crc_stored = struct.unpack("<I", raw[0:4])[0]
    calc = zlib.crc32(raw[4:]) & 0xFFFFFFFF
    print("stock env: crc 0x%08x calc 0x%08x %s  flags=%d"
          % (crc_stored, calc, "MATCH" if crc_stored == calc else "MISMATCH", raw[4]))
    assert crc_stored == calc, "stock env dump is not self-consistent"

    flags = raw[4]
    data = bytearray(raw[5:5 + DATA_LEN])
    assert data[-1] == 0

    # ---- rewrite the two variables in place -----------------------------
    text = bytes(data).split(b"\x00")
    keys = [kv.split(b"=", 1)[0] for kv in text if b"=" in kv]
    print("stock env has %d entries, %d bytes of text" % (len(keys), len(b"\x00".join(text))))

    out = []
    seen = set()
    for kv in text:
        if not kv:
            continue
        k = kv.split(b"=", 1)[0]
        if k in NEW:
            out.append(k + b"=" + NEW[k])
            seen.add(k)
            print("  %-12s -> %s" % (k.decode(), NEW[k].decode()))
        else:
            out.append(kv)
    for k, v in NEW.items():
        if k not in seen:
            out.append(k + b"=" + v)
            print("  %-12s +  %s" % (k.decode(), v.decode()))

    body = b"\x00".join(out) + b"\x00"
    assert len(body) <= DATA_LEN, "env grew too large: %d > %d" % (len(body), DATA_LEN)
    newdata = body + b"\x00" * (DATA_LEN - len(body))

    blk = bytearray(BLK)
    struct.pack_into("<I", blk, 0, 0)          # placeholder
    blk[4] = flags
    blk[5:5 + DATA_LEN] = newdata
    crc = zlib.crc32(bytes(blk[4:])) & 0xFFFFFFFF
    struct.pack_into("<I", blk, 0, crc)

    open(OUT, "wb").write(bytes(blk))
    print("\nwritten %s  %d B  crc 0x%08x" % (OUT, BLK, crc))

    # ---- re-read and decode --------------------------------------------
    chk = open(OUT, "rb").read()
    c2 = struct.unpack("<I", chk[0:4])[0]
    assert c2 == (zlib.crc32(chk[4:]) & 0xFFFFFFFF)
    d2 = chk[5:].split(b"\x00")
    got = {kv.split(b"=", 1)[0]: kv.split(b"=", 1)[1]
           for kv in d2 if b"=" in kv}
    assert got[b"bootcmd"] == NEW[b"bootcmd"]
    assert got[b"boot_normal"] == NEW[b"boot_normal"]
    assert got[b"nand_root"] == b"/dev/nand0p4"
    print("self-verify OK: crc valid, bootcmd/boot_normal replaced, %d vars total"
          % len([x for x in d2 if b"=" in x]))
    print("\nbootcmd    = %s" % got[b"bootcmd"].decode())
    print("boot_normal= %s" % got[b"boot_normal"].decode())


if __name__ == "__main__":
    main()
