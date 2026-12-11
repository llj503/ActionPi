#!/usr/bin/env python3
"""Assemble and analyze the Batocera v44 T527 (orangepi-4a) image.

Usage: python assemble_v44.py
 - concatenates prefix (batocera-...img.gz) + chunk_N.bin files
 - verifies total size, gunzips, parses GPT, extracts boot vfat & squashfs info
"""
import os, sys, gzip, struct, subprocess

D = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
GZ = os.path.join(D, "batocera-t527-orangepi-4a-44-20261122.img.gz")
IMG = os.path.join(D, "v44_assembled.img.gz")
TOTAL = 2332520539

def assemble():
    prefixes = sorted(
        [os.path.join(D, f) for f in os.listdir(D) if f.startswith("pre_") and f.endswith(".bin")],
        key=lambda p: int(p.split("pre_")[1].split(".")[0]),
    )
    chunks = sorted(
        [os.path.join(D, f) for f in os.listdir(D) if f.startswith("chunk_") and f.endswith(".bin")],
        key=lambda p: int(p.split("chunk_")[1].split(".")[0]),
    )
    print(f"prefix parts={len(prefixes)} chunks={len(chunks)}")
    with open(IMG, "wb") as out:
        for c in prefixes + chunks:
            print("appending", os.path.basename(c), os.path.getsize(c))
            with open(c, "rb") as f:
                while True:
                    b = f.read(1 << 22)
                    if not b: break
                    out.write(b)
    sz = os.path.getsize(IMG)
    print("img size:", sz, "expected:", TOTAL, "OK" if sz == TOTAL else "MISMATCH")
    return sz == TOTAL

def gunzip():
    out = os.path.join(D, "v44.img")
    if os.path.exists(out) and os.path.getsize(out) > 0:
        print("unpacked already:", out, os.path.getsize(out))
        return out
    print("gunzipping to", out, "...")
    with gzip.open(IMG, "rb") as f, open(out, "wb") as o:
        while True:
            b = f.read(1 << 22)
            if not b: break
            o.write(b)
    print("done:", os.path.getsize(out))
    return out

def parse_gpt(path):
    with open(path, "rb") as f:
        f.seek(512)
        hdr = f.read(92)
        sig, rev, hsz, crc, _, cur, bak, first, last, guid, pt_lba, n_parts, psz, pcrc = struct.unpack("<8sIIIIIQQQQ16sQIII", hdr[:92])
        print(f"GPT: parts={n_parts} entry_size={psz} table_lba={pt_lba}")
        f.seek(pt_lba * 512)
        for i in range(n_parts):
            e = f.read(psz)
            if e[:16] == b"\x00" * 16: continue
            tguid = e[:16]
            first, last = struct.unpack("<QQ", e[32:48])
            name = e[56:128].decode("utf-16-le").rstrip("\x00")
            print(f"  p{i+1}: name={name!r} start_lba={first} ({first*512}) end_lba={last} size={((last-first+1)*512)}")

if __name__ == "__main__":
    ok = assemble()
    if not ok:
        sys.exit("size mismatch — re-check chunks")
    img = gunzip()
    parse_gpt(img)
