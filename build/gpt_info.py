import struct, zlib, sys, os

p = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'worker_tf.img')
f = open(p, 'rb')

def rd(off, n):
    f.seek(off)
    return f.read(n)

mbr = rd(0, 512)
print('MBR sig %s' % mbr[510:512].hex())
for i in range(4):
    e = mbr[446 + 16*i: 446 + 16*(i+1)]
    if e[4] == 0:
        continue
    lba = struct.unpack('<I', e[8:12])[0]
    cnt = struct.unpack('<I', e[12:16])[0]
    print('  mbr[%d] type=0x%02X start=%d count=%d (%.1f MiB)' % (i, e[4], lba, cnt, cnt*512/1048576))

h = rd(512, 512)
sig, rev, hsz, hcrc, res, mylba, altlba, first, last, guid = struct.unpack('<8sIIIIQQQQ16s', h[:72])
print('GPT sig=%r rev=0x%X hsz=%d hcrc=0x%08X' % (sig, rev, hsz, hcrc))
print('  MyLBA=%d AlternateLBA=%d FirstUsable=%d LastUsable=%d' % (mylba, altlba, first, last))
print('  entries LBA=%d num=%d esz=%d ecrc=0x%08X' % struct.unpack('<QIII', h[72:92])[:1] + struct.unpack('<III', h[80:92]))
ecrc = struct.unpack('<I', h[88:92])[0]
ent = rd(1024, 128*128)
print('  entries crc calc=0x%08X  stored=0x%08X  %s' % (zlib.crc32(ent) & 0xffffffff, ecrc, 'OK' if (zlib.crc32(ent) & 0xffffffff) == ecrc else 'MISMATCH'))
hh = bytearray(h[:hsz]); hh[16:20] = b'\0\0\0\0'
calc = zlib.crc32(bytes(hh)) & 0xffffffff
print('  header crc calc=0x%08X stored=0x%08X  %s' % (calc, hcrc, 'OK' if calc == hcrc else 'MISMATCH'))

print('--- partitions ---')
for i in range(8):
    e = ent[128*i:128*(i+1)]
    if e[:16] == b'\0'*16:
        continue
    s, l = struct.unpack('<QQ', e[32:48])
    name = e[56:128].decode('utf-16-le').rstrip('\x00')
    print('  p%d  first=%d last=%d  %.0f MiB  type=%s  name=%r' % (i+1, s, l, (l-s+1)*512/1048576, e[:16].hex()[:8], name))

size = os.path.getsize(p)
print('image bytes %d  -> last LBA %d' % (size, size//512 - 1))
