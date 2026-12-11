#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
Build a COMPLETE, self-consistent A527 Batocera v44 image from worker_tf.img.

Three defects of worker_tf.img are fixed here:
  1. it is truncated: 30,757,752 sectors while its own GPT claims 30,777,343
  2. therefore the backup GPT is missing entirely, and the last ~10 MB of p7 too
  3. p1 does not carry the deployment payload

Output: a527_v44_full.img
  - GPT primary + entries + backup, all inside the file, all CRCs valid
  - p1 (boot-resource, FAT16) carries the 8 payload files
  - size (lastLba+1)*512 so the backup GPT really is at the end
"""
import struct, os, sys, hashlib, zlib, uuid

ROOT = r'F:\t5241_rg_t41_v1.34_251013.zip\a527-port\v44'
SRC = os.path.join(ROOT, 'worker_tf.img')
OUT = os.path.join(ROOT, 'a527_v44_full.img')
PAY = os.path.join(ROOT, 'payload')

P1_OFF = 37748736
P1_LEN = 33554432
IMG_SIZE = 15747969280

FILES = ['A527CH', '8723ds.ko', 'es_input.cfg', 'estart.on',
         'extra.sh', 'rotate.cfg', 'usbnet.off', 'wifi.cfg']

SPC = 4                      # sectors per cluster
RES = 1
NFATS = 2
ROOTENT = 512
FATSZ = 256                  # sectors per FAT
BPS = 512

FAT1_OFF = RES * BPS
ROOT_OFF = (RES + NFATS * FATSZ) * BPS
ROOT_LEN = ROOTENT * 32
DATA_OFF = ROOT_OFF + ROOT_LEN
CLUSTER_BYTES = SPC * BPS


def log(*a):
    print(*a)
    sys.stdout.flush()


def fat83(name):
    """8.3 short name, space padded"""
    if '.' in name:
        base, ext = name.rsplit('.', 1)
    else:
        base, ext = name, ''
    return base.upper().ljust(8)[:8].encode('ascii'), ext.upper().ljust(3)[:3].encode('ascii')


def inject_fat16(p1, files):
    """copy files into the FAT16 image, return list of (name, cluster, size)"""
    max_used = 1
    for c in range(2, 20000):
        if struct.unpack_from('<H', p1, FAT1_OFF + c * 2)[0]:
            max_used = c
    nxt = max_used + 1
    log('  highest cluster in use = %d -> allocating from %d' % (max_used, nxt))

    # first free root directory slot
    slot = 0
    while slot < ROOTENT and p1[ROOT_OFF + slot * 32] not in (0x00, 0xE5):
        slot += 1
    if slot >= ROOTENT:
        raise SystemExit('root directory full')

    placed = []
    for name in files:
        src = os.path.join(PAY, name)
        data = open(src, 'rb').read()
        nclust = max(1, (len(data) + CLUSTER_BYTES - 1) // CLUSTER_BYTES)
        first = nxt
        for i in range(nclust):
            cl = first + i
            val = cl + 1 if i < nclust - 1 else 0xFFFF
            struct.pack_into('<H', p1, FAT1_OFF + cl * 2, val)
            # mirror into FAT2
            struct.pack_into('<H', p1, FAT1_OFF + FATSZ * BPS + cl * 2, val)
        off = DATA_OFF + (first - 2) * CLUSTER_BYTES
        p1[off:off + len(data)] = data
        # zero the slack of the last cluster
        p1[off + len(data):off + nclust * CLUSTER_BYTES] = b'\0' * (nclust * CLUSTER_BYTES - len(data))

        b, e = fat83(name)
        d = bytearray(32)
        d[0:8] = b
        d[8:11] = e
        d[11] = 0x20                                  # archive
        dt = ((2026 - 1980) << 9) | (11 << 5) | 27    # 2026-11-27
        tm = (16 << 11) | (25 << 5) | 0               # 16:25:00
        struct.pack_into('<H', d, 14, tm)
        struct.pack_into('<H', d, 16, dt)
        struct.pack_into('<H', d, 18, dt)
        struct.pack_into('<H', d, 20, 0)              # cluster high (FAT16)
        struct.pack_into('<H', d, 22, tm)
        struct.pack_into('<H', d, 24, dt)
        struct.pack_into('<H', d, 26, first)
        struct.pack_into('<I', d, 28, len(data))
        p1[ROOT_OFF + slot * 32: ROOT_OFF + slot * 32 + 32] = d
        slot += 1
        nxt += nclust
        placed.append((name, first, len(data)))
        log('    + %-13s cluster %4d  %8d B  (%d clusters)' % (name, first, len(data), nclust))

    capacity = (P1_LEN - DATA_OFF) // CLUSTER_BYTES
    log('  clusters used up to %d of %d' % (nxt - 1, capacity + 1))
    if nxt - 1 > capacity + 1:
        raise SystemExit('!! allocation ran past the end of the 32 MB partition')

    # the vendor formatted this 32 MB partition with total32 = 262144 sectors
    # (128 MB), so every FAT driver sees a volume twice the size of the
    # partition.  Windows calls that corruption and offers to format; vfat is
    # then free to allocate clusters past the partition end, i.e. inside p2/p3.
    # Restate the true geometry: 65536 sectors -> 16247 clusters, still FAT16.
    old = struct.unpack_from('<I', p1, 32)[0]
    struct.pack_into('<H', p1, 19, 0)              # total16 = 0 (use total32)
    struct.pack_into('<I', p1, 32, P1_LEN // BPS)  # total32 = 65536 sectors
    log('  BPB total32 fixed: %d -> %d sectors (%d -> %d MB), clusters %d'
        % (old, P1_LEN // BPS, old * BPS // 1048576, P1_LEN // 1048576,
           (P1_LEN - DATA_OFF) // CLUSTER_BYTES))
    return placed


def crc32(b):
    return zlib.crc32(b) & 0xFFFFFFFF


def main():
    log('=== stage 1: read p1 and inject the payload ===')
    with open(SRC, 'rb') as f:
        f.seek(P1_OFF)
        p1 = bytearray(f.read(P1_LEN))
    placed = inject_fat16(p1, FILES)

    log('')
    log('=== stage 2: assemble the image ===')
    with open(SRC, 'rb') as f:
        f.seek(512)
        hdr = bytearray(f.read(512))
        f.seek(1024)
        ent = bytearray(f.read(128 * 7))
        f.seek(0)
        mbr = bytearray(f.read(512))

    ends = [struct.unpack_from('<Q', ent, i * 128 + 40)[0] for i in range(7)]
    p7_end = max(ends)
    last_lba = p7_end + 33
    out_size = (last_lba + 1) * 512
    log('  p7 ends at LBA %d -> new last LBA %d, image %d bytes' % (p7_end, last_lba, out_size))

    hsize = struct.unpack_from('<I', hdr, 12)[0]
    struct.pack_into('<Q', hdr, 24, 1)              # myLba
    struct.pack_into('<Q', hdr, 32, last_lba)       # altLba
    struct.pack_into('<Q', hdr, 48, last_lba - 33)  # lastUsable
    struct.pack_into('<Q', hdr, 72, 2)              # entries LBA
    struct.pack_into('<I', hdr, 88, crc32(bytes(ent[:7 * 128])))
    tmp = bytearray(hdr[:hsize]); tmp[16:20] = b'\0\0\0\0'
    struct.pack_into('<I', hdr, 16, crc32(bytes(tmp)))

    bhdr = bytearray(hdr)
    struct.pack_into('<Q', bhdr, 24, last_lba)
    struct.pack_into('<Q', bhdr, 32, 1)
    struct.pack_into('<Q', bhdr, 72, last_lba - 32)
    tmp = bytearray(bhdr[:hsize]); tmp[16:20] = b'\0\0\0\0'
    struct.pack_into('<I', bhdr, 16, crc32(bytes(tmp)))

    CH = 16 * 1024 * 1024
    written = 0
    with open(SRC, 'rb') as f, open(OUT, 'wb') as o:
        left = P1_OFF
        while left > 0:
            b = f.read(min(CH, left))
            if not b:
                break
            o.write(b); written += len(b); left -= len(b)
        o.write(p1); written += len(p1)
        f.seek(P1_OFF + P1_LEN)
        left = IMG_SIZE - (P1_OFF + P1_LEN)
        while left > 0:
            b = f.read(min(CH, left))
            if not b:
                break
            o.write(b); written += len(b); left -= len(b)
        log('  copied %d bytes from worker_tf.img' % written)
        # make sure we are exactly at last_lba-32
        cur = o.tell()
        target = (last_lba - 32) * 512
        if cur < target:
            o.write(b'\0' * (target - cur))
        elif cur > target:
            raise SystemExit('!! overflow: already at %d, backup GPT must go to %d' % (cur, target))
        block = bytearray(33 * 512)          # 32 sectors of entries + 1 sector of header
        block[0:7 * 128] = ent[:7 * 128]
        block[32 * 512:33 * 512] = bhdr
        o.write(bytes(block))
        o.flush()
        os.fsync(o.fileno())
    log('  backup GPT written at LBA %d..%d' % (last_lba - 32, last_lba))

    with open(OUT, 'r+b') as o:
        o.seek(0); o.write(mbr)
        o.seek(512); o.write(hdr)
        o.seek(1024); o.write(ent[:7 * 128])
        o.flush(); os.fsync(o.fileno())

    real = os.path.getsize(OUT)
    log('  final size = %d bytes (%d sectors)' % (real, real // 512))
    assert real == out_size, 'size mismatch %d vs %d' % (real, out_size)

    log('')
    log('=== stage 3: independent verification ===')
    v = open(OUT, 'rb')
    v.seek(0); m = v.read(512)
    assert m[510] == 0x55 and m[511] == 0xAA, 'MBR signature'
    assert m[450] == 0xEE, 'MBR protective type'
    log('  MBR: 55AA ok, protective entry 0xEE ok, startLBA=%d' % struct.unpack_from('<I', m, 454)[0])
    v.seek(512); h = v.read(512)
    assert h[:8] == b'EFI PART', 'GPT magic'
    hs = struct.unpack_from('<I', h, 12)[0]
    my, alt, fu, lu = struct.unpack_from('<QQQQ', h, 24)
    elba, nent, esz, ecrc = struct.unpack_from('<QIII', h, 72)
    st = struct.unpack_from('<I', h, 16)[0]
    t = bytearray(h[:hs]); t[16:20] = b'\0\0\0\0'
    log('  GPT hdr: my=%d alt=%d firstUsable=%d lastUsable=%d numEnt=%d' % (my, alt, fu, lu, nent))
    log('  hdrCrc stored=0x%08X calc=0x%08X %s' % (st, crc32(bytes(t)), 'OK' if st == crc32(bytes(t)) else 'BAD'))
    assert st == crc32(bytes(t))
    v.seek(elba * 512); e = v.read(nent * esz)
    log('  entCrc stored=0x%08X calc=0x%08X %s' % (ecrc, crc32(e), 'OK' if ecrc == crc32(e) else 'BAD'))
    assert ecrc == crc32(e)
    for i in range(nent):
        o = i * esz
        s, en = struct.unpack_from('<QQ', e, o + 32)
        nm = e[o + 56:o + 128].decode('utf-16-le', 'ignore').rstrip('\0')
        log('    %-14s LBA %8d..%8d   %.1f MB   inside file: %s'
            % (nm, s, en, (en - s + 1) * 512 / 1048576, 'yes' if en * 512 < real else 'NO!!'))
        assert en * 512 < real
    v.seek((last_lba - 32) * 512); b = v.read(33 * 512)
    bm = b[32 * 512:33 * 512]
    assert bm[:8] == b'EFI PART', 'backup magic'
    bmy, balt = struct.unpack_from('<QQ', bm, 24)
    t = bytearray(bm[:hs]); t[16:20] = b'\0\0\0\0'
    log('  backup GPT: my=%d alt=%d crc=%s' % (bmy, balt, 'OK' if struct.unpack_from('<I', bm, 16)[0] == crc32(bytes(t)) else 'BAD'))
    assert bmy == last_lba and balt == 1
    log('  backup entries identical to primary: %s' % (b[:7 * 128] == e[:7 * 128]))

    log('  --- p1 content check ---')
    v.seek(P1_OFF); q = v.read(P1_LEN)
    for name, first, size in placed:
        off = DATA_OFF + (first - 2) * CLUSTER_BYTES
        got = q[off:off + size]
        want = open(os.path.join(PAY, name), 'rb').read()
        log('    %-13s %8d B  md5 %s' % (name, size, 'OK' if hashlib.md5(got).hexdigest() == hashlib.md5(want).hexdigest() else 'MISMATCH'))
        assert hashlib.md5(got).hexdigest() == hashlib.md5(want).hexdigest()
    # existing logo files must still be there
    for i in range(ROOTENT):
        d = q[ROOT_OFF + i * 32: ROOT_OFF + i * 32 + 32]
        if d[0] == 0:
            break
        if d[11] == 0x20:
            nm = d[0:8].decode('latin1').strip() + ('.' + d[8:11].decode('latin1').strip() if d[8:11].strip() else '')
            log('    dir: %-14s %8d B' % (nm, struct.unpack_from('<I', d, 28)[0]))
    v.close()

    log('')
    log('=== stage 4: md5 of the finished image ===')
    h = hashlib.md5()
    with open(OUT, 'rb') as f:
        while True:
            b = f.read(32 * 1024 * 1024)
            if not b:
                break
            h.update(b)
    log('  %s  a527_v44_full.img' % h.hexdigest())
    log('  size %d bytes' % os.path.getsize(OUT))


if __name__ == '__main__':
    main()
