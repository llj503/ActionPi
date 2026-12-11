#!/usr/bin/env python3
"""Build init_v3.sh: the Batocera initramfs /init, instrumented for the
A527 handheld bring-up.

Changes vs. upstream:
  P1  prologue: find the A527CH FAT32 channel, dump cmdline / partitions /
      device-tree / raw magic probes / dmesg to <channel>/init.log
  P2  do_mount(): log every attempt and its result
  P3  bound the "while root not mounted" loop (upstream loops forever, which
      is exactly what an unbootable card looks like: permanent black screen)
  P4  after the cmdline pass, fall back to scanning block devices for a
      partition that carries boot/batocera (immune to a broken GPT or a
      cmdline that points at the wrong disk)
  P5  prefer boot/batocera over boot_normal (a Batocera boot partition never
      contains /sbin/init, so this cannot change behaviour for other distros)
"""
import io, os

SRC = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/init_orig.sh"
DST = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/init_v3.sh"

init = open(SRC, newline="").read()
assert "\r\n" not in init, "init_orig.sh must stay LF"


def sub(text, old, new, tag):
    n = text.count(old)
    assert n == 1, "%s: anchor count=%d" % (tag, n)
    return text.replace(old, new)


# ---------------------------------------------------------------- P1 prologue
A1 = "mount -t devtmpfs none /dev\n\nexec < /dev/console > /dev/console 2>&1\n"
P1 = r'''mount -t devtmpfs none /dev

##### A527 bring-up instrumentation (handheld port) ####################
# Everything up to the first switch_root is invisible without a UART, so we
# keep a FAT32 partition ("channel", marker file A527CH) as a log sink.
CH_TAG=A527CH
CH=/mnt/ch
LOG=$CH/init.log
CHAN_DEV=
mkdir -p $CH /tmp /boot_root /overlay_root /sysroot

log()  { echo "[$(cut -d' ' -f1 /proc/uptime 2>/dev/null)] $*"; }
logf() { log "$*" >> $LOG 2>&1; }

chan_try() {
    [ -b "$1" ] || return 1
    mount -t vfat -o rw,umask=000 "$1" $CH 2>/dev/null || return 1
    if [ -f "$CH/$CH_TAG" ] ; then CHAN_DEV="$1"; return 0 ; fi
    umount $CH 2>/dev/null
    return 1
}
for _d in /dev/mmcblk0p1 /dev/mmcblk1p1 /dev/mmcblk2p1 /dev/sda1 \
          /dev/mmcblk0p2 /dev/mmcblk1p2 /dev/mmcblk2p2 /dev/sdb1
do
    chan_try $_d && break
done
# nothing matched the well-known names -> sweep every partition node the
# kernel actually created, whatever the disk is called on this board
if [ -z "$CHAN_DEV" ] ; then
    for _b in /sys/class/block/* ; do
        _n=$(basename $_b)
        case "$_n" in
            mmcblk[0-9]|sd[a-z]|loop*|ram*|zram*) continue ;;
        esac
        chan_try /dev/$_n && break
    done
fi

probe_at() {
    # $1 dev  $2 byte offset  $3 label
    _h=$(dd if="$1" bs=512 skip=$(( $2 / 512 )) count=1 2>/dev/null \
         | hexdump -C -n 16 2>/dev/null | head -1)
    logf "  probe $3 @$2 : $_h"
}

if [ -n "$CHAN_DEV" ] ; then
    rm -f $LOG
    logf "=== A527 initramfs probe ==="
    logf "uptime=$(cat /proc/uptime)"
    logf "channel=$CHAN_DEV  (log=$LOG)"
    logf "--- /proc/cmdline ---"
    cat /proc/cmdline >> $LOG 2>&1 ; echo >> $LOG
    logf "--- device tree ---"
    tr '\0' '\n' < /proc/device-tree/compatible >> $LOG 2>&1
    cat /proc/device-tree/model >> $LOG 2>&1 ; echo >> $LOG
    logf "--- /proc/partitions ---"
    cat /proc/partitions >> $LOG 2>&1
    logf "--- block devices ---"
    for _b in /sys/block/* ; do
        logf "  $(basename $_b) removable=$(cat $_b/removable 2>/dev/null) sectors=$(cat $_b/size 2>/dev/null)"
    done
    logf "--- raw magic probes ---"
    for _d in /dev/mmcblk0 /dev/mmcblk1 /dev/mmcblk2 /dev/sda /dev/sdb ; do
        [ -b "$_d" ] || continue
        logf " device $_d"
        probe_at $_d 0          "LBA0(mbr)"
        probe_at $_d 512        "LBA1(gpt)"
        probe_at $_d 8192       "LBA16(boot0)"
        probe_at $_d 37748736   "p1  boot-resource"
        probe_at $_d 88080384   "p3  boot"
        probe_at $_d 188743680  "p4  emusystem"
        probe_at $_d 2873098240 "p5  rootfs"
        probe_at $_d 3946840064 "p6  rootfs-data"
    done
    logf "--- /proc/mounts ---"
    cat /proc/mounts >> $LOG 2>&1
    logf "--- dmesg (until initramfs) ---"
    dmesg >> $LOG 2>&1
    sync
    logf "=== probe written ==="
else
    log "A527: no channel partition found, logging to console only"
fi

# make the VT visible if the vendor cmdline only asked for a serial console
[ -e /sys/class/vtconsole/vtcon1/bind ] && echo 1 > /sys/class/vtconsole/vtcon1/bind 2>/dev/null
#######################################################################

exec < /dev/console > /dev/console 2>&1
'''
init = sub(init, A1, P1, "P1-prologue")

