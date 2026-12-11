import struct, sys, hashlib, os

p = sys.argv[1] if len(sys.argv) > 1 else 'p3_v44_fix.img'
if not os.path.isabs(p):
    p = os.path.join(os.path.dirname(os.path.abspath(__file__)), p)
h = open(p, 'rb').read(2048)
ks, ka, rs, ra, ss, sa, ta, pg = struct.unpack('<8I', h[8:40])
print('file    ', p, os.path.getsize(p))
print('md5     ', hashlib.md5(open(p, 'rb').read()).hexdigest())
print('magic   ', h[:8])
print('kernel   size=%d (0x%X) addr=0x%08X end=0x%08X' % (ks, ks, ka, ka + ks))
print('ramdisk  size=%d (0x%X) addr=0x%08X end=0x%08X' % (rs, rs, ra, ra + rs))
print('second   size=%d addr=0x%08X' % (ss, sa))
print('tags_addr 0x%08X  page_size=%d' % (ta, pg))
print('name    ', h[48:64].split(b'\x00')[0])
gap = ra - (ka + ks)
print('kernel->ramdisk gap = %d bytes (0x%X)' % (gap, gap))
if gap < 0:
    print('!!! OVERLAP')
# DTB location per header math
dtb_off = ((rs + pg - 1) // pg) * pg + pg * 0  # placeholder
print('ramdisk occupies 0x%08X..0x%08X ; tags(0x%08X) inside ramdisk? %s' % (ra, ra + rs, ta, ra <= ta < ra + rs))
