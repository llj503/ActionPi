import json, os, sys, hashlib, struct, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
CHUNK = 4 * 1024 * 1024

# absolute offsets on the TF card (GPT, first usable LBA 73728)
P3_OFF, P3_LEN = 88080384, 100663296
P5_OFF, P5_LEN = 2873098240, 1073741824
P6_OFF, P6_LEN = 3946840064, 11274289152

P3_SRC = 'p3_v44_fix.img'
P5_SRC = 'p5_v44b.img'
P5_BASE = 'p5_v44.img'      # what is currently on the card
P6_SRC = 'p6_share.img'

DISK_SIZE = 125085155328


def md5(b):
    return hashlib.md5(b).hexdigest()


def plan_region(name, off, length, src, mode='full', base=None):
    sp = os.path.join(HERE, src)
    fs = open(sp, 'rb')
    chunks = []
    n = length // CHUNK
    assert length % CHUNK == 0, (name, length)
    for i in range(n):
        fs.seek(i * CHUNK)
        cb = fs.read(CHUNK)
        assert len(cb) == CHUNK, (name, i)
        if mode == 'sparse' and cb.count(0) == CHUNK:
            continue
        chunks.append({'idx': i, 'md5': md5(cb)})
    fs.close()
    print('%-3s offset=%-12d len=%-12d chunks %d/%d  mode=%s  src=%s'
          % (name, off, length, len(chunks), n, mode, src))
    return {'name': name, 'offset': off, 'length': length, 'src': src,
            'mode': mode, 'chunks': chunks}


def fix_gpt():
    """Re-emit a GPT whose AlternateLBA matches the physical card."""
    src = os.path.join(HERE, 'worker_tf.img')
    f = open(src, 'rb')
    f.seek(512)
    hdr = bytearray(f.read(512))
    assert bytes(hdr[:8]) == b'EFI PART', hdr[:8]
    n_ent, esz, ecrc = struct.unpack('<III', bytes(hdr[80:92]))
    ent_lba = struct.unpack('<Q', bytes(hdr[72:80]))[0]
    f.seek(ent_lba * 512)
    entries = f.read(n_ent * esz)
    f.close()

    last = DISK_SIZE // 512 - 1
    first_usable = struct.unpack('<Q', bytes(hdr[40:48]))[0]
    last_usable = struct.unpack('<Q', bytes(hdr[48:56]))[0]
    assert ent_lba == 2, ent_lba
    assert (zlib.crc32(entries) & 0xffffffff) == ecrc, 'entries crc'

    ent_sec = (n_ent * esz + 511) // 512
    backup_ent_lba = last - ent_sec
    new_last_usable = min(last_usable, backup_ent_lba - 1)

    def build(mylba, altlba, entry_lba):
        h = bytearray(hdr)
        struct.pack_into('<Q', h, 24, mylba)
        struct.pack_into('<Q', h, 32, altlba)
        struct.pack_into('<Q', h, 40, first_usable)
        struct.pack_into('<Q', h, 48, new_last_usable)
        struct.pack_into('<Q', h, 72, entry_lba)
        struct.pack_into('<I', h, 16, 0)
        crc = zlib.crc32(bytes(h[:92])) & 0xffffffff
        struct.pack_into('<I', h, 16, crc)
        return bytes(h)

    primary = build(1, last, 2)
    backup_hdr = build(last, 1, backup_ent_lba)
    ent_pad = entries + b'\x00' * (ent_sec * 512 - len(entries))
    open(os.path.join(HERE, 'gpt_primary.bin'), 'wb').write(primary)
    open(os.path.join(HERE, 'gpt_backup.bin'), 'wb').write(ent_pad + backup_hdr)
    print('GPT fixed: lastLBA=%d  entries=%d  primary@512  backup@%d (%d B)'
          % (last, n_ent, backup_ent_lba * 512, len(ent_pad) + 512))
    return {'last_lba': last,
            'primary_off': 512, 'primary_file': 'gpt_primary.bin',
            'backup_off': backup_ent_lba * 512, 'backup_file': 'gpt_backup.bin'}


def main():
    regs = []
    regs.append(plan_region('p3', P3_OFF, P3_LEN, P3_SRC, 'full'))
    regs.append(plan_region('p5', P5_OFF, P5_LEN, P5_SRC, 'full'))
    regs.append(plan_region('p6', P6_OFF, P6_LEN, P6_SRC, 'sparse'))
    gpt = fix_gpt()
    # p6 must currently be all-zero on the card: check a few spread samples
    sp6 = os.path.join(HERE, P6_SRC)
    samples = []
    f6 = open(sp6, 'rb')
    for frac in (0.05, 0.15, 0.25, 0.40, 0.55, 0.70, 0.85, 0.97):
        off = int(P6_LEN * frac) & ~4095
        samples.append(off)
    f6.close()
    total = sum(len(r['chunks']) for r in regs) * CHUNK
    doc = {'disk_size': DISK_SIZE, 'chunk': CHUNK, 'regions': regs, 'gpt': gpt,
           'p6_zero_samples': samples, 'total_bytes': total}
    open(os.path.join(HERE, 'patch_plan.json'), 'w').write(json.dumps(doc, indent=1))
    print('p6 zero-sample offsets: %s' % samples)
    print('total to write: %.1f MiB (%d chunks)' % (total / 1048576.0, total // CHUNK))


main()
