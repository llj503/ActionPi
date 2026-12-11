#!/usr/bin/env python3
"""Fetch a file from the handheld over dropbear (no sftp/scp available).

usage:  python a527_get.py <remote> <local>

Binary safety: the remote side base64-encodes, so no CR/LF or 0x00 mangling.
"""
import base64
import os
import sys

from a527_ssh import connect


def get(c, remote, local):
    cmd = "base64 -w0 %s 2>/dev/null || echo __MISSING__" % remote
    stdin, out, err = c.exec_command(cmd, timeout=120)
    data = out.read()
    err.read()
    if b"__MISSING__" in data or not data.strip():
        print("!! cannot read %s on device" % remote)
        return 1
    raw = base64.b64decode(data.strip())
    with open(local, "wb") as f:
        f.write(raw)
    print("%s -> %s  %d bytes" % (remote, local, len(raw)))
    return 0


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    remote, local = argv
    c = connect()
    try:
        return get(c, remote, local)
    finally:
        c.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
