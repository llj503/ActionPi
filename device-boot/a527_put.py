#!/usr/bin/env python3
"""Push a local file to the handheld over dropbear (no sftp/scp available).

usage:  python a527_put.py <local> <remote>
        python a527_put.py extra_v29.sh /mnt/ch/extra.sh

The bytes travel as the stdin of a remote `cat > file`.  Do NOT send them as a
command-line argument: this dropbear build closes the channel when the exec
string gets large (60 KB base64 chunk -> "远程主机强迫关闭了一个现有的连接").
"""
import hashlib
import os
import sys

from a527_ssh import connect, run


def md5_bytes(b):
    return hashlib.md5(b).hexdigest()


def put(c, local, remote):
    with open(local, "rb") as f:
        data = f.read()
    want = md5_bytes(data)
    tmp = remote + ".new"
    print("local   %s  %d bytes  md5 %s" % (local, len(data), want))

    stdin, out, err = c.exec_command("cat > %s; md5sum %s" % (tmp, tmp), timeout=90)
    pos = 0
    step = 16384
    while pos < len(data):
        stdin.write(data[pos:pos + step])
        stdin.flush()
        pos += step
    stdin.close()
    got = out.read().decode("utf-8", "replace").strip()
    msg = err.read().decode("utf-8", "replace").strip()
    print("remote  %s" % got)
    if msg:
        print("--stderr--\n%s" % msg)

    rmd5 = got.split()[0] if got else ""
    if rmd5 != want:
        print("!! md5 mismatch - file NOT installed")
        return 1
    print("md5 OK")
    return 0


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    local, remote = argv
    if not os.path.exists(local):
        print("!! %s not found" % local)
        return 1
    c = connect()
    try:
        rc = put(c, local, remote)
        if rc == 0:
            print("--- on device ---")
            run(c, "ls -l %s ; head -2 %s" % (remote + '.new', remote + '.new'), show_rc=False)
    finally:
        c.close()
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
