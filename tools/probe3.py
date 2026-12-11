import sys, paramiko
HOST = sys.argv[1] if len(sys.argv)>1 else "192.168.0.26"
PWD  = sys.argv[2] if len(sys.argv)>2 else "emuelec"
CMDS = [
 ("which tools", "for t in od hexdump xxd strings dd mount file; do printf '%s=' $t; command -v $t || echo MISSING; done"),
 ("batocera.board", "od -A d -t x1 -c /boot/boot/batocera.board 2>&1"),
 ("vendor head 128", "od -A d -t x1 -N 128 /boot/boot/vendor 2>&1"),
 ("vendor @128K", "dd if=/boot/boot/vendor bs=1024 skip=128 count=1 2>/dev/null | od -A d -t x1 -N 64"),
 ("vendor @256K", "dd if=/boot/boot/vendor bs=1024 skip=256 count=1 2>/dev/null | od -A d -t x1 -N 64"),
 ("vendor strings", "dd if=/boot/boot/vendor bs=1M count=8 2>/dev/null | tr -c '[:print:]' '\\n' | grep -aiE 'u-boot|U-Boot|boot0|androidboot|ANDROID|boot_type|sunxi' | head -20"),
 ("p3 head", "od -A d -t x1 -N 64 /dev/mmcblk0p3 2>&1 | head -8"),
 ("p2 head", "od -A d -t x1 -N 64 /dev/mmcblk0p2 2>&1 | head -8"),
 ("blkdev size", "for p in /dev/mmcblk0p2 /dev/mmcblk0p3 /dev/mmcblk0p4; do printf '%s ' $p; blockdev --getsize64 $p 2>/dev/null || cat /sys/class/block/$(basename $p)/size; done"),
 ("mounts", "mount | grep -E 'mmcblk|Volumn' "),
]
c = paramiko.SSHClient(); c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
c.connect(HOST, 22, "root", PWD, timeout=8, banner_timeout=8, auth_timeout=8, look_for_keys=False, allow_agent=False)
for t,cmd in CMDS:
    print("\n" + "="*60 + f"\n== {t}\n" + "="*60)
    _,o,e = c.exec_command(cmd, timeout=60)
    so = o.read().decode('utf-8','replace').rstrip()
    se = e.read().decode('utf-8','replace').rstrip()
    print(so if so else "(空)")
    if se: print("[stderr]", se[:300])
c.close()
