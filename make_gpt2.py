import struct, zlib, os

HERE = os.path.dirname(os.path.abspath(__file__))
DISK_SIZE = 125085155328
LAST = DISK_SIZE // 512 - 1          # 244306943

f = open(os.path.join(HERE, 'worker_tf.img'), 'rb')

# ---------------------------------------------------------------- MBR
mbr = bytearray(f.read(512))
print('MBR sig %s' % mbr[510:512].hex())
for i in range(4):
    e = mbr[446 + 16 * i: 446 + 16 * (i + 1)]
    if e[4]:
        print('  before mbr[%d] type=0x%02X start=%d count=%d' %
              (i, e[4], struct.unpack('<I', e[8:12])[0], struct.unpack('<I', e[12:16])[0]))

# one protective entry: status 0, CHS start 0x000200, type 0xEE, CHS end 0xFFFFFF,
# start LBA 1, size = disk sectors - 1 (clamped to 0xFFFFFFFF)
prot = bytearray(16)
prot[0] = 0x00
prot[1:4] = bytes((0x00, 0x02, 0x00))
prot[4] = 0xEE
prot[5:8] = bytes((0xFF, 0xFF, 0xFF))
struct.pack_into('<I', prot, 8, 1)
struct.pack_into('<I', prot, 12, min(LAST, 0xFFFFFFFF))
mbr[446:462] = prot
for i in range(1, 4):
    mbr[446 + 16 * i: 446 + 16 * (i + 1)] = b'\x00' * 16
mbr[510:512] = b'\x55\xaa'
open(os.path.join(HERE, 'gpt2_mbr.bin'), 'wb').write(bytes(mbr))
print('MBR rewritten: 0xEE start=1 size=%d (%.1f GiB)' % (min(LAST, 0xFFFFFFFF), LAST * 512 / 2**30))

# ---------------------------------------------------------------- GPT
f.seek(512)
hdr = bytearray(f.read(92))
n_ent, esz, ecrc_old = struct.unpack('<III', hdr[80:92])
f.seek(1024)
old = f.read(n_ent * esz)
f.close()
print('vendor gpt: n_ent=%d esz=%d ecrc=0x%08X  (crc over %d bytes ok=%s)' %
      (n_ent, esz, ecrc_old, len(old), (zlib.crc32(old) & 0xffffffff) == ecrc_old))

N = 128
ESZ = 128
entries = bytearray(N * ESZ)
entries[:len(old)] = old
ecrc = zlib.crc32(bytes(entries)) & 0xffffffff

first_usable = struct.unpack('<Q', hdr[40:48])[0]
last_usable = min(struct.unpack('<Q', hdr[48:56])[0], LAST - 33)

def build_hdr(mylba, altlba, entry_lba):
    h = bytearray(hdr)
    h[12:16] = struct.pack('<I', 92)
    struct.pack_into('<I', h, 20, 0)          # Reserved, MUST be zero
    struct.pack_into('<Q', h, 24, mylba)
    struct.pack_into('<Q', h, 32, altlba)
    struct.pack_into('<Q', h, 40, first_usable)
    struct.pack_into('<Q', h, 48, last_usable)
    struct.pack_into('<Q', h, 72, entry_lba)
    struct.pack_into('<I', h, 80, N)
    struct.pack_into('<I', h, 84, ESZ)
    struct.pack_into('<I', h, 88, ecrc)
    struct.pack_into('<I', h, 16, 0)
    crc = zlib.crc32(bytes(h[:92])) & 0xffffffff
    struct.pack_into('<I', h, 16, crc)
    out = bytes(h) + b'\x00' * (512 - 92)
    return out

prim = build_hdr(1, LAST, 2)
back = build_hdr(LAST, 1, LAST - 32)
open(os.path.join(HERE, 'gpt2_primary_hdr.bin'), 'wb').write(prim)
open(os.path.join(HERE, 'gpt2_entries.bin'), 'wb').write(bytes(entries))
open(os.path.join(HERE, 'gpt2_backup.bin'), 'wb').write(bytes(entries) + back)
print('written: primary hdr 512B@512, entries %dB@1024, backup %dB@%d' %
      (len(entries), len(entries) + 512, (LAST - 32) * 512))
print('ecrc=0x%08X  first_usable=%d  last_usable=%d  last=%d' % (ecrc, first_usable, last_usable, LAST))

# ---------------------------------------------------------------- self check
p = open(os.path.join(HERE, 'gpt2_primary_hdr.bin'), 'rb').read()
b = open(os.path.join(HERE, 'gpt2_backup.bin'), 'rb').read()
for name, h in (('primary ', p), ('backup  ', b[-512:])):
    hh = bytearray(h[:92]); hh[16:20] = b'\x00' * 4
    calc = zlib.crc32(bytes(hh)) & 0xffffffff
    my, alt, fu, lu = struct.unpack('<QQQQ', h[24:56])
    el, n, esz2, ec = struct.unpack('<QIII', h[72:92])
    print('%s crc %s mylba=%d alt=%d first=%d last=%d entlba=%d n=%d' %
          (name, 'OK' if calc == struct.unpack('<I', h[16:20])[0] else 'BAD', my, alt, fu, lu, el, n))
print('backup entries crc OK=%s' % ((zlib.crc32(b[:16384]) & 0xffffffff) == ecrc))
