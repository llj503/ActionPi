#!/usr/bin/env python3
"""Run shell commands on the A527 handheld over dropbear.

The handheld has no sftp/scp, so everything goes through exec_command.
usage:  python a527_ssh.py "cmd1" "cmd2" ...

A command may start with "!" to mean "do not print the exit status line".
Output is printed as-is so it can be piped or redirected.
"""
import os
import sys

import paramiko

HOST = os.environ.get("A527_HOST", "192.168.0.26")
USER = os.environ.get("A527_USER", "root")
PASS = os.environ.get("A527_PASS", "linux")
PORT = int(os.environ.get("A527_PORT", "22"))
TIMEOUT = float(os.environ.get("A527_TIMEOUT", "30"))


def connect():
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    c.connect(
        HOST,
        port=PORT,
        username=USER,
        password=PASS,
        timeout=12,
        banner_timeout=20,
        auth_timeout=20,
        look_for_keys=False,
        allow_agent=False,
    )
    return c


def run(c, cmd, show_rc=True):
    # This dropbear build does not return EOF on a channel that produced no
    # output, which makes paramiko sit in out.read() until the timeout.  So
    # every command is wrapped to print a marker - that guarantees output and
    # hands back the real exit status at the same time.
    wrapped = '{ %s\n} 2>&1; echo "__RC=$?"' % cmd
    try:
        _in, out, err = c.exec_command(wrapped, timeout=TIMEOUT)
        o = out.read().decode("utf-8", "replace")
        e = err.read().decode("utf-8", "replace")
        rc = out.channel.recv_exit_status()
    except Exception as exc:  # noqa: BLE001 - report, never crash the loop
        print("!! %s: %s: %s" % (cmd, type(exc).__name__, repr(exc)))
        return 1
    mrc = None
    lines = o.splitlines(True)
    for i in range(len(lines) - 1, -1, -1):
        s = lines[i].strip()
        if s.startswith("__RC="):
            try:
                mrc = int(s[5:])
            except ValueError:
                mrc = None
            del lines[i:]
            break
    sys.stdout.write("".join(lines))
    if e.strip():
        sys.stdout.write("--stderr--\n" + e)
    if show_rc:
        real = mrc if mrc is not None else rc
        if real != 0:
            sys.stdout.write("[rc=%d]\n" % real)
    sys.stdout.flush()
    return 0 if (mrc is None or mrc == 0) else mrc


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    try:
        c = connect()
    except Exception as exc:  # noqa: BLE001
        print("!! cannot connect to %s:%d - %s" % (HOST, PORT, exc))
        return 1
    worst = 0
    try:
        for cmd in argv:
            show = True
            if cmd.startswith("!"):
                cmd = cmd[1:]
                show = False
            rc = run(c, cmd, show)
            worst = max(worst, rc)
    finally:
        c.close()
    return worst


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
