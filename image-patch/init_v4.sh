#!/bin/ash

if grep -sq overlayfs /proc/filesystems
then
    OVERLAYFS=overlayfs
else
    OVERLAYFS=overlay
fi
MOUNT_MOVE="mount -n -o noatime,move"

mkdir -p /dev /sys /proc
mount -t proc  -o nodev,noexec,nosuid proc  /proc
mount -t sysfs -o nodev,noexec,nosuid sysfs /sys
mount -t devtmpfs none /dev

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

# Show frame-buffer cursor
show_cursor() {
    echo -en "\033[?25h"

    # show cursor
    if [ -f /sys/devices/virtual/graphics/fbcon/cursor_blink ]
    then
        echo 1 > /sys/devices/virtual/graphics/fbcon/cursor_blink
    fi
}

# Hide frame-buffer cursor
hide_cursor() {
    echo -en "\033[?25l"

    if [ -f /sys/devices/virtual/graphics/fbcon/cursor_blink ]
    then
        echo 0 > /sys/devices/virtual/graphics/fbcon/cursor_blink
    fi
}

boot_normal() {
    local fs
    if [ -x "/boot_root$INIT" ]
    then
        fs="$(grep \"/boot_root\>\" /proc/mounts | grep -o squashfs)"
        if [ x"$fs" != x"squashfs" ]
        then
            mount -orw,noatime,remount /boot_root
        fi
        ${MOUNT_MOVE} /proc /boot_root/proc
        ${MOUNT_MOVE} /sys /boot_root/sys
        ${MOUNT_MOVE} /dev /boot_root/dev
        echo "Try to run init process: $INIT"
        exec switch_root /boot_root $INIT
    fi
}

