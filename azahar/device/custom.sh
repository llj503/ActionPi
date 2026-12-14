#!/bin/bash
nohup sh -c "dmesg -w > /userdata/system/logs/dmesg_boot_$(date +%m%d_%H%M).log 2>&1" >/dev/null 2>&1 &
# A527 onboard WiFi (RTL8723DS).
#
# Runs from S99userservices, i.e. after the display, ES and connman are up.
# Probing the SDIO bus earlier disturbs the DRM/panel bring-up and leaves
# EmulationStation on a black screen, so this deliberately runs last.
#
# The module was compiled from the 5.15.147 BSP source against this unit's own
# /proc/config.gz; Knulli's kernel has CONFIG_RTL8723DS switched off.

[ -f /boot/wifi/8723ds.ko ] || exit 0

# The AIC8800 stack binds the same SDIO function; make sure it is gone.
rmmod aic8800_fdrv 2>/dev/null
rmmod aic8800_btlpm 2>/dev/null
rmmod aic8800_bsp 2>/dev/null

[ -f /lib/firmware/rtlwifi/rtl8723defw.bin ] || \
    cp -f /boot/wifi/rtl8723defw.bin /lib/firmware/rtlwifi/ 2>/dev/null

insmod /boot/wifi/8723ds.ko 2>/dev/null

sleep 2
for i in 0 1; do
    [ -d "/sys/class/net/wlan$i" ] && iw dev "wlan$i" set power_save off 2>/dev/null
done

# PPSSPP: let configgen pick Vulkan again (PPSSPP_DISPLAY_ROTATION only works
# on the Vulkan path), then inject the in-app rotation via a wrapper.
[ -f /userdata/system/ppsspp-restore-vulkan.py ] && \
    python3 /userdata/system/ppsspp-restore-vulkan.py >/dev/null 2>&1
if [ ! -e /usr/bin/PPSSPP.bin ] && [ -x /usr/bin/PPSSPP ]; then
    mv /usr/bin/PPSSPP /usr/bin/PPSSPP.bin
fi
if [ -f /userdata/system/ppsspp-wrapper.sh ] && [ -x /usr/bin/PPSSPP.bin ]; then
    cp -f /userdata/system/ppsspp-wrapper.sh /usr/bin/PPSSPP
    chmod +x /usr/bin/PPSSPP
fi


# --- PPSSPP patched build: portrait panel (720x960) used in landscape ---
# Our build forces g_display.rotation from PPSSPP_DISPLAY_ROTATION *and* swaps the
# logical resolution to 960x720, so the Vulkan swapchain stays at the panel size
# while the UI/game are drawn rotated to fill it.
mkdir -p /usr/local/share/ppsspp
[ -e /usr/local/share/ppsspp/assets ] || ln -s /usr/share/ppsspp/PPSSPP/assets /usr/local/share/ppsspp/assets
if [ -x /userdata/system/ppsspp-patched/PPSSPP.bin ]; then
    [ -e /userdata/system/PPSSPP.bin.knulli-orig ] || cp /usr/bin/PPSSPP.bin /userdata/system/PPSSPP.bin.knulli-orig 2>/dev/null
    cp -f /userdata/system/ppsspp-patched/PPSSPP.bin /usr/bin/PPSSPP.bin
    chmod 755 /usr/bin/PPSSPP.bin
    [ -f /userdata/system/ppsspp-wrapper.sh ] && cp -f /userdata/system/ppsspp-wrapper.sh /usr/bin/PPSSPP
    chmod 755 /usr/bin/PPSSPP 2>/dev/null
fi

true

# --- PPSSPP UI font: Roboto + CJK merged (Latin + Chinese glyphs) ---
# The assets dir lives on the read-only base image, so it has to be re-copied on
# every boot; PPSSPP falls back to these copies when a font is missing.
if [ -d /userdata/system/ppsspp-fonts ]; then
    for f in Bold Regular Light Italic; do
        for d in /usr/share/ppsspp/PPSSPP/assets /usr/share/ppsspp/PPSSPP \
                 /userdata/bios/PPSSPP /userdata/bios/PPSSPP/assets; do
            [ -d "$d" ] && cp -f /userdata/system/ppsspp-fonts/Roboto_Condensed-$f.ttf "$d/Roboto_Condensed-$f.ttf" 2>/dev/null
        done
    done
fi

true

# Emulation tuning: keep CPU/GPU governors at performance.
[ -x /userdata/system/perfmode.sh ] && sh /userdata/system/perfmode.sh >/dev/null 2>&1

# --- Emulator launch wrapper: hand the DRM device from ES to the emulator ---
# ES runs on SDL kmsdrm and keeps /dev/dri/card0 as DRM master, so RetroArch's
# KMS video driver cannot switch modes ("[KMS] Error when switching mode") and
# every RetroArch-based system dies with "Cannot open video driver".
# The wrapper stops ES before the emulator starts and restarts it on exit.
if [ -f /userdata/system/emulatorlauncher-wrapper.sh ]; then
    [ -x /usr/bin/emulatorlauncher.orig ] || \
        cp -f /usr/bin/emulatorlauncher /usr/bin/emulatorlauncher.orig 2>/dev/null
    chmod 755 /usr/bin/emulatorlauncher.orig 2>/dev/null
    cp -f /userdata/system/emulatorlauncher-wrapper.sh /usr/bin/emulatorlauncher
    chmod 755 /usr/bin/emulatorlauncher
fi

# --- 3DS: force Azahar onto OpenGL ---
# configgen's azahar generator always writes graphics_api=2 (Vulkan), but SDL's
# KMSDRM backend cannot create a Vulkan surface ("Window manager subsystem 13
# not implemented"), so 3DS would die at startup. graphics_api=0 is the OpenGL
# path. /usr/bin is an overlay, so re-install the shim every boot.
if [ -x /usr/bin/azahar ] && [ ! -e /usr/bin/azahar.bin ]; then
    cp -f /usr/bin/azahar /usr/bin/azahar.bin
    chmod 755 /usr/bin/azahar.bin
fi
if [ -f /userdata/system/azahar-wrapper.sh ] && [ -x /usr/bin/azahar.bin ]; then
    cp -f /userdata/system/azahar-wrapper.sh /usr/bin/azahar
    chmod 755 /usr/bin/azahar
fi

# --- configgen: LANG KeyError fix ---
# The generators read environ['LANG'][:5] and crash (KeyError) when the launcher
# environment has no LANG, so the game never starts ("pressing A does nothing").
# /usr/lib is a volatile overlay -> re-apply the patch on every boot, then reload
# configgend (it keeps old modules imported).
for CFG in /usr/lib/python3*/site-packages/configgen; do
    [ -d "$CFG" ] || continue
    if grep -rq "environ\['LANG'\]\[:5\]" "$CFG" 2>/dev/null; then
        find "$CFG" -name '*.py' -exec sed -i "s/environ\['LANG'\]\[:5\]/environ.get('LANG', 'en_US.UTF-8')[:5]/g" {} + 2>/dev/null
        /etc/init.d/S30configgen-daemon restart >/dev/null 2>&1
    fi
done

exit 0