# ------------------------------------------------------------- P2 do_mount()
A2 = ('do_mount() {\n'
      '    echo "do mount ${1} to /boot_root"\n'
      '    if mount -o ro "${1}"           /boot_root; then return 0; fi\n'
      '    return 1\n'
      '}\n')
P2 = ('do_mount() {\n'
      '    echo "do mount ${1} to /boot_root"\n'
      '    if mount -o ro "${1}"           /boot_root; then\n'
      '        logf "do_mount ${1} OK: $(ls /boot_root 2>/dev/null | head -8 | tr \'\\n\' \' \')"\n'
      '        return 0\n'
      '    fi\n'
      '    logf "do_mount ${1} FAILED"\n'
      '    return 1\n'
      '}\n'
      '\n'
      '# A527: find a partition that carries a Batocera squashfs, ignoring the\n'
      '# kernel cmdline completely. Survives a broken/foreign GPT and a U-Boot\n'
      '# env that still points root= at the internal eMMC.\n'
      'a527_scan_boot() {\n'
      '    for _p in /dev/mmcblk0p[0-9] /dev/mmcblk1p[0-9] /dev/mmcblk2p[0-9] \\\n'
      '              /dev/sda[0-9] /dev/sdb[0-9]\n'
      '    do\n'
      '        [ -b "$_p" ] || continue\n'
      '        mount -t vfat -o ro "$_p" /boot_root 2>/dev/null \\\n'
      '            || mount -t ext4 -o ro "$_p" /boot_root 2>/dev/null \\\n'
      '            || mount -o ro "$_p" /boot_root 2>/dev/null \\\n'
      '            || { logf "scan $_p: unmountable"; continue ; }\n'
      '        if [ -f /boot_root/boot/batocera ] ; then\n'
      '            logf "scan $_p: HAS boot/batocera ($(ls -l /boot_root/boot/batocera 2>/dev/null))"\n'
      '            return 0\n'
      '        fi\n'
      '        logf "scan $_p: no boot/batocera, top=$(ls /boot_root 2>/dev/null | head -6 | tr \'\\n\' \' \')"\n'
      '        umount /boot_root 2>/dev/null\n'
      '    done\n'
      '    return 1\n'
      '}\n')
init = sub(init, A2, P2, "P2-do_mount")

