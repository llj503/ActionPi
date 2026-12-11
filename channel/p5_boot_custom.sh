#!/bin/sh
# A527 Batocera v44 - S00 boot hook (called by /etc/init.d/S00bootcustom)
# Looks for the FAT32 "channel" partition (marker file A527CH) on any mmc/usb
# device, logs diagnostics there and runs extra.sh from it.
# Nothing in here is allowed to block or fail the boot.

CH_TAG=A527CH
CH=/mnt/ch

find_channel() {
    for d in /dev/mmcblk0p1 /dev/mmcblk1p1 /dev/mmcblk2p1 /dev/sda1 /dev/sdb1 ; do
        [ -b "$d" ] || continue
        if mount -t vfat -o rw,umask=000 "$d" $CH 2>/dev/null ; then
            if [ -f "$CH/$CH_TAG" ] ; then
                echo "channel on $d"
                return 0
            fi
            umount $CH 2>/dev/null
        fi
    done
    return 1
}

mkdir -p $CH
modprobe fat  >/dev/null 2>&1
modprobe vfat >/dev/null 2>&1
modprobe nls_cp437 >/dev/null 2>&1
modprobe nls_iso8859-1 >/dev/null 2>&1

(
    sleep 1
    echo "=== A527 boot-custom.sh start $(date) ==="

    if ! find_channel ; then
        echo "no channel partition found"
        mount -o remount,rw /boot 2>/dev/null
        { echo "== A527: no channel partition ==" ; date ; dmesg ; } > /boot/bootlog.txt 2>&1
        exit 0
    fi

    {
        echo "===== A527 channel boot log $(date) ====="
        echo "--- cmdline"; cat /proc/cmdline
        echo "--- blockdevs"; ls -l /dev/mmcblk* /dev/sd* 2>/dev/null
        echo "--- mounts"; cat /proc/mounts
        echo "--- dmeg"; dmesg
    } > $CH/bootlog.txt 2>&1
    sync

    if [ -f $CH/extra.sh ] ; then
        sed 's/\r$//' $CH/extra.sh > /tmp/extra.sh 2>/dev/null
        sh /tmp/extra.sh > $CH/extra.log 2>&1
        sync
    fi

    (
        sleep 45
        {
            echo "--- dmesg (t+45)"; dmesg
            echo "--- ip a"; ip a 2>&1
            echo "--- modules"; cat /proc/modules
            echo "--- es running"; pidof emulationstation batocera-es 2>&1
            echo "--- fb"; cat /sys/class/graphics/fb0/modes 2>&1
            echo "--- drm"; ls /sys/class/drm 2>&1
        } > $CH/bootlog2.txt 2>&1
        sync
    ) &
) &

exit 0
