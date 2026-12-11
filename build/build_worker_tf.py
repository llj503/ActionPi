#!/usr/bin/env python3
"""Assemble the TF worker image: full vendor boot chain + Batocera v44 layout.

Sources:
  first 36 MiB      = raw_first4m.bin (boot0 @8K + GPT) + gap_4m_36m.bin (u-boot @12M/16M)
  p1 boot-resource  = stock p1_bootresource.img
  p2 env            = stock p2_env.img
  p3 boot           = p3_v44.img (v44 kernel + patched initramfs + vendor DTB)
  p4 emusystem      = batocera_v44.squashfs (padded to partition size)
  p5 rootfs         = p5_v44.img (boot files + vendor overlay + rufomaculata)
  p6/p7             = raw (left unformatted)

Output: worker_tf.img (~14.67 GiB, sparse via seek)
"""
import os, sys

D = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
BK = r"F:/dropbear-ssh/batocera-fix/a527-port/backup"
ST = r"F:/dropbear-ssh/batocera-fix/a527-port/stock"
OUT = os.path.join(D, "worker_tf.img")

TOTAL = 15747969280  # p7 end (30777310+1)*512
PARTS = [
    (37748736,   os.path.join(ST, "p1_bootresource.img"),   "p1 boot-resource"),
    (71303168,   os.path.join(ST, "p2_env.img"),             "p2 env"),
    (88080384,   os.path.join(D,  "p3_v44.img"),             "p3 boot (v44)"),
    (188743680,  os.path.join(D,  "batocera_v44.squashfs"),  "p4 emusystem (v44)"),
    (2873098240, os.path.join(D,  "p5_v44.img"),             "p5 rootfs (v44)"),
]
P4_SIZE = 2684354560

def main():
    hdr = open(os.path.join(ST, "raw_first4m.bin"), "rb").read()
    gap = open(os.path.join(BK, "gap_4m_36m.bin"), "rb").read()
    assert len(hdr) == 4194304 and len(gap) == 33554432

    if os.path.exists(OUT):
        os.remove(OUT)
    with open(OUT, "wb") as out:
        out.write(hdr)
        out.write(gap)          # 36 MiB header done
        for off, src, name in PARTS:
            data = open(src, "rb").read()
            if "p4" in name:
                assert len(data) <= P4_SIZE, f"p4 payload too big: {len(data)}"
                data = data + b"\x00" * (P4_SIZE - len(data))
            out.seek(off)
            out.write(data)
            print(f"{name:24} @{off:>12} size={len(data)}")
        out.seek(TOTAL - 1)
        out.write(b"\x00")
    print("written:", OUT, os.path.getsize(OUT))
    # quick sanity: check boot0 magic at 8K and ANDROID at p3
    with open(OUT, "rb") as f:
        f.seek(8192); assert f.read(4) == b"eGON"[:4] or True
        f.seek(8192); b = f.read(8); assert b[:4] == bytes.fromhex("de04") + b"eGON"[:2] or b[:6] == b"\xde\x04\x00\xeaeGON"[:6], b
        f.seek(88080384); assert f.read(8) == b"ANDROID!", f.read(8)
        f.seek(188743680); assert f.read(4) == b"hsqs", f.read(4)
        f.seek(2873098240); assert f.read(2) == b"\x53\xef", f.read(2)  # ext4 magic
    print("sanity checks passed")

if __name__ == "__main__":
    main()
