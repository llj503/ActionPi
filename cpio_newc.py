#!/usr/bin/env python3
"""Minimal cpio 'newc' (SVR4) reader/writer, good enough for Linux initramfs.

Round-trip is byte-exact: padding, field order and the TRAILER entry are
preserved, so we can swap a single file and keep everything else identical.
"""
import struct

MAGIC = b"070701"
HDR = 110          # 6 magic + 13 * 8 hex


class Entry:
    __slots__ = ("name", "ino", "mode", "uid", "gid", "nlink", "mtime",
                 "devmajor", "devminor", "rdevmajor", "rdevminor", "data")

    def __init__(self, **kw):
        for k in self.__slots__:
            setattr(self, k, kw.get(k))

    def __repr__(self):
        return "<Entry %s size=%d mode=%o>" % (self.name, len(self.data or b""), self.mode)


def parse(buf):
    entries = []
    off = 0
    while off + HDR <= len(buf):
        if buf[off:off + 6] != MAGIC:
            raise ValueError("bad magic at %d: %r" % (off, buf[off:off + 6]))
        f = [int(buf[off + 6 + i * 8: off + 6 + (i + 1) * 8], 16) for i in range(13)]
        (ino, mode, uid, gid, nlink, mtime, size,
         devmaj, devmin, rdevmaj, rdevmin, namesize, _chk) = f
        nstart = off + HDR
        name = buf[nstart:nstart + namesize - 1].decode("utf-8", "surrogateescape")
        # header + name padded to 4
        p = nstart + namesize
        p = (p + 3) & ~3
        data = buf[p:p + size]
        p2 = (p + size + 3) & ~3
        entries.append(Entry(name=name, ino=ino, mode=mode, uid=uid, gid=gid,
                             nlink=nlink, mtime=mtime, devmajor=devmaj,
                             devminor=devmin, rdevmajor=rdevmaj,
                             rdevminor=rdevmin, data=data))
        off = p2
        if name == "TRAILER!!!":
            break
    return entries, off


def _hdr(e, size):
    n = e.name.encode("utf-8", "surrogateescape") + b"\0"
    fields = [e.ino, e.mode, e.uid, e.gid, e.nlink, e.mtime, size,
              e.devmajor, e.devminor, e.rdevmajor, e.rdevminor, len(n), 0]
    return MAGIC + b"".join(b"%08X" % (x & 0xFFFFFFFF) for x in fields) + n


def emit(entries):
    out = bytearray()
    for e in entries:
        data = e.data or b""
        h = _hdr(e, len(data))
        out += h
        while len(out) % 4:
            out += b"\0"
        out += data
        while len(out) % 4:
            out += b"\0"
    return bytes(out)


def pad4_tail(raw, block=512):
    """initramfs images are usually padded out to a 512-byte boundary."""
    while len(raw) % block:
        raw += b"\0"
    return raw
