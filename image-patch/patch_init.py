#!/usr/bin/env python3
"""Patch the Batocera initramfs init script to support the rufomaculata
(standalone MAME) squashfs as an extra overlay lowerdir from /boot/boot/."""

SRC = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/init_orig.sh"
DST = r"F:/t5241_rg_t41_v1.34_251013.zip/a527-port/v44/init_patched.sh"

init = open(SRC, newline="").read()

old = (
    "    # mount the squashfs\n"
    "    ${MOUNT_MOVE} /sysroot /overlay_root/base || return 1\n"
)
new = (
    "    # mount the squashfs\n"
    "    ${MOUNT_MOVE} /sysroot /overlay_root/base || return 1\n"
    "\n"
    "    # v44: optional standalone MAME system (rufomaculata) as extra lowerdir\n"
    '    LOWER2=""\n'
    "    if [ -e /boot_root/boot/rufomaculata ]\n"
    "    then\n"
    "        mkdir -p /overlay_root/base2\n"
    "        if mount -o ro /boot_root/boot/rufomaculata /overlay_root/base2\n"
    "        then\n"
    "            LOWER2=/overlay_root/base2:\n"
    "        fi\n"
    "    fi\n"
)
assert init.count(old) == 1, f"anchor1 count={init.count(old)}"
init = init.replace(old, new)

old2 = (
    "        mount -t $OVERLAYFS overlayfs:/overlay -o rw,noatime,"
    "lowerdir=/overlay_root/base,upperdir=/overlay_root/overlay /new_root\n"
)
new2 = (
    "        mount -t $OVERLAYFS overlayfs:/overlay -o rw,noatime,"
    "lowerdir=${LOWER2}/overlay_root/base,upperdir=/overlay_root/overlay /new_root\n"
)
assert init.count(old2) == 1, f"anchor2 count={init.count(old2)}"
init = init.replace(old2, new2)

old3 = "        lowerdirs=/overlay_root/base\n"
new3 = (
    "        lowerdirs=/overlay_root/base\n"
    '        [ -n "$LOWER2" ] && lowerdirs=${LOWER2}${lowerdirs}\n'
)
assert init.count(old3) == 1, f"anchor3 count={init.count(old3)}"
init = init.replace(old3, new3)

open(DST, "w", newline="").write(init)
print("patched OK ->", DST)
