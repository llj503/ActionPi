#!/usr/bin/env python3
"""Build a GPT that is safe for this board.

The stock Allwinner table uses NumberOfPartitionEntries = 7 (896 bytes) at
LBA 2 solely because **boot0 lives at LBA 16 / byte 0x2000**.  Writing the
spec-default 128-entry array (16384 bytes) at LBA 2 therefore overwrites the
first 9216 bytes of boot0 and bricks the card's bootability - that is exactly
what happened with gpt2_entries.bin.

This script keeps the array inside LBA 2..3 (8 entries = 1024 bytes, exactly
two sectors, ending well before LBA 16) and only fixes the two genuine
problems of the stock table:

  * alternate_lba pointed at sector 30,777,343 (the size of the 15.7 GB image)
    instead of the real last LBA of the 116.5 GiB card, which makes Linux
    refuse the whole table ("Alternate GPT header not at the end of the disk")
    and expose no /dev/mmcblkXpN nodes at all;
  * Reserved field was 1.

Partition boundaries are copied verbatim from the stock table.
"""
import os
import struct
import zlib

BASE = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44"
STOCK = os.path.join(BASE, "worker_tf_fix.img")
CARD_SECTORS = 244306944          # 125,085,155,328 bytes, the physical card

N_ENT = 8
ESZ = 128


def main():
    with open(STOCK, "rb") as f:
        mbr = bytearray(f.read(512))
        f.seek(512)
        hdr = f.read(512)
        f.seek(1024)
        old_ent = f.read(7 * ESZ)
    assert mbr[510:512] == b"\x55\xaa", "no MBR signature"
    assert hdr[:8] == b"EFI PART", "no EFI PART"

    last = CARD_SECTORS - 1
    first_usable = 73728
    backup_ent_lba = last - (N_ENT * ESZ) // 512      # last-2
    backup_hdr_lba = last
    last_usable = backup_ent_lba - 1                  # last-3
    disk_guid = hdr[56:72]

    entries = bytearray(N_ENT * ESZ)
    entries[:len(old_ent)] = old_ent
    ecrc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    # ---- protective MBR -------------------------------------------------
    # The stock Allwinner MBR is already a valid protective MBR
    # (0xEE, start 1, size 0xFFFFFFFF).  Keep it byte for byte: rewriting it
    # with size = disk_sectors-1 is equally legal but Windows keeps serving the
    # old sector back, so the read-back verify can never match.  Not worth it.
    prot = bytearray(mbr)
    assert prot[510:512] == b"\x55\xaa"
    assert prot[446 + 4] == 0xEE, "stock MBR is not protective"
    assert struct.unpack("<I", prot[446 + 8:446 + 12])[0] == 1
    print("MBR kept verbatim from stock (0xEE @1, size=0x%08X)"
          % struct.unpack("<I", prot[446 + 12:446 + 16])[0])

    def make_hdr(mylba, alt, entlba):
        h = bytearray(512)
        h[0:8] = b"EFI PART"
        struct.pack_into("<I", h, 8, 0x00010000)     # revision 1.0
        struct.pack_into("<I", h, 12, 92)            # header size
        struct.pack_into("<I", h, 20, 0)             # Reserved, must be 0
        struct.pack_into("<Q", h, 24, mylba)
        struct.pack_into("<Q", h, 32, alt)
        struct.pack_into("<Q", h, 40, first_usable)
        struct.pack_into("<Q", h, 48, last_usable)
        h[56:72] = disk_guid
        struct.pack_into("<Q", h, 72, entlba)
        struct.pack_into("<I", h, 80, N_ENT)
        struct.pack_into("<I", h, 84, ESZ)
        struct.pack_into("<I", h, 88, ecrc)
        struct.pack_into("<I", h, 16, 0)
        crc = zlib.crc32(bytes(h[:92])) & 0xFFFFFFFF
        struct.pack_into("<I", h, 16, crc)
        return h

    primary = make_hdr(1, last, 2)
    backup = make_hdr(backup_hdr_lba, 1, backup_ent_lba)

    open(os.path.join(BASE, "gpt4_mbr.bin"), "wb").write(prot)
    open(os.path.join(BASE, "gpt4_primary_hdr.bin"), "wb").write(primary)
    open(os.path.join(BASE, "gpt4_entries.bin"), "wb").write(entries)
    open(os.path.join(BASE, "gpt4_backup.bin"), "wb").write(bytes(entries) + bytes(backup))

    print("disk sectors      %d (last LBA %d)" % (CARD_SECTORS, last))
    print("entries           %d x %d = %d B = %d sectors, at LBA 2..%d"
          % (N_ENT, ESZ, len(entries), len(entries) // 512, 1 + len(entries) // 512))
    print("boot0 at LBA 16 .. untouched  (array ends at LBA %d)" % (1 + len(entries) // 512))
    print("primary  mylba=1 alt=%d entrylba=2 reserved=0 hdrcrc=0x%08X"
          % (last, struct.unpack("<I", primary[16:20])[0]))
    print("backup   mylba=%d alt=1 entrylba=%d hdrcrc=0x%08X"
          % (backup_hdr_lba, backup_ent_lba, struct.unpack("<I", backup[16:20])[0]))
    print("entries  crc=0x%08X   first_usable=%d last_usable=%d" % (ecrc, first_usable, last_usable))
    print("backup blob %d B at byte %d, ends at %d (disk %d)"
          % (len(entries) + 512, backup_ent_lba * 512,
             backup_ent_lba * 512 + len(entries) + 512, CARD_SECTORS * 512))

    # ---- self verify ----------------------------------------------------
    for name, blob, want in (("primary", primary, ecrc), ("backup", backup, ecrc)):
        h = bytearray(blob)
        crc = struct.unpack("<I", h[16:20])[0]
        struct.pack_into("<I", h, 16, 0)
        assert (zlib.crc32(bytes(h[:92])) & 0xFFFFFFFF) == crc, name + " hdr crc"
        assert struct.unpack("<I", h[88:92])[0] == want
    assert (zlib.crc32(bytes(entries)) & 0xFFFFFFFF) == ecrc
    print("self-verify OK")

    print("\npartition entries as built:")
    for i in range(N_ENT):
        e = entries[i * ESZ:(i + 1) * ESZ]
        if e[0:16] == b"\0" * 16:
            print("  %d  <empty>" % i)
            continue
        s, en = struct.unpack("<QQ", e[32:48])
        print("  %d  lba %11d..%-11d (%6.1f MiB)  %s"
              % (i, s, en, (en - s + 1) * 512 / 1048576.0,
                 e[56:128].decode("utf-16-le", "replace").rstrip("\0")))


if __name__ == "__main__":
    main()
