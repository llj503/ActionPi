#!/usr/bin/env python3
"""Build p2_v5.bin - the U-Boot env that makes the boot VISIBLE.

Why
---
The env the device itself saved (rom_dump/p2_after.bin) proved:

  bootcmd     = setenv m1 1;saveenv;run setargs_mmc boot_normal
  setargs_mmc = setenv bootargs earlycon=... console=${console} ...
  console     = ttyAS0

`setargs_mmc` expands to `console=ttyAS0` and nothing else, while
`setargs_nand` / `setargs_nor` both append a trailing `console=tty0`.
That single missing word is why every experiment so far looked identical:
the kernel and the initramfs were talking to the UART, which is not
soldered out on this board.  The LCD only ever showed U-Boot's logo, so a
hung boot and a successful boot looked exactly the same.

`setargs_mmc` also expands `${extra}`, and `extra` is not defined.  Setting
`extra=console=tty0` therefore appends a second console= without touching a
single byte of the vendor's own command strings:

    bootargs = ... console=ttyAS0 ... console=tty0 ... panic=20

Multiple console= are all registered by the kernel; /dev/console becomes the
LAST one (tty0 = the panel).  Kernel printk, the initramfs, and Batocera's
init all become visible on the LCD.

Also replaces the broken marker
--------------------------------
`boot_normal` used `setenv m2 ${?}`.  On the card `m2` came back ABSENT,
which I previously read as "boot_normal never ran".  That inference is not
sound: if `$?` is not expanded by this U-Boot's hush, the line degenerates
to `setenv m2` == "delete m2", so an ABSENT m2 proves nothing.

Staged markers remove the ambiguity:

    boot_normal = setenv m3 1;saveenv;sunxi_flash read 45000000 boot;
                  setenv m4 1;saveenv;bootm 45000000

    m3=1  -> boot_normal was entered
    m4=1  -> sunxi_flash read returned, bootm is next
    both  -> the kernel image at 0x45000000 is what U-Boot handed over

Everything else is preserved byte for byte from the env the device saved,
so the only behavioural deltas are: one extra console=, loglevel 4 -> 7,
and the marker rewrite.
"""
import struct
import zlib

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
SRC = BASE + r"/rom_dump/p2_after.bin"      # the env the DEVICE saved (crc valid)
OUT = BASE + r"/p2_v5.bin"
BLOCK = 0x20000                             # 128 KiB per env copy

NEW = {
    b"extra":       b"console=tty0",
    b"loglevel":    b"7",
    b"boot_normal": b"setenv m3 1;saveenv;sunxi_flash read 45000000 boot;"
                    b"setenv m4 1;saveenv;bootm 45000000",
    b"bootcmd":     b"run setargs_mmc boot_normal",
}
DROP = {b"m1", b"m2"}


def main():
    raw = open(SRC, "rb").read()
    assert len(raw) == BLOCK, len(raw)
    crc_old = struct.unpack("<I", raw[:4])[0]
    flags = raw[4]
    calc_old = zlib.crc32(raw[4:]) & 0xFFFFFFFF
    print("source   : %s" % SRC)
    print("crc      : stored 0x%08x  computed 0x%08x  %s" % (
        crc_old, calc_old, "OK" if crc_old == calc_old else "MISMATCH"))
    assert crc_old == calc_old, "the source env is not self-consistent"

    pairs = [x for x in raw[5:].split(b"\0") if x]
    out = []
    seen = set()
    for kv in pairs:
        k, _, v = kv.partition(b"=")
        if k in DROP:
            print("  drop  %-12s (%s)" % (k.decode(), v.decode()[:40]))
            continue
        if k in NEW:
            print("  set   %-12s %s" % (k.decode(), NEW[k].decode()[:70]))
            out.append(k + b"=" + NEW[k])
            seen.add(k)
            continue
        out.append(kv)
    for k, v in NEW.items():
        if k not in seen:
            print("  add   %-12s %s" % (k.decode(), v.decode()[:70]))
            out.append(k + b"=" + v)

    body = b"\0".join(out) + b"\0"
    if len(body) < BLOCK - 5:
        body += b"\0" * (BLOCK - 5 - len(body))
    assert len(body) == BLOCK - 5, len(body)

    blk = bytearray(BLOCK)
    struct.pack_into("<I", blk, 0, 0)
    blk[4] = flags
    blk[5:] = body
    crc = zlib.crc32(bytes(blk[4:])) & 0xFFFFFFFF
    struct.pack_into("<I", blk, 0, crc)
    open(OUT, "wb").write(bytes(blk))

    chk = open(OUT, "rb").read()
    assert len(chk) == BLOCK
    assert struct.unpack("<I", chk[:4])[0] == zlib.crc32(chk[4:]) & 0xFFFFFFFF
    assert chk[4] == flags
    d = {kv.partition(b"=")[0]: kv.partition(b"=")[2] for kv in chk[5:].split(b"\0") if kv}
    print()
    print("vars     : %d  (was %d)" % (len(d), len(pairs)))
    for k in (b"extra", b"loglevel", b"console", b"bootcmd", b"boot_normal", b"m1", b"m2", b"m3", b"m4"):
        print("  %-12s = %s" % (k.decode(), d.get(k, b"<absent>").decode()[:90]))
    # what setargs_mmc will expand to
    sub = {b"earlycon": d[b"earlycon"], b"initcall_debug": d[b"initcall_debug"],
           b"console": d[b"console"], b"loglevel": d[b"loglevel"],
           b"mmc_root": d[b"mmc_root"], b"init": d[b"init"],
           b"partitions": d[b"partitions"], b"cma": d[b"cma"], b"snum": d[b"snum"],
           b"extra": d[b"extra"], b"rotate": d[b"rotate"],
           b"mac": b"", b"wifi_mac": b"", b"bt_mac": b"", b"selinux": b"0", b"specialstr": b""}
    tmpl = d[b"setargs_mmc"].replace(b"setenv  bootargs ", b"")
    for k, v in sub.items():
        tmpl = tmpl.replace(b"${" + k + b"}", v)
    left = [t for t in tmpl.split(b" ") if b"${" in t]
    print()
    print("bootargs that setargs_mmc will build:")
    print("  " + tmpl.decode())
    if left:
        print("  WARNING unexpanded: %r" % left)
    print()
    print("written  : %s  %d B  crc 0x%08x  md5 %s" % (
        OUT, BLOCK, struct.unpack("<I", chk[:4])[0],
        __import__("hashlib").md5(chk).hexdigest()))


if __name__ == "__main__":
    main()
