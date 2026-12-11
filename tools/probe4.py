import sys, paramiko
HOST=sys.argv[1] if len(sys.argv)>1 else "192.168.0.26"; PWD=sys.argv[2] if len(sys.argv)>2 else "emuelec"
CMDS=[
 ("mount vendor squashfs", "mkdir -p /tmp/v && mount -t squashfs -o loop,ro /boot/boot/vendor /tmp/v 2>&1; echo rc=$?; ls -la /tmp/v | head -40"),
 ("vendor tree", "find /tmp/v -maxdepth 4 2>/dev/null | head -80"),
 ("vendor files", "find /tmp/v -type f -exec ls -l {} \\; 2>/dev/null | head -40"),
 ("p1 bat dir", "ls -la /media/Volumn/bat 2>&1 | head -20; od -A d -t x1 /media/Volumn/magic.bin 2>&1 | head -5"),
 ("umount", "umount /tmp/v 2>&1; echo done"),
]
c=paramiko.SSHClient(); c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
c.connect(HOST,22,"root",PWD,timeout=10,banner_timeout=10,auth_timeout=10,look_for_keys=False,allow_agent=False)
for t,cmd in CMDS:
    print("\n"+"="*60+f"\n== {t}\n"+"="*60)
    _,o,e=c.exec_command(cmd,timeout=90)
    so=o.read().decode('utf-8','replace').rstrip(); se=e.read().decode('utf-8','replace').rstrip()
    print(so if so else "(空)")
    if se: print("[stderr]",se[:400])
c.close()
