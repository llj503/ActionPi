#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Move the backup GPT of the cloned card image to the end of the image file.

The clone is a byte copy of the 128 GB card, so its GPT still points its
alternate header at LBA 244306943 - the end of THAT card - which does not
exist inside a 15.76 GB file.  Windows treats that as a broken disk and
"repairs" it.  Here the primary header is re-pointed at the real last LBA of
the file and a matching backup header + entry array are appended.
"""
import struct, os, sys, zlib, shutil

ROOT = r'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
SRC = os.path.join(ROOT, 'a527_golden.img')
DST = os.path.join(ROOT, 'a527_v44_ready.img')


def crc32(b):
    return zlib.crc32(b) & 0xFFFFFFFF


def fix_hdr(h, hsize, my, alt, last_usable, ent_lba, ent_crc):
    struct.pack_into('<Q', h, 24, my)
    struct.pack_into('<Q', h, 32, alt)
    struct.pack_into('<Q', h, 48, last_usable)
    struct.pack_into('<Q', h, 72, ent_lba)
    struct.pack_into('<I', h, 88, ent_crc)
    tmp = bytearray(h[:hsize]); tmp[16:20] = b'\0\0\0\0'
    struct.pack_into('<I', h, 16, crc32(bytes(tmp)))
    return h


def main():
    size = os.path.getsize(SRC)
    last_lba = size // 512 - 1
    print('source  %s  %d bytes  (%d sectors, last LBA %d)' % (os.path.basename(SRC), size, size // 512, last_lba))

    with open(SRC, 'r+b') as f:
        f.seek(512); hdr = bytearray(f.read(512))
        assert hdr[:8] == b'EFI PART', 'not a GPT'
        hsize = struct.unpack_from('<I', hdr, 12)[0]
        elba, nent, esz = struct.unpack_from('<QII', hdr, 72)
        print('hdrSize=%d entriesLba=%d numEnt=%d entSize=%d' % (hsize, elba, nent, esz))
        print('old: my=%d alt=%d lastUsable=%d' % (struct.unpack_from('<Q', hdr, 24)[0],
                                                   struct.unpack_from('<Q', hdr, 32)[0],
                                                   struct.unpack_from('<Q', hdr, 48)[0]))
        f.seek(elba * 512); ent = bytearray(f.read(nent * esz))
        ent_crc = crc32(bytes(ent))
        print('entries CRC = 0x%08X' % ent_crc)

        # sanity: the last partition must end before the backup slot
        last_end = 0
        for i in range(nent):
            o = i * esz
            if ent[o:o + 16] == b'\0' * 16:
                continue
            e = struct.unpack_from('<Q', ent, o + 40)[0]
            last_end = max(last_end, e)
        print('last partition ends at LBA %d' % last_end)
        assert last_end <= last_lba - 33, 'partitions overlap the backup GPT slot'

        hdr = fix_hdr(hdr, hsize, 1, last_lba, last_lba - 33, 2, ent_crc)
        f.seek(512); f.write(hdr)

        bhdr = bytearray(hdr)
        bhdr = fix_hdr(bhdr, hsize, last_lba, 1, last_lba - 33, last_lba - 32, ent_crc)
        block = bytearray(33 * 512)
        block[0:len(ent)] = ent
        block[32 * 512:33 * 512] = bhdr
        f.seek((last_lba - 32) * 512); f.write(block)
        f.flush(); os.fsync(f.fileno())

    print('patched: primary alt=%d lastUsable=%d, backup at LBA %d..%d'
          % (last_lba, last_lba - 33, last_lba - 32, last_lba))

    # ---------------- verification ----------------
    print('\n=== verify ===')
    with open(SRC, 'rb') as f:
        f.seek(0); mbr = f.read(512)
        assert mbr[510] == 0x55 and mbr[511] == 0xAA, 'MBR sig'
        assert mbr[450] == 0xEE, 'protective entry'
        print('  MBR 55AA ok, protective 0xEE ok')
        f.seek(512); h = f.read(512)
        hs = struct.unpack_from('<I', h, 12)[0]
        st = struct.unpack_from('<I', h, 16)[0]
        t = bytearray(h[:hs]); t[16:20] = b'\0\0\0\0'
        assert st == crc32(bytes(t)), 'primary header CRC'
        my, alt, lu = struct.unpack_from('<QQQ', h, 24)[0], struct.unpack_from('<Q', h, 32)[0], struct.unpack_from('<Q', h, 48)[0]
        elba2, nent2, esz2, ecrc = struct.unpack_from('<QIII', h, 72)
        print('  primary: my=%d alt=%d lastUsable=%d numEnt=%d crc=0x%08X (ok)' % (my, alt, lu, nent2, st))
        f.seek(elba2 * 512); e2 = f.read(nent2 * esz2)
        assert crc32(e2) == ecrc, 'entries CRC'
        print('  entries CRC ok, %d entries' % nent2)
        for i in range(nent2):
            o = i * esz2
            if e2[o:o + 16] == b'\0' * 16:
                continue
            s, en = struct.unpack_from('<QQ', e2, o + 32)
            nm = e2[o + 56:o + 128].decode('utf-16-le', 'ignore').rstrip('\0')
            inside = en * 512 < size
            print('    %-14s LBA %8d..%8d  %7.1f MB  inside=%s' % (nm, s, en, (en - s + 1) * 512 / 1048576, inside))
            assert inside
        f.seek((last_lba - 32) * 512); blk = f.read(33 * 512)
        bh = blk[32 * 512:33 * 512]
        assert bh[:8] == b'EFI PART', 'backup magic'
        bmy, balt = struct.unpack_from('<Q', bh, 24)[0], struct.unpack_from('<Q', bh, 32)[0]
        belba = struct.unpack_from('<Q', bh, 72)[0]
        tb = bytearray(bh[:hs]); tb[16:20] = b'\0\0\0\0'
        assert struct.unpack_from('<I', bh, 16)[0] == crc32(bytes(tb)), 'backup CRC'
        print('  backup: my=%d alt=%d entriesLba=%d crc ok, entries identical=%s'
              % (bmy, balt, belba, blk[:len(e2)] == e2))
        assert bmy == last_lba and balt == 1

    print('\n=== md5 ===')
    import hashlib
    h = hashlib.md5()
    with open(SRC, 'rb') as f:
        while True:
            b = f.read(32 * 1024 * 1024)
            if not b:
                break
            h.update(b)
    print('  %s  %s' % (h.hexdigest(), os.path.basename(SRC)))
    print('  size %d' % os.path.getsize(SRC))

    if os.path.exists(DST):
        os.remove(DST)
    shutil.move(SRC, DST)
    print('\nrenamed -> %s' % os.path.basename(DST))


if __name__ == '__main__':
    main()
