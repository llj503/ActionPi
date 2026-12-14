#!/bin/sh
# Knulli/A527 workaround: EmulationStation runs on SDL kmsdrm and keeps
# /dev/dri/card0 as DRM master. RetroArch's KMS/DRM video driver then cannot
# switch modes and dies with "[KMS] Error when switching mode" / "Cannot open
# video driver", so every non-PPSSPP system fails to start.
#
# Stop ES for the duration of the game and bring it back afterwards.
REAL=/userdata/system/emulatorlauncher.orig
[ -x "$REAL" ] || REAL=/usr/bin/emulatorlauncher.orig

# configgen's generators read environ['LANG'] and KeyError-crash when it is
# missing; make sure downstream (stub -> configgend -> generator) always sees one.
export LANG="${LANG:-en_US.UTF-8}"

RESTART_ES=0
if pidof emulationstation >/dev/null 2>&1; then
    RESTART_ES=1
    /etc/init.d/S31emulationstation stop >/dev/null 2>&1
    # ES sometimes ignores the graceful stop; make sure the DRM fd is released.
    if pidof emulationstation >/dev/null 2>&1; then
        killall -9 emulationstation >/dev/null 2>&1
    fi
    sleep 1
fi

"$REAL" "$@"
RC=$?

if [ "$RESTART_ES" = "1" ]; then
    setsid nohup emulationstation-standalone >/dev/null 2>&1 &
fi
exit $RC