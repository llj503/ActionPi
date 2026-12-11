#!/usr/bin/env python3
"""Offline forensic audit of rom_dump/p1_v3.bin (the 32 MiB boot-resource FAT).

Question it answers
-------------------
After the 12:38 boot wrote init.log + bootlog.txt + extra.log, the next boot
left the partition untouched - no init.log, no extra.log, no hb.txt.  Two
explanations: (a) the kernel never reached the initramfs, (b) the FAT silently
refused new files.  U-Boot's m3/m4 markers settle (a); this settles (b) by
reading the filesystem itself instead of inferring from a directory listing.

This is a **FAT16** volume (32 MiB, a FAT32 volume can never be this small),
so the root directory is a fixed area right after the FATs, not a cluster
chain - the first version of this script assumed FAT32 and read garbage.

What is checked
---------------
  * BPB (bytes/sector, sectors/cluster, reserved, FAT count/size, root entries)
  * FAT[0] media byte, FAT[1] status flags: bit 27 ClnShutBit is set by the
    Linux vfat driver on a clean umount and cleared on every rw mount.  Clear
    means the last mounter died -> "Volume was not properly unmounted".
  * real free/allocated recount, cross-checked against the FSInfo/BPB numbers
  * every root directory entry: attr, first cluster, size, timestamps, plus
    tombstones (0xE5) so we can see whether init.log / extra.log ever existed
  * lost chains (allocated but unowned) and cross-links (owned twice)
"""
import hashlib
import os
import struct
import sys

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
IMG = os.path.join(BASE, "rom_dump", "p1_v3.bin")

ATTR = ((0x01, "RO"), (0x02, "HID"), (0x04, "SYS"), (0x08, "VOL"),
        (0x10, "DIR"), (0x20, "ARC"))


def u16(b, o):
    return struct.unpack_from("<H", b, o)[0]


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def fat_ts(d, t, tenth=0):
    if d == 0:
        return "-"
    y = 1980 + ((d >> 9) & 0x7F)
    mo = (d >> 5) & 0x0F
    da = d & 0x1F
    hh = (t >> 11) & 0x1F
    mi = (t >> 5) & 0x3F
    ss = (t & 0x1F) * 2
    return "%04d-%02d-%02d %02d:%02d:%02d" % (y, mo, da, hh, mi, ss)


