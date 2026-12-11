import time, socket, sys, os, io

HOST = '192.168.0.26'
DEADLINE = time.time() + 30 * 60
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'device_probe.log')
CREDS = [('root', 'linux'), ('root', 'batocera'), ('root', 'emuelec')]

CMDS = [
    ('cmdline', 'cat /proc/cmdline'),
    ('uname', 'uname -a'),
    ('lsblk', 'lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT'),
    ('mounts', 'cat /proc/mounts'),
    ('version', 'cat /usr/share/batocera/batocera.version 2>/dev/null; cat /etc/os-release 2>/dev/null'),
    ('drm', 'ls -l /sys/class/drm/ 2>&1; cat /sys/class/graphics/fb0/modes 2>&1'),
    ('panel', 'dmesg | grep -iE "panel|dsi|drm|tcon|de-|backlight|pwm" | tail -60'),
    ('input', 'cat /proc/bus/input/devices'),
    ('modules', 'cat /proc/modules'),
    ('net', 'ip -4 addr; ip route'),
    ('channel', 'ls -l /mnt/ch 2>&1; echo ---; cat /mnt/ch/extra.log 2>&1'),
    ('bootlog', 'cat /mnt/ch/bootlog.txt 2>&1 | tail -80'),
    ('es', 'pgrep -a emulationstation; pgrep -a dropbear; pgrep -a Xorg; pgrep -a labwc'),
    ('dmesg_tail', 'dmesg | tail -60'),
]


def log(fh, s):
    print(s)
    fh.write(s + '\n')
    fh.flush()


def reachable(host, port=22, t=3):
    try:
        s = socket.create_connection((host, port), t)
        s.close()
        return True
    except Exception:
        return False


def main():
    fh = open(OUT, 'w', encoding='utf-8')
    log(fh, '[%s] watching %s for ssh until %s' % (
        time.strftime('%H:%M:%S'), HOST, time.strftime('%H:%M:%S', time.localtime(DEADLINE))))
    pinged = False
    while time.time() < DEADLINE:
        if not reachable(HOST, 22):
            if not pinged:
                log(fh, '[%s] no ssh yet' % time.strftime('%H:%M:%S'))
                pinged = True
            time.sleep(10)
            continue
        log(fh, '[%s] port 22 open, trying credentials' % time.strftime('%H:%M:%S'))
        try:
            import paramiko
        except ImportError:
            log(fh, 'paramiko missing')
            return 1
        for user, pwd in CREDS:
            try:
                c = paramiko.SSHClient()
                c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
                c.connect(HOST, 22, user, pwd, timeout=10, banner_timeout=20, auth_timeout=20,
                          look_for_keys=False, allow_agent=False)
            except Exception as e:
                log(fh, '  %s/%s failed: %s' % (user, pwd, e))
                continue
            log(fh, '[%s] LOGGED IN as %s/%s' % (time.strftime('%H:%M:%S'), user, pwd))
            for name, cmd in CMDS:
                try:
                    _in, out, err = c.exec_command(cmd, timeout=25)
                    data = out.read().decode('utf-8', 'replace')
                    er = err.read().decode('utf-8', 'replace')
                except Exception as e:
                    data, er = '', 'exec failed: %s' % e
                log(fh, '\n===== %s =====' % name)
                log(fh, data.rstrip())
                if er.strip():
                    log(fh, '--- stderr ---')
                    log(fh, er.rstrip())
            c.close()
            log(fh, '[%s] probe finished' % time.strftime('%H:%M:%S'))
            return 0
        time.sleep(15)
    log(fh, '[%s] timeout' % time.strftime('%H:%M:%S'))
    return 2


if __name__ == '__main__':
    sys.exit(main())