# ---------------------------------------------- P3 bound the retry loop
A3 = ("    MOUNTARG=none\n"
      "    boot_root_mounted=n\n"
      "    while [ $boot_root_mounted = n ]\n"
      "    do\n"
      "        for param in ${cmdline}\n")
P3 = ("    MOUNTARG=none\n"
      "    boot_root_mounted=n\n"
      "    _round=0\n"
      "    while [ $boot_root_mounted = n ]\n"
      "    do\n"
      "        _round=$((_round + 1))\n"
      "        if [ $_round -gt 3 ] ; then\n"
      "            logf \"cmdline pass gave up after 3 rounds (MOUNTARG=$MOUNTARG)\"\n"
      "            break\n"
      "        fi\n"
      "        logf \"do_root round $_round, candidates from cmdline\"\n"
      "        for param in ${cmdline}\n")
init = sub(init, A3, P3, "P3-loop")

# ------------------------------------- P3b fallback scan after the loop
A3b = ("            break\n"
       "            fi\n"
       "        done\n"
       "    done\n"
       "\n"
       "    # check if the normal rootfs\n")
P3b = ("            break\n"
       "            fi\n"
       "        done\n"
       "    done\n"
       "\n"
       "    # A527: cmdline did not give us a usable /boot_root -> scan raw devices\n"
       "    if [ $boot_root_mounted != y ] ; then\n"
       "        logf \"cmdline unusable, scanning block devices for boot/batocera\"\n"
       "        if a527_scan_boot ; then\n"
       "            boot_root_mounted=y\n"
       "            _round=99\n"
       "        fi\n"
       "    fi\n"
       "    logf \"boot_root_mounted=$boot_root_mounted  PARTITIONS=${PARTITIONS}  EMUSYSTEM=${EMUSYSTEM}\"\n"
       "\n"
       "    # check if the normal rootfs\n")
init = sub(init, A3b, P3b, "P3b-scan")

# ------------------------------------------------- P5 prefer batocera squashfs
A5 = ("    # check if the normal rootfs\n"
      "    if [ -x /boot_root$INIT ]\n")
P5 = ("    # check if the normal rootfs\n"
      "    if [ -e /boot_root/boot/batocera ] ; then\n"
      "        logf \"boot_root carries boot/batocera -> batocera path\"\n"
      "    elif [ -x /boot_root$INIT ]\n")
init = sub(init, A5, P5, "P5-prefer")

# --------------------------------------- P6 log the resolution + failure paths
A6 = ("    if [ ! -e \"${real_rootfs}\" ]\n"
      "    then\n"
      "        echo No rootfs device found!\n"
      "        return 1\n"
      "    fi\n")
P6 = ("    logf \"rootfs_type=${rootfs_type} real_rootfs=${real_rootfs}\"\n"
      "    if [ ! -e \"${real_rootfs}\" ]\n"
      "    then\n"
      "        echo No rootfs device found!\n"
      "        logf \"FATAL: no rootfs device found (real_rootfs=${real_rootfs})\"\n"
      "        return 1\n"
      "    fi\n")
init = sub(init, A6, P6, "P6-rootfs")

A7 = ("if ! do_root\n"
      "then\n"
      "    /sbin/getty -L ${CONSOLE_DEVICE} 115200 vt100 -n -l /bin/ash\n"
      "fi\n")
P7 = ("if ! do_root\n"
      "then\n"
      "    logf \"do_root FAILED -> dropping to shell\"\n"
      "    [ -n \"$CHAN_DEV\" ] && umount $CH 2>/dev/null\n"
      "    /sbin/getty -L ${CONSOLE_DEVICE} 115200 vt100 -n -l /bin/ash\n"
      "fi\n"
      "\n"
      "logf \"init reached the end without switch_root\"\n"
      "exec /bin/ash\n")
init = sub(init, A7, P7, "P7-end")

open(DST, "w", newline="").write(init)
print("patched OK -> %s (%d bytes)" % (DST, len(init)))
