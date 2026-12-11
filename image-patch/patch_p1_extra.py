#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Replace extra.sh inside the p1 FAT of a527_v44_ready.img with a new build.

The new file is smaller than the cluster run already allocated to the old one,
so the FAT does not change at all: the data is overwritten in place, the slack
is zeroed and the directory entry size is updated.  Nothing else is touched.
"""
import hashlib
import os
import struct
import sys

ROOT = r'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
IMG = os.path.join(ROOT, 'a527_v44_ready.img')
NEW = os.path.join(ROOT, 'extra_v29.sh')      # the v30 build
P1_OFF = 37748736
P1_LEN = 33554432

BPS = 512
SPC = 4
RES = 1
NFATS = 2
FATSZ = 256
ROOTENT = 512
FAT1_OFF = RES * BPS
ROOT_OFF = (RES + NFATS * FATSZ) * BPS
DATA_OFF = ROOT_OFF + ROOTENT * 32
CL = SPC * BPS


def main():
    new = open(NEW, 'rb').read()
    print('new extra.sh: %d bytes  md5 %s' % (len(new), hashlib.md5(new).hexdigest()))

    with open(IMG, 'r+b') as f:
        f.seek(P1_OFF)
        p1 = bytearray(f.read(P1_LEN))

        slot = None
        for i in range(ROOTENT):
            d = p1[ROOT_OFF + i * 32: ROOT_OFF + i * 32 + 32]
            if d[0] == 0:
                break
            if d[0] == 0xE5:
                continue
            name = d[0:8].decode('latin1').strip()
            ext = d[8:11].decode('latin1').strip()
            if name == 'EXTRA' and ext == 'SH':
                slot = i
                break
        if slot is None:
            print('!! EXTRA.SH not found in the p1 root directory')
            return 1
        base = ROOT_OFF + slot * 32
        first = struct.unpack_from('<H', p1, base + 26)[0]
        size = struct.unpack_from('<I', p1, base + 28)[0]
        print('found EXTRA.SH at dirent %d: first cluster %d, %d bytes' % (slot, first, size))

        chain = []
        c = first
        while 2 <= c < 0xFFF8:
            chain.append(c)
            c = struct.unpack_from('<H', p1, FAT1_OFF + c * 2)[0]
        cap = len(chain) * CL
        print('chain %d clusters -> capacity %d bytes' % (len(chain), cap))
        if len(new) > cap:
            print('!! new file does not fit (%d > %d) - aborting without changes' % (len(new), cap))
            return 1

        off = DATA_OFF + (first - 2) * CL
        p1[off:off + len(new)] = new
        p1[off + len(new):off + cap] = b'\0' * (cap - len(new))
        struct.pack_into('<I', p1, base + 28, len(new))
        # keep cluster high word/others untouched; refresh the write date only
        struct.pack_into('<H', p1, base + 24, ((2026 - 1980) << 9) | (11 << 5) | 30)

        f.seek(P1_OFF)
        f.write(bytes(p1))
        f.flush()
        os.fsync(f.fileno())
    print('written in place')

    # ---- verify straight back out of the image ----
    print('\n=== verify ===')
    with open(IMG, 'rb') as f:
        f.seek(P1_OFF + DATA_OFF + (first - 2) * CL)
        got = f.read(len(new))
    ok = hashlib.md5(got).hexdigest() == hashlib.md5(new).hexdigest()
    print('  data read back: %s' % ('MATCH' if ok else 'MISMATCH'))
    assert ok

    print('\n=== md5 of the whole image ===')
    h = hashlib.md5()
    with open(IMG, 'rb') as f:
        for b in iter(lambda: f.read(32 * 1024 * 1024), b''):
            h.update(b)
    print('  %s  %s  (%d bytes)' % (h.hexdigest(), os.path.basename(IMG), os.path.getsize(IMG)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
