#!/usr/bin/env python3
"""init_v4.sh - Batocera initramfs /init instrumented for the A527 handheld.

Changes vs. v3:
  * a partition that carries boot/batocera ON A REMOVABLE DISK now wins over
    the kernel cmdline.  The vendor env boots with root=/dev/nand0p4 (internal
    eMMC), and setargs_nand is what bootcmd actually runs, so the cmdline can
    never be trusted to point at the SD card.
  * the "no boot/batocera" dump is only used for logging, and userdata is
    guessed as p6 when the cmdline gives no partitions= list.
  * everything from v3 is kept: boot log to the A527CH FAT32 channel,
    bounded retry loop, dmesg/raw-magic probes.
"""
import os

SRC = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/init_orig.sh"
DST = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/init_v4.sh"

init = open(SRC, newline="").read()
assert "\r\n" not in init


def sub(text, old, new, tag):
    n = text.count(old)
    assert n == 1, "%s: anchor count=%d" % (tag, n)
    return text.replace(old, new)


# ---------------------------------------------------------------- P1 prologue
A1 = "mount -t devtmpfs none /dev\n\nexec < /dev/console > /dev/console 2>&1\n"
P1 = r'''mount -t devtmpfs none /dev

##### A527 bring-up instrumentation (handheld port) ####################
CH_TAG=A527CH
CH=/mnt/ch
LOG=$CH/init.log
CHAN_DEV=
A527_BOOT_DEV=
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
P2 = r'''do_mount() {
    echo "do mount ${1} to /boot_root"
    if mount -o ro "${1}"           /boot_root; then
        logf "do_mount ${1} OK: $(ls /boot_root 2>/dev/null | head -8 | tr '\n' ' ')"
        return 0
    fi
    logf "do_mount ${1} FAILED"
    return 1
}

# mount one partition read-only and check whether it carries the squashfs.
# Sets A527_BOOT_DEV and leaves it mounted on /boot_root when it does.
a527_try_part() {
    mount -t vfat -o ro "$1" /boot_root 2>/dev/null \
        || mount -t ext4 -o ro "$1" /boot_root 2>/dev/null \
        || mount -o ro "$1" /boot_root 2>/dev/null \
        || { logf "scan $1: unmountable"; return 1 ; }
    if [ -f /boot_root/boot/batocera ] ; then
        A527_BOOT_DEV="$1"
        logf "scan $1: HAS boot/batocera"
        return 0
    fi
    logf "scan $1: no boot/batocera, top=$(ls /boot_root 2>/dev/null | head -6 | tr '\n' ' ')"
    umount /boot_root 2>/dev/null
    return 1
}

# only removable disks: the SD card must win, the internal eMMC must not
a527_scan_removable() {
    for _b in /sys/block/* ; do
        _n=$(basename $_b)
        case "$_n" in loop*|ram*|zram*|dm-*|md*) continue ;; esac
        [ "$(cat $_b/removable 2>/dev/null)" = "1" ] || continue
        logf "removable disk found: $_n"
        for _p in /dev/${_n}p[0-9]* /dev/${_n}[0-9]* ; do
            [ -b "$_p" ] || continue
            a527_try_part "$_p" && return 0
        done
    done
    logf "a527_scan_removable: nothing with boot/batocera"
    return 1
}

# last resort: any disk at all
a527_scan_all() {
    for _b in /sys/block/* ; do
        _n=$(basename $_b)
        case "$_n" in loop*|ram*|zram*|dm-*|md*) continue ;; esac
        for _p in /dev/${_n}p[0-9]* /dev/${_n}[0-9]* ; do
            [ -b "$_p" ] || continue
            a527_try_part "$_p" && return 0
        done
    done
    return 1
}
'''
init = sub(init, A2, P2, "P2-do_mount")

# ------------------------------------- P3 removable scan first, then cmdline
A3 = ("    MOUNTARG=none\n"
      "    boot_root_mounted=n\n"
      "    while [ $boot_root_mounted = n ]\n"
      "    do\n"
      "        for param in ${cmdline}\n")
P3 = ("    MOUNTARG=none\n"
      "    boot_root_mounted=n\n"
      "    _round=0\n"
      "\n"
      "    # A527: the vendor env boots with root=${nand_root} = internal eMMC.\n"
      "    # A removable disk that carries boot/batocera must win.\n"
      "    logf \"trying removable media before the cmdline\"\n"
      "    if a527_scan_removable ; then\n"
      "        boot_root_mounted=y\n"
      "        logf \"boot_root = $A527_BOOT_DEV (removable)\"\n"
      "    fi\n"
      "\n"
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
       "    if [ $boot_root_mounted != y ] ; then\n"
       "        logf \"cmdline unusable, scanning every disk\"\n"
       "        if a527_scan_all ; then\n"
       "            boot_root_mounted=y\n"
       "        fi\n"
       "    fi\n"
       "    logf \"boot_root_mounted=$boot_root_mounted  dev=$A527_BOOT_DEV  PARTITIONS=${PARTITIONS}  EMUSYSTEM=${EMUSYSTEM}\"\n"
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

# ------------------------------------------- P6 userdata guess + failure logs
A6 = ('    for part in $(echo ${PARTITIONS} | sed \'s/:/ /g\')\n'
      '    do\n'
      '        case "${part%@*}" in\n'
      '            "rootfs-data")\n'
      '                userdata=/dev/${part#*@}\n'
      '                break\n'
      '                ;;\n'
      '            *)\n'
      '                # skip\n'
      '                ;;\n'
      '        esac\n'
      '    done\n')
P6 = A6 + ('    if [ -z "${userdata}" ] && [ -n "$A527_BOOT_DEV" ] ; then\n'
           '        _u=$(echo "$A527_BOOT_DEV" | sed \'s/p5$/p6/\')\n'
           '        if [ -n "$_u" ] && [ -b "$_u" ] ; then\n'
           '            userdata="$_u"\n'
           '            logf "userdata guessed from boot dev: $userdata"\n'
           '        fi\n'
           '    fi\n'
           '    logf "userdata=${userdata}"\n')
init = sub(init, A6, P6, "P6-userdata")

A7 = ("    if [ ! -e \"${real_rootfs}\" ]\n"
      "    then\n"
      "        echo No rootfs device found!\n"
      "        return 1\n"
      "    fi\n")
P7 = ("    logf \"rootfs_type=${rootfs_type} real_rootfs=${real_rootfs}\"\n"
      "    if [ ! -e \"${real_rootfs}\" ]\n"
      "    then\n"
      "        echo No rootfs device found!\n"
      "        logf \"FATAL: no rootfs device found (real_rootfs=${real_rootfs})\"\n"
      "        return 1\n"
      "    fi\n")
init = sub(init, A7, P7, "P7-rootfs")

A8 = ("if ! do_root\n"
      "then\n"
      "    /sbin/getty -L ${CONSOLE_DEVICE} 115200 vt100 -n -l /bin/ash\n"
      "fi\n")
P8 = ("if ! do_root\n"
      "then\n"
      "    logf \"do_root FAILED -> dropping to shell\"\n"
      "    [ -n \"$CHAN_DEV\" ] && umount $CH 2>/dev/null\n"
      "    /sbin/getty -L ${CONSOLE_DEVICE} 115200 vt100 -n -l /bin/ash\n"
      "fi\n"
      "\n"
      "logf \"init reached the end without switch_root\"\n"
      "exec /bin/ash\n")
init = sub(init, A8, P8, "P8-end")

open(DST, "w", newline="").write(init)
print("patched OK -> %s (%d bytes)" % (DST, len(init)))