boot_batocera() {
    local real_rootfs="$1"
    local lowerdirs

    mkdir -p /new_root
    # update the squashfs
    if [ -e /boot_root/boot/batocera.update ]
    then
        mount -o remount,rw /boot_root || return 1
        mv /boot_root/boot/batocera.update /boot_root/boot/batocera || return 1
        # remove the overlay when updating
        if [ -e /boot_root/boot/overlay ]
        then
            mv /boot_root/boot/overlay /boot_root/boot/overlay.old      || return 1
        fi
        mount -o remount,ro /boot_root || return 1
    fi

    # create an overlay on memory
    mount -t tmpfs -o size=128M tmpfs /overlay_root || return 1
    mkdir /overlay_root/base /overlay_root/overlay /overlay_root/vendor /overlay_root/work /overlay_root/saved || return 1

    # fill the overlay with the stored one
    if [ -f /boot_root/boot/overlay ]
    then
        # the mount can fail if the fs was open in write and not correctly closed
        if mount -o ro /boot_root/boot/overlay /overlay_root/saved
        then
            cp -fRp /overlay_root/saved/* /overlay_root/overlay/ || return 1
            umount /overlay_root/saved                         || return 1
        fi
    fi

    # mount the squashfs
    ${MOUNT_MOVE} /sysroot /overlay_root/base || return 1

    if [ "$OVERLAYFS" = "overlayfs" ]
    then
        if [ -e /boot_root/boot/vendor ]
        then
            if mount /boot_root/boot/vendor /overlay_root/vendor
            then
                cp -fRp /overlay_root/vendor/* /overlay_root/overlay/ || return 1
                umount /overlay_root/vendor                         || return 1
            fi
        fi
        mount -t $OVERLAYFS overlayfs:/overlay -o rw,noatime,lowerdir=/overlay_root/base,upperdir=/overlay_root/overlay /new_root
    else
        lowerdirs=/overlay_root/base
        if [ -e /boot_root/boot/vendor ]
        then
            if mount /boot_root/boot/vendor /overlay_root/vendor
            then
                lowerdirs=/overlay_root/vendor:${lowerdirs}
            fi
        fi
        mount -t $OVERLAYFS overlayfs:/overlay -o rw,noatime,lowerdir="${lowerdirs}",upperdir=/overlay_root/overlay,workdir=/overlay_root/work /new_root
    fi
    # mount the future root in read write
    if [ $? != 0 ]
    then
        # mount only as squashfs, no overlay (xu4 doesn't support overlayfs)
        ${MOUNT_MOVE} /overlay_root/base /new_root || return 1
    fi

    # moving current mounts
    ${MOUNT_MOVE} /boot_root    /new_root/boot    || return 1
    ${MOUNT_MOVE} /overlay_root /new_root/overlay || return 1
    ${MOUNT_MOVE} /sys  	    /new_root/sys  	 || return 1
    ${MOUNT_MOVE} /proc 	    /new_root/proc 	 || return 1
    ${MOUNT_MOVE} /dev  	    /new_root/dev  	 || return 1

    # switch to the new root
    echo Try to run batocera init: $INIT
    exec switch_root /new_root $INIT
    return 1
}

boot_rocknix() {
    local real_rootfs="$1"
    local userdata="$2"
    LIVE="no"

    mkdir -p /sysroot /storage
    # /boot_root as /flash

    echo "Mounting storage"

    if [ "${LIVE}" = "yes" -o -z "${userdata}" ]
    then
        # mount tmpfs and exit early. disk=xx is not allowed in live mode
        mount -t tmpfs none /storage
    else
        if [ -f /boot_root/mount-storage.sh ]
        then
            . /boot_root/mount-storage.sh
        else
            mount -o rw,noatime "${userdata}" /storage
        fi
    fi

    # mount the squashfs
    mount -o ro "${real_rootfs}" /sysroot || return 1

    if [ -f /boot_root/post-sysroot.sh ]
    then
        . /boot_root/post-sysroot.sh
    fi

    ${MOUNT_MOVE} /boot_root /sysroot/flash
    ${MOUNT_MOVE} /storage /sysroot/storage

    ${MOUNT_MOVE} /dev /sysroot/dev
    ${MOUNT_MOVE} /proc /sysroot/proc
    ${MOUNT_MOVE} /sys /sysroot/sys

    if [ -f /sysroot/storage/.please_resize_me ]
    then
        INIT_UNIT="--unit=fs-resize.target"
    elif [ -f /sysroot/storage/.cache/reset_oe -o -f /sysroot/storage/.cache/reset_xbmc ]
    then
        INIT_UNIT="--unit=factory-reset.target"
    elif [ -f "${BACKUP_FILE}" ]
    then
        INIT_UNIT="--unit=backup-restore.target"
    fi

    # switch to the new root
    echo Try to run rocknix init: $INIT
    exec switch_root /sysroot $INIT ${INIT_ARGS} ${INIT_UNIT}
    return 1
}

do_mount() {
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

do_root() {
    local roofs_type
    local real_rootfs
    local userdata

    mkdir -p /boot_root /overlay_root /sysroot || return 1

    # read the parameters
    read -r cmdline < /proc/cmdline

    # how many times to retry before moving on to the next dev/label/uuid
    devretry=5
    for param in ${cmdline}
    do
        case ${param} in
            devretry=*) devretry=${param#devretry=};;
        esac
    done

    MOUNTARG=none
    boot_root_mounted=n
    _round=0

    # A527: the vendor env boots with root=${nand_root} = internal eMMC.
    # A removable disk that carries boot/batocera must win.
    logf "trying removable media before the cmdline"
    if a527_scan_removable ; then
        boot_root_mounted=y
        logf "boot_root = $A527_BOOT_DEV (removable)"
    fi

    while [ $boot_root_mounted = n ]
    do
        _round=$((_round + 1))
        if [ $_round -gt 3 ] ; then
            logf "cmdline pass gave up after 3 rounds (MOUNTARG=$MOUNTARG)"
            break
        fi
        logf "do_root round $_round, candidates from cmdline"
        for param in ${cmdline}
        do
            case ${param} in
                dev=*)      MOUNTARG=${param#dev=};;
                root=*)     MOUNTARG=${param#root=};;
                label=*)    MOUNTARG=LABEL=${param#label=};;
                uuid=*)     MOUNTARG=UUID=${param#uuid=};;
                *)          continue;;
            esac
            for i in $(seq $devretry)
            do
                if do_mount "${MOUNTARG}"
                then
                    echo "Mounted ${MOUNTARG} as /boot_root"
                    boot_root_mounted=y
                    break
                fi
                echo "Waiting for the root device ${MOUNTARG}"
                sleep 1
            done
            if [ $boot_root_mounted = y ]
            then
                break
            fi
        done
    done

    if [ $boot_root_mounted != y ] ; then
        logf "cmdline unusable, scanning every disk"
        if a527_scan_all ; then
            boot_root_mounted=y
        fi
    fi
    logf "boot_root_mounted=$boot_root_mounted  dev=$A527_BOOT_DEV  PARTITIONS=${PARTITIONS}  EMUSYSTEM=${EMUSYSTEM}"

    # check if the normal rootfs
    if [ -e /boot_root/boot/batocera ] ; then
        logf "boot_root carries boot/batocera -> batocera path"
    elif [ -x /boot_root$INIT ]
    then
        boot_normal
        return $?
    fi
    rootfs_type=
    real_rootfs=
    if [ -n "${EMUSYSTEM}" ]
    then
        # do override
        rootfs_type=auto
        real_rootfs="${EMUSYSTEM}"
    else
        # try batocera
        if [ -e /boot_root/boot/batocera ]
        then
            rootfs_type=batocera
            real_rootfs=/boot_root/boot/batocera
        else
            # try ROCKNIX
            if [ -e /boot_root/SYSTEM ]
            then
                rootfs_type=rocknix
                real_rootfs=/boot_root/SYSTEM
            fi
        fi
        if [ -z "${rootfs_type}" ]
        then
            for part in $(echo ${PARTITIONS} | sed 's/:/ /g')
            do
                case "${part%@*}" in
                    "batocera")
                        rootfs_type=batocera
                        real_rootfs=/dev/${part#*@}
                        break
                        ;;
                    "rocknix")
                        rootfs_type=rocknix
                        real_rootfs=/dev/${part#*@}
                        break
                        ;;
                    "emusystem")
                        rootfs_type=auto
                        real_rootfs=/dev/${part#*@}
                        break
                        ;;
                    *)
                        # skip
                        ;;
                esac
            done
        fi
    fi
    logf "rootfs_type=${rootfs_type} real_rootfs=${real_rootfs}"
    if [ ! -e "${real_rootfs}" ]
    then
        echo No rootfs device found!
        logf "FATAL: no rootfs device found (real_rootfs=${real_rootfs})"
        return 1
    fi
    echo Use rootfs device ${real_rootfs}

    mount -oro,noatime "$real_rootfs" /sysroot || return 1
    # try to guess rootfs type
    if [ "${rootfs_type}" = "auto" ]
    then
        if [ -d /sysroot/usr/share/batocera ]
        then
            rootfs_type=batocera
        elif [ -e /sysroot/usr/lib/systemd/system/rocknix.target ]
        then
            rootfs_type=rocknix
        fi
        if [ "${rootfs_type}" = "auto" ]
        then
            echo Unsupport rootfs type!
            return 1
        fi
        echo Guess rootfs type: ${rootfs_type}
    fi

    # find userdata partition
    for part in $(echo ${PARTITIONS} | sed 's/:/ /g')
    do
        case "${part%@*}" in
            "rootfs-data")
                userdata=/dev/${part#*@}
                break
                ;;
            *)
                # skip
                ;;
        esac
    done
    if [ -z "${userdata}" ] && [ -n "$A527_BOOT_DEV" ] ; then
        _u=$(echo "$A527_BOOT_DEV" | sed 's/p5$/p6/')
        if [ -n "$_u" ] && [ -b "$_u" ] ; then
            userdata="$_u"
            logf "userdata guessed from boot dev: $userdata"
        fi
    fi
    logf "userdata=${userdata}"

    case "${rootfs_type}" in
        "batocera")
            boot_batocera "/sysroot" "${userdata}"
            ;;
        "rocknix")
            boot_rocknix "/sysroot" "${userdata}"
            ;;
    esac
    return 1
}

INIT=/sbin/init
for parm in $(cat /proc/cmdline)
do
    case $parm in
        ramfs)
            RAMFS_MODE=1
            ;;
        console=*)
            CONSOLE_DEVICE=$(echo $parm | awk -F\= '{print $2}' | awk -F\, '{print $1}')
            ;;
        init=*)
            INIT=$(echo $parm | awk -F\= '{print $2}')
            ;;
        bootreason=*)
            BOOTREASON=$(echo $parm | awk -F\= '{print $2}')
            ;;
        partitions=*)
            PARTITIONS=$(echo $parm | awk -F\= '{print $2}')
            ;;
        emusystem=*)
            EMUSYSTEM=$(echo $parm | awk -F\= '{print $2}')
            ;;
    esac
done

echo "BOOTREASON: ${BOOTREASON}"
echo "INIT: ${INIT}"
echo "CONSOLE DEVICE is ${CONSOLE_DEVICE}"

if [ x"${RAMFS_MODE}" = x"1" ]
then
    /sbin/getty -L ${CONSOLE_DEVICE} 115200 vt100 -n -l /bin/ash
fi

#if [ x"${BOOTREASON}" = x"charger" ]
#then
#    exec /bin/healthd
#fi

if ! do_root
then
    logf "do_root FAILED -> dropping to shell"
    [ -n "$CHAN_DEV" ] && umount $CH 2>/dev/null
    /sbin/getty -L ${CONSOLE_DEVICE} 115200 vt100 -n -l /bin/ash
fi

logf "init reached the end without switch_root"
exec /bin/ash