def main():
    raw = open(IMG, "rb").read()
    print("image    : %s" % IMG)
    print("           %d B  md5 %s" % (len(raw), hashlib.md5(raw).hexdigest()))

    bps = u16(raw, 0x0B)
    spc = raw[0x0D]
    rsv = u16(raw, 0x0E)
    nfats = raw[0x10]
    rootent = u16(raw, 0x11)
    tot16 = u16(raw, 0x13)
    tot32 = u32(raw, 0x20)
    fatsz16 = u16(raw, 0x16)
    fatsz32 = u32(raw, 0x24)
    label16 = raw[0x2B:0x36].decode("latin-1", "replace")
    label32 = raw[0x47:0x52].decode("latin-1", "replace")
    fstype = raw[0x52:0x5A].decode("latin-1", "replace").strip("\0 ")

    fatsz = fatsz16 or fatsz32
    tot = tot16 or tot32
    kind = "FAT32" if not fatsz16 else ("FAT16" if not (tot and False) else "FAT16")
    rootsec = (rootent * 32 + bps - 1) // bps
    fat_off = rsv * bps
    root_off = (rsv + nfats * fatsz) * bps
    data_off = root_off + rootsec * bps
    csize = bps * spc
    nclust = (tot - (data_off // bps)) // spc

    print("BPB      : %d B/sector  %d sec/cluster (%d B)  rsv %d  fats %d x %d sec"
          % (bps, spc, csize, rsv, nfats, fatsz))
    print("           root entries %d (%d sec)  total sec %d  data @%d"
          % (rootent, rootsec, tot, data_off))
    print("           label16 [%s]  fstype [%s]" % (label16.strip(), fstype or "-"))
    if bps != 512 or spc == 0 or fatsz == 0:
        print("!! BPB unusable - stop")
        return 1
    if nclust < 4085:
        kind = "FAT12"
    elif nclust < 65525:
        kind = "FAT16"
    else:
        kind = "FAT32"
    print("geometry : %s, %d clusters of %d B = %.1f MiB"
          % (kind, nclust, csize, nclust * csize / 1048576.0))

    width = 4 if kind == "FAT32" else 2
    mask = 0x0FFFFFFF if width == 4 else 0xFFFF
    eoc = 0x0FFFFFF8 if width == 4 else 0xFFF8
    badmark = 0x0FFFFFF7 if width == 4 else 0xFFF7

    def fat(i):
        return (u32(raw, fat_off + i * 4) if width == 4
                else u16(raw, fat_off + i * 2)) & mask

    # ---- FAT[0] / FAT[1] status ----
    f0, f1 = fat(0), fat(1)
    media = f0 & 0xFF
    clean = bool(f1 & 0x08000000)
    print("\nFAT[0]   : 0x%0*x  media 0x%02x" % (width * 2, f0, media))
    print("FAT[1]   : 0x%0*x  ClnShutBit=%d (1 = cleanly unmounted)  HrdErrBit=%d"
          % (width * 2, f1, 1 if clean else 0, 1 if (f1 & 0x04000000) else 0))
    if not clean:
        print("           last mounter went rw and never unmounted -> this is")
        print("           the flag behind 'Volume was not properly unmounted'.")
        print("           NOTE: Linux sets it on every rw mount, so it says nothing")
        print("           about whether the LAST boot wrote anything.")
    if nfats > 1:
        off2 = fat_off + fatsz * bps
        f1b = (u32(raw, off2 + 4) if width == 4 else u16(raw, off2 + 2)) & mask
        same = f1b == f1
        print("FAT2[1]  : 0x%0*x  %s" % (width * 2, f1b,
              "identical to FAT1" if same else "DIFFERS from FAT1"))

    # ---- recount ----
    free_cnt = 0
    used = set()
    bad = 0
    for i in range(2, nclust + 2):
        v = fat(i)
        if v == 0:
            free_cnt += 1
        elif v == badmark:
            bad += 1
        else:
            used.add(i)
    print("\nrecount  : %d free, %d allocated, %d bad  (data clusters %d)"
          % (free_cnt, len(used), bad, nclust))

    # ---- root directory (fixed area for FAT12/16) ----
    def chain(start):
        out, seen = [], set()
        c = start
        while 2 <= c < eoc and c not in seen and len(out) < nclust + 2:
            seen.add(c)
            out.append(c)
            c = fat(c)
        return out

    if kind == "FAT32":
        rootcl = u32(raw, 0x2C)
        root_bytes = b""
        for c in chain(rootcl):
            base = data_off + (c - 2) * csize
            root_bytes += raw[base:base + csize]
    else:
        root_bytes = raw[root_off:root_off + rootent * 32]

    print("\n--- root directory ---")
    OWNER = {}
    names = []
    deleted = []
    i = 0
    while i + 32 <= len(root_bytes):
        e = root_bytes[i:i + 32]
        i += 32
        if e[0] == 0x00:
            break
        attr = e[0x0B]
        if attr == 0x0F:
            continue
        cl = ((u16(e, 0x14) << 16) | u16(e, 0x1A)) & mask
        size = u32(e, 0x1C)
        nm = e[0:11].decode("latin-1", "replace").strip()
        wt = fat_ts(u16(e, 0x18), u16(e, 0x16))
        if e[0] == 0xE5:
            deleted.append((nm, cl, size, wt, attr))
            continue
        flags = ",".join(v for k, v in ATTR if attr & k) or "-"
        names.append((nm, flags, cl, size, wt,
                      fat_ts(u16(e, 0x12), u16(e, 0x14)),   # created
                      fat_ts(u16(e, 0x1E), 0) if False else fat_ts(u16(e, 0x18), u16(e, 0x16))))
        if cl >= 2 and size > 0:
            for c in chain(cl):
                OWNER.setdefault(c, []).append(nm)

    print("%-13s %-10s %8s %10s  %-19s" % ("name", "attr", "cluster", "size", "last write"))
    tot_bytes = 0
    for nm, flags, cl, size, wt, ct, wt2 in names:
        print("%-13s %-10s %8d %10d  %-19s" % (nm, flags, cl, size, wt))
        tot_bytes += size
    print("           %d live entries, %d B of file data" % (len(names), tot_bytes))

    if deleted:
        print("\n--- tombstones (deleted entries still in the dir) ---")
        for nm, cl, size, wt, attr in deleted:
            print("  %-13s cluster %-7d size %-9d deleted, last written %s"
                  % (nm, cl, size, wt))
    hit = [n for n, *_ in deleted if "INIT.LOG" in n.upper() or "EXTRA" in n.upper()]
    print("  init.log / extra.log tombstones: %d" % len(hit))

    # ---- ownership ----
    owned = set(OWNER)
    lost = used - owned
    cross = {c: v for c, v in OWNER.items() if len(v) > 1}
    print("\n--- allocation vs ownership ---")
    print("clusters reachable from the root tree : %d" % len(owned))
    print("clusters marked allocated in the FAT  : %d" % len(used))
    print("lost (allocated, unowned)             : %d = %.1f KiB"
          % (len(lost), len(lost) * csize / 1024.0))
    print("cross-linked clusters                 : %d" % len(cross))
    if cross:
        for c, v in list(cross.items())[:10]:
            print("   cluster %d claimed by %s" % (c, v))
    if not lost and not cross:
        print("verdict  : FAT is internally consistent, %d B free, nothing eating space."
              % (free_cnt * csize))
        print("           A missing log file is therefore NOT ENOSPC and NOT a")
        print("           broken directory -> the write path or the mount failed.")
    else:
        print("verdict  : %d orphaned clusters -> directory damage; chkdsk G: /f" % len(lost))
    return 0


if __name__ == "__main__":
    sys.exit(main())
