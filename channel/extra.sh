#!/bin/sh
# A527 extra.sh  v11  - live channel hook, executed by /boot/boot-custom.sh
# (S00bootcustom), i.e. BEFORE /etc/init.d/S06modprobe reads /etc/modules.conf.
#
# WHY v5: the panic at t=19.3s was
#     sunxi_rfkill: exports duplicate symbol sunxi_bluetooth_set_power  (t=19.2995)
#     Oops 96000061 alignment fault in eventpoll_release_file+0x44       (t=19.3079)
#     Comm: pipewire
#     Modules linked in: snd_seq 8723ds vipcore rtw_8723ds rtw_8723d rtw_sdio rtw_core rgp_joypad
# /etc/modules.conf in the batocera v44 rootfs is:
#     snd_seq
#     bcmdhd        <-- Broadcom SDIO wifi, useless on this Realtek 8723DS board
#     vin_v4l2      <-- pulls vipcore, a vision/NPU driver, no camera here
# and our previous hook insmod'ed the vendor 8723ds.ko on top of rtw_sdio.
# Three SDIO wifi drivers + a vision driver on one SDIO function is what
# corrupted the slab; pipewire was just the first task to trip over it.
#
# So v5 does one real fix (block those modules) and otherwise only observes.
# Everything it needs is decided by flag files on this same partition, so the
# next test does not need a new p3/p5.
#
#   wifi.on          -> also modprobe rtw_8723ds (in-tree, from the v44 rootfs)
#   joypad.off       -> do not insmod rgp_joypad.ko
#   hb.off           -> no 2 s heartbeat
#
# Files written here:
#   run.log       structured script log (every line synced)
#   extra.log     written by the CALLER's redirect, not by this script
#   stage.txt     last milestone (synced)
#   hb.txt        rolling heartbeat, newest wins (synced every 2 s)
#   snapN.txt     full snapshots at t+8/14/20/26/34/45/60/90
#
# v11 adds three pieces of evidence that decide the next move:
#   drm_probe.txt     t+12, one bare modetest atomic modeset with a hard timeout
#   kms_es.log        t+40, EmulationStation itself on SDL kmsdrm (unbuffered)
#   es_forensics.txt  t+55, /proc/<pid>/stack of whatever is blocked, + dmesg
#   es_verdict.txt    written the moment ES returns or is killed
#
# v12: ES does start and does get a real GLES 3.1 context on panfrost, but the
# panel keeps the fbdev frame, so nothing it draws ever reaches the CRTC.  The
# v11 forensics sampled at uptime=64 while ES needs ~40 s just to print its
# banner, so it caught the loader, not the main loop.
#
# v13 result that changed the picture: `debugfs dri/0/state` taken while ES was
# alive shows plane[89] (CRTC DE-0) scanning out "fb=146 allocated by =
# emulationstatio", 720x960 AR24.  So ES's buffer IS on the display controller
# and the modeset path works.  What never completes is the first page flip: ES
# stops logging right after the theme is up and its main thread sleeps in
# futex_wait for ever (13 threads, 1 in ppoll, the rest futex).  `--vsync 0`
# made no difference.  A flip is completed from the display interrupt, so v13
# counts /proc/interrupts while ES is alive and then runs modetest -v, the only
# page-flip exerciser in the image.
#   es_deep_a.txt                   t+120, per-thread wchan + fdinfo + drm state
#   drm_debug.txt                   t+95, kernel DRM trace of the first swap
#   drm_modeset_test.txt            t+150, modetest -s <conn>@<crtc>:#0
#   flip_test.txt                   t+162, modetest -s <conn>@<crtc>:#0 -v
#   irq_idle.txt                    t+215, three /proc/interrupts samples

CH=/mnt/ch
LOG=$CH/run.log
VER="extra.sh v14"

# Two hard lessons from the 12:38 boot are baked in here.
#
# 1. p5_boot_custom.sh runs this script as `sh /tmp/extra.sh > $CH/extra.log 2>&1`.
#    That file descriptor is opened with truncate and keeps its OWN offset, so
#    writing to $CH/extra.log with >> from inside the script interleaved two
#    streams into one file and produced the 646-byte garbage we found.  The
#    structured log therefore goes to a NEW name (run.log) that nothing else
#    has open.  collect_log.ps1 copies every *.log/*.txt, so it is picked up.
#
# 2. When /mnt/ch fails to mount, a file-only log is invisible: the 14:08 boot
#    left NOTHING on p1 and we could not tell a mount failure from a kernel
#    that never started.  vis() writes straight to /dev/console, which is
#    tty0 -> the panel, and does not depend on any mount at all.  Those lines
#    are the one piece of evidence that survives a broken channel.
vis() { echo "### A527 $*" > /dev/console 2>/dev/null ; }

log() { echo "[extra] $*" >> $LOG 2>/dev/null ; sync ; }
stage() { echo "$*" > $CH/stage.txt 2>/dev/null ; log "STAGE $*" ; vis "stage: $*" ; }

[ -d $CH ] || mkdir -p $CH
: > $LOG 2>/dev/null
log "$VER start $(date) uptime=$(cut -d' ' -f1 /proc/uptime)"
vis "$VER alive on tty0, $(date '+%H:%M:%S')"
stage "start"

# prove the channel is writable, instead of assuming it
if touch $CH/.wtest 2>/dev/null ; then
    rm -f $CH/.wtest
    log "channel writable"
    vis "channel writable"
else
    log "CHANNEL NOT WRITABLE - file log will be empty"
    vis "CHANNEL NOT WRITABLE (no p1 log this boot)"
fi

# ======================================================= PANIC DEFUSED =======
# The stock kernel is built with CONFIG_PANIC_ON_OOPS=y and
# PANIC_ON_OOPS_VALUE=1, which is why ONE bad task (the oops in pipewire at
# t=19.3 s, eventpoll_release_file) became "Kernel panic - not syncing" and
# killed the whole boot.  With the sysctl at 0 an oops only kills the process
# that caused it, so the boot can carry on to EmulationStation.
# p2_v6 also passes panic_on_oops=0 on the cmdline; this is the copy that does
# not depend on the kernel honouring a core_param.
echo 0 > /proc/sys/kernel/panic_on_oops 2>/dev/null
log "panic_on_oops=$(cat /proc/sys/kernel/panic_on_oops 2>/dev/null) panic=$(cat /proc/sys/kernel/panic 2>/dev/null)"
# did the new cmdline actually reach the kernel?
log "cmdline: $(tr ' ' '\n' < /proc/cmdline | grep -E '^(console|panic_on_oops|module_blacklist)=' | tr '\n' ' ')"
log "loaded at t=$(cut -d' ' -f1 /proc/uptime): $(lsmod 2>/dev/null | tail -n +2 | awk '{print $1}' | tr '\n' ' ')"

# =============================================================== THE FIX ====
# must happen before S06modprobe runs, i.e. before t~19s
stage "blacklist"
mkdir -p /etc/modprobe.d
cat > /etc/modprobe.d/zz-a527.conf <<'EOF'
# A527: modules that must never load on this board
# bcmdhd   = Broadcom SDIO wifi, wrong vendor, fights rtw_sdio for the SDIO func
# vin_v4l2 = video-input stack, pulls vipcore (vision/NPU), no camera here
# 8723ds   = vendor mac80211 driver, same chip as rtw_sdio -> double bind
# sunxi_bt / sunxi_rfkill / btlpm = bluetooth, built against a different kernel
blacklist bcmdhd
blacklist vin_v4l2
blacklist vipcore
blacklist 8723ds
blacklist sunxi_bt
blacklist sunxi_rfkill
blacklist btlpm
install bcmdhd     /bin/false
install vin_v4l2   /bin/false
install vipcore    /bin/false
install 8723ds     /bin/false
install sunxi_bt   /bin/false
install sunxi_rfkill /bin/false
install btlpm      /bin/false
EOF
log "blacklist written: $(grep -c '^blacklist' /etc/modprobe.d/zz-a527.conf) entries"
# prove kmod actually honours it (must print "install /bin/false", not the module path)
for m in bcmdhd vin_v4l2 vipcore 8723ds sunxi_rfkill ; do
    log "verify $m -> $(modprobe -n -v $m 2>&1 | head -1)"
done

# belt and braces: S06modprobe reads /etc/modules.conf, so remove them there too.
# snd_seq stays - pipewire wants the ALSA sequencer.
if [ -f /etc/modules.conf ] ; then
    cp -f /etc/modules.conf /tmp/modules.conf.orig 2>/dev/null
    grep -vE '^(bcmdhd|vin_v4l2|vipcore|8723ds)[[:space:]]*$' /tmp/modules.conf.orig > /etc/modules.conf 2>/dev/null
    log "modules.conf was [$(tr '\n' ' ' < /tmp/modules.conf.orig)] now [$(tr '\n' ' ' < /etc/modules.conf)]"
fi

# ===================================================== SERVICE MASK ==========
# v8: the 08:07 boot stopped dead at S97joycond and never reached
# S99userservices.  S97joycond is:
#     echo "Starting joycond..."
#     if ! pgrep -x "joycond" > /dev/null; then
#         modprobe ledtrig-timer
#         nohup /usr/bin/joycond &>/dev/null &
#         echo "joycond started."
#     fi
# joycond pairs Nintendo Joy-Cons into a virtual pad. This board has no
# bluetooth at all (sunxi_bt/btlpm are blacklisted), so the service can only
# ever be dead weight.  And this kernel logs refcount_warn_saturate in
# next_tgid()/proc_pid_readdir() (see dmesg t=17..18), which is the exact path
# pgrep walks - so "Starting joycond..." is also the most likely place for
# the whole rcS to sit forever.
# Replaced by a no-op.  To keep the real service, create joycond.on.
if [ ! -f $CH/joycond.on ] && [ -f /etc/init.d/S97joycond ] ; then
    printf '#!/bin/sh\n# masked by a527 extra.sh v8 (no bluetooth on this board)\nexit 0\n' \
        > /etc/init.d/S97joycond 2>/dev/null && {
        chmod +x /etc/init.d/S97joycond 2>/dev/null
        log "S97joycond masked -> rcS can reach S99userservices"
        vis "S97joycond masked"
    }
fi

# ================================================ LABWC / DRM WORKAROUND ====
# v9.  The 08:31 boot finally produced /var/log/labwc.log, and it is damning:
# labwc gets all the way through libseat, the DRM backend (card0 = sunxi-drm,
# 2 CRTCs, 7 planes), EGL 1.5 on panfrost "Mali-G57 MC1", the GLES2 renderer
# and all input devices - and then STOPS, 1.679 s in, right before the first
# output commit:
#
#   00:00:01.679 [INFO] [util/env.c:9] Loading WLR_LIBINPUT_NO_DEVICES option: 1
#   <nothing>
#
# labwc is alive (ps: PID 2241, 2 s of CPU) but never creates its Wayland
# socket, so the labwc autostart never runs and EmulationStation is never
# started.  The panel freezes on whatever the console last drew.
#
# v10 tried the wlroots escape hatch (WLR_DRM_NO_ATOMIC=1) and it changed
# nothing: wlroots 0.20 deleted the non-atomic path, so the only remaining
# question is whether the vendor sunxi-drm can complete ONE atomic commit at
# all.  v11 stops trying to patch the compositor and asks the kernel directly
# (drm_probe), then runs ES on SDL's kmsdrm driver with the compositor masked.
#
# While estart.on is present S31emulationstation is replaced by a no-op, so
# labwc never starts and never races us for DRM master.  Create s31.on to keep
# the real service.
if [ -f $CH/estart.on ] && [ ! -f $CH/s31.on ] && [ -f /etc/init.d/S31emulationstation ] ; then
    cp -f /etc/init.d/S31emulationstation /tmp/S31.orig 2>/dev/null
    printf '#!/bin/sh\n# masked by a527 extra.sh v11 (kmsdrm experiment, see estart.on)\nexit 0\n' \
        > /etc/init.d/S31emulationstation 2>/dev/null && {
        chmod +x /etc/init.d/S31emulationstation 2>/dev/null
        log "S31emulationstation masked -> labwc will not start, KMS is ours alone"
        vis "S31 masked (no compositor)"
    }
fi

# ============================================================ HEARTBEAT ====
# newest-wins single file so a panic always leaves the last known state
if [ ! -f $CH/hb.off ] ; then
    (
        while : ; do
            {
                echo "uptime=$(cut -d' ' -f1 /proc/uptime)  $(date '+%H:%M:%S')"
                echo "stage=$(cat $CH/stage.txt 2>/dev/null)"
                echo "last boot.log:"
                tail -3 /var/run/boot.log 2>/dev/null
                echo "pw=$(pidof pipewire 2>/dev/null) wp=$(pidof wireplumber 2>/dev/null) es=$(pidof emulationstation 2>/dev/null)"
                echo "mem=$(free -m 2>/dev/null | sed -n '2p')"
            } > $CH/hb.tmp 2>&1
            mv $CH/hb.tmp $CH/hb.txt
            sync
            sleep 2
        done
    ) &
fi

# ============================================================ SNAPSHOTS ====
snapshot() {
    {
        echo "===== $1  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- stage: $(cat $CH/stage.txt 2>/dev/null)"
        echo "--- boot.log tail"
        tail -8 /var/run/boot.log 2>/dev/null
        echo "--- lsmod"
        lsmod 2>&1
        echo "--- pidof"
        for p in pipewire wireplumber emulationstation batocera-es connmand wpa_supplicant labwc ; do
            echo "$p = $(pidof $p 2>&1)"
        done
        echo "--- /dev/dri"
        ls -l /dev/dri 2>&1
        echo "--- drm connector status"
        for s in /sys/class/drm/card*-*/status ; do echo "$s = $(cat $s 2>/dev/null)" ; done 2>&1
        echo "--- fb0 modes"
        cat /sys/class/graphics/fb0/modes 2>&1
        echo "--- labwc config dir"
        ls -l /userdata/system/.config/labwc 2>&1
        echo "### autostart"
        cat /userdata/system/.config/labwc/autostart 2>&1
        echo "### environment"
        cat /userdata/system/.config/labwc/environment 2>&1
        echo "### display.log"
        tail -40 /userdata/system/logs/display.log 2>&1
        echo "### labwc.log (tmpfs)"
        tail -40 /var/log/labwc.log 2>&1
        echo "--- ps"
        timeout 5 ps 2>&1 | head -45
        echo "--- userdata"
        ls /userdata 2>&1 | head -20
        echo "--- es logs"
        for f in /userdata/system/logs/es_launch_stdout.log /userdata/system/logs/es_launch_stderr.log ; do
            echo "### $f"
            tail -40 "$f" 2>&1
        done
        echo "--- mounts"
        cat /proc/mounts
        echo "--- dmesg tail"
        dmesg | tail -35
    } > $CH/$1 2>&1
    sync
}
( sleep 8  ; snapshot snap1.txt ) &
( sleep 14 ; snapshot snap2.txt ) &
( sleep 20 ; snapshot snap3.txt ) &
( sleep 26 ; snapshot snap4.txt ) &
( sleep 34 ; snapshot snap5.txt ) &
( sleep 45 ; snapshot snap6.txt ) &
( sleep 60 ; snapshot snap7.txt ) &
( sleep 90 ; snapshot snap8.txt ) &
( sleep 200 ; snapshot snap9.txt ) &

# ============================================================== HARVEST ======
# snap*.txt only keeps a tail of each thing.  These are copied verbatim so the
# full labwc / ES / display logs survive the power cycle - labwc.log lives in
# /var (tmpfs) and is gone the moment the device is switched off.
harvest() {
    prefix=$1
    for f in /var/log/labwc.log /var/log/batocera.log \
             /userdata/system/logs/display.log \
             /userdata/system/logs/es_launch_stdout.log \
             /userdata/system/logs/es_launch_stderr.log ; do
        if [ -f "$f" ] ; then
            cp -f "$f" "$CH/${prefix}_$(basename $f)" 2>/dev/null \
                && log "harvest: $f -> ${prefix}_$(basename $f)"
        fi
    done
    ls -l /var/log              > "$CH/${prefix}_ls_varlog.txt"    2>&1
    ls -l /userdata/system/logs > "$CH/${prefix}_ls_udlogs.txt"    2>&1
    ls -l /dev/dri              > "$CH/${prefix}_ls_dev_dri.txt"   2>&1
    ls -l /dev/input            > "$CH/${prefix}_ls_dev_input.txt" 2>&1
    timeout 5 ps                > "$CH/${prefix}_ps.txt"           2>&1
    # Can a Wayland client actually talk to labwc?  This separates the two
    # candidate failures: "labwc died before creating its socket" from
    # "labwc is up, but the autostart's wlr-randr poll never succeeds" (that
    # poll is silent - it only logs when it times out, and it does its
    # arithmetic with bc, which may not even be installed).
    {
        echo "--- runtime dir"
        ls -la /var/run/user/0 2>&1
        ls -la "${XDG_RUNTIME_DIR:-/nonexistent}" 2>&1
        echo "--- wayland sockets anywhere"
        ls -la /var/run/wayland* /run/wayland* /tmp/wayland* /run/user/*/wayland* 2>&1
        echo "--- wlr-randr with the REAL runtime dir"
        XDG_RUNTIME_DIR=/var/run timeout 8 /usr/bin/wlr-randr 2>&1
        echo "rc=$?"
        echo "--- wlr-randr with the wrong dir (what v9 used)"
        XDG_RUNTIME_DIR=/var/run/user/0 timeout 8 /usr/bin/wlr-randr 2>&1
        echo "rc=$?"
        echo "--- bc"
        which bc 2>&1
        echo "--- labwc threads"
        for t in /proc/[0-9]*/comm ; do
            case "$(cat $t 2>/dev/null)" in labwc) echo "$t" ;; esac
        done 2>&1
    } > "$CH/${prefix}_wayland.txt" 2>&1
    sync
}
( sleep 45 ; harvest h45 ) &
( sleep 100 ; harvest h100 ) &

# ========================================================== ES BYPASS ========
# v10 evidence (08:46 boot) and what v11 corrects in it:
#   * WLR_DRM_NO_ATOMIC changed nothing - labwc stops at exactly the same line
#     (util/env.c "Loading WLR_LIBINPUT_NO_DEVICES option") and creates no
#     socket.  wlroots 0.20 dropped the non-atomic path; the string left in the
#     library is only a deprecation notice.
#   * /etc/profile.d/xdg.sh sets XDG_RUNTIME_DIR=/var/run, NOT /var/run/user/0,
#     so v9's probe looked in the wrong directory.
#   * labwc.log is NOT silent - it proves how far wlroots got before the stop:
#         render/egl.c        Failed to obtain a high priority context
#         render/gles2        Using OpenGL ES 3.1 Mesa 26.2.5
#         render/gles2        GL renderer: Mali-G57 MC1 (Panfrost)   <- GPU OK
#         seat.c              configuring input device sunxi-keyboard (event0)
#         seat.c              configuring input device axp2202-pek (event5)
#         util/env.c          Loading WLR_LIBINPUT_NO_DEVICES option: 1
#         <end, 1.741 s>
#     So EGL, GLES2, panfrost and every input device came up.  What never
#     happened is the first output commit.  wlr-randr itself fails instantly
#     ("failed to connect to display", rc=1) - the 3029/3030 pair in
#     h100_ps.txt is batocera-switch-screen-checker polling, not a hang.
#   * 3021 emulationstatio was v9's own `timeout ... emulationstation`, still
#     blocked 60 s in with 0 s of CPU - the first hard hint that SDL/kmsdrm
#     blocks in the same place wlroots does.
#   * The real obstacle for the wrapper: emulationstation-standalone calls
#     `batocera-resolution listOutputs` at top level, and batocera-resolution
#     exits 1 the moment wlr-randr has nothing to talk to.  So on a KMS-only
#     system the wrapper can never set up the display, whatever we do.
#   * The panel showed /usr/share/batocera/splash/boot-logo.png ("READY TO
#     RETRO"), which proves the framebuffer path can put pixels on this panel.
#   * v9's `pidof emulationstation` could never match: comm is truncated to 15
#     characters, so both the wrapper and the binary show up as
#     "emulationstatio".  Everything below matches on /proc/*/comm instead, and
#     ES liveness is tracked with a marker file we own.
# Therefore: remove the compositor from the equation.  Kill everything that can
# hold DRM master, then run the ES binary itself on SDL's kmsdrm driver.

# ------------------------------------------------------- ES DEEP PROBE ------
# The v11 sample was taken 15 s after exec, but ES needs ~40 s on this TF card
# just to print its banner (banner uptime 90, launch uptime 49).  Everything v11
# concluded from `futex_wait_queue_me` and an empty fd list was therefore about
# the loader.  These samples are taken while ES is definitely in its main loop.
find_pid_by_comm() {
    for t in /proc/[0-9]*/comm ; do
        p=${t#/proc/} ; p=${p%/comm}
        if [ "$(cat $t 2>/dev/null)" = "$1" ] ; then echo "$p" ; return 0 ; fi
    done
    return 1
}

es_deep() {
    local tag=$1 pid th tid fd tgt ut st
    {
        echo "===== es_deep $tag  uptime=$(cut -d' ' -f1 /proc/uptime)  $(date '+%H:%M:%S') ====="
        pid=$(find_pid_by_comm emulationstatio | head -1)
        echo "--- emulationstation pid=[$pid]"
        if [ -n "$pid" ] ; then
            grep -E '^(Name|State|Threads|VmRSS|VmHWM)' /proc/$pid/status 2>/dev/null
            echo "--- threads (utime/stime are jiffies, watch them grow between a and b)"
            for th in /proc/$pid/task/* ; do
                tid=${th##*/}
                ut=$(awk '{print $14}' $th/stat 2>/dev/null)
                st=$(awk '{print $15}' $th/stat 2>/dev/null)
                echo "tid=$tid comm=$(cat $th/comm 2>/dev/null) state=$(awk '/^State:/{print $2}' $th/status 2>/dev/null) utime=$ut stime=$st wchan=$(cat $th/wchan 2>/dev/null)"
                echo "   syscall: $(cat $th/syscall 2>/dev/null | cut -c1-70)"
                echo "   stack:"; head -8 $th/stack 2>&1 | sed 's/^/     /'
            done
            echo "--- all fds"
            ls -l /proc/$pid/fd 2>&1 | head -50
            echo "--- drm fdinfo (drm-engine-* counters prove whether the GPU draws)"
            for fd in /proc/$pid/fd/* ; do
                tgt=$(readlink "$fd" 2>/dev/null)
                case "$tgt" in
                    */dri/*)
                        echo "### fd ${fd##*/} -> $tgt"
                        head -30 /proc/$pid/fdinfo/${fd##*/} 2>/dev/null
                        ;;
                esac
            done
        else
            echo "(no process whose comm is emulationstatio)"
        fi
        echo
        echo "--- drm state: which fb each plane scans out"
        awk '/^plane\[/{pl=$0} /allocated by/{print pl"  ||  "$0}' /sys/kernel/debug/dri/0/state 2>/dev/null | head -20
        echo "--- drm state: crtc / connector lines"
        grep -nE "^crtc\[|^connector\[|^ *fb=|^ *crtc=|^ *connector=" /sys/kernel/debug/dri/0/state 2>/dev/null | head -40
        echo "--- drm state: first 160 lines"
        head -160 /sys/kernel/debug/dri/0/state 2>&1
        echo
        echo "--- batocera video settings"
        grep -iE "video|resolution|rotate|screen|display" /userdata/system/batocera.conf 2>/dev/null | head -20
        echo "--- es_settings video keys"
        grep -iE "resolution|videomode|video|vsync" /userdata/system/configs/emulationstation/es_settings.cfg 2>/dev/null | head -10
        echo "--- dmesg tail"
        dmesg | tail -15
    } > $CH/es_deep_$tag.txt 2>&1
    sync
    log "kms: es_deep $tag written"
    vis "es_deep $tag done (t=$(cut -d' ' -f1 /proc/uptime))"
}

# ------------------------------------------------------------ DRM TRACE -----
# v13 also showed "on: 720x960@60&600Mhz->tcon0 irqcnt=11380 err=0" on crtc 94,
# so the display interrupt fires at 60 Hz with no errors - the vblank machinery
# is alive.  The only remaining unknown is whether the kernel ever *completes*
# a page flip, and the DRM core can be made to say so: drm.debug bit 0x20 is
# DRM_UT_VBL, 0x04 DRM_UT_KMS, 0x10 DRM_UT_ATOMIC.  52 = 0x34 turns all three
# on for a bounded window around ES startup.
#
# v13 measured what that costs: drm_update_vblank_count prints one line per
# vblank, i.e. 60 lines/s, and the ring buffer only held 6.7 s of it
# ([80.632567] .. [87.347382]) - the atomic commits of the first swap, which is
# exactly what we wanted, had already been pushed out.  So the dump below drops
# drm_update_vblank_count and keeps everything else, and the raw tail is printed
# as well so the buffer's real depth stays visible.
#
# The console loglevel is dropped first, or thousands of KERN_DEBUG lines would
# flood tty0.  vis() writes straight to /dev/console, so our own messages still
# get through.
drm_trace() {
    if [ ! -e /sys/module/drm/parameters/debug ] ; then
        log "drm: no /sys/module/drm/parameters/debug, tracing unavailable"
        return
    fi
    if [ "$1" = on ] ; then
        echo 1 > /proc/sys/kernel/printk 2>/dev/null
        echo 52 > /sys/module/drm/parameters/debug 2>/dev/null
        log "drm: trace ON (52 = KMS|ATOMIC|VBL), console_loglevel=1"
    else
        echo 0 > /sys/module/drm/parameters/debug 2>/dev/null
        {
            echo "===== drm_trace  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
            echo "--- buffer holds only the last few seconds if update_vblank_count spam is kept"
            echo "--- so it is filtered out below; everything else survives"
            echo "--- vblank / flip / atomic / commit lines"
            dmesg | grep -iE "vblank|flip|atomic|commit|sunxi-drm" \
                  | grep -v "drm_update_vblank_count" | tail -600
            echo "--- raw last 8 lines (to see how far the ring buffer got)"
            dmesg | tail -8
            echo "--- interrupt counts"
            grep -iE "disp|lcd|dsi|vblank|tcon" /proc/interrupts | head -10
        } > $CH/drm_debug.txt 2>&1
        sync
        log "drm: trace OFF, dumped to drm_debug.txt"
        vis "drm trace dumped (drm_debug.txt)"
    fi
}


# ---------------------------------------------------------- IRQ / VBLANK ----
# v12 showed ES's own framebuffer sitting on plane 0 of DE-0, so the display
# controller took it.  What never happens is the *completion* of the first page
# flip: ES stops logging right after the theme is up and its main thread sleeps
# in futex_wait for ever.  A page flip is completed from the display interrupt,
# so sample /proc/interrupts three times while ES is alive: if the DE/vblank
# line does not move at all, the kernel never signals frame completion and no
# userspace display stack can ever work on this kernel.
irq_check() {
    local tag=$1 i
    {
        echo "===== irq_check $tag  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- cpu totals"; head -1 /proc/interrupts
        for i in 1 2 3 ; do
            echo "--- sample $i  uptime=$(cut -d' ' -f1 /proc/uptime)  $(date '+%H:%M:%S')"
            grep -iE "disp|lcd|dsi|vblank|panfrost|mali|gpu|de0|de1|tcon" /proc/interrupts | head -25
            sleep 3
        done
        echo "--- all interrupts that moved are visible by comparing the samples above"
    } > $CH/irq_$tag.txt 2>&1
    sync
    vis "irq_check $tag done"
}

# ---------------------------------------------------------- FLIP TEST -------
# modetest -v is the only page-flip exerciser in the image: it allocates two
# dumb buffers, flips between them with DRM_MODE_PAGE_FLIP_EVENT and then waits
# for the completion event with a 3 s poll.  It calls drmSetMaster itself, so it
# can work even though the fbdev client owns the master.
#   events arrive  -> the kernel is fine, SDL is at fault, shim or patch SDL
#   "flip timeout" -> the kernel never signals frame completion
#   EACCES / hang  -> look at the holders list and dmesg in the same file
flip_test() {
    local drv cid crtc rc
    {
        echo "===== flip_test  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- holders of /dev/dri"
        for t in /proc/[0-9]*/comm ; do
            p=${t#/proc/} ; p=${p%/comm}
            if ls -l /proc/$p/fd 2>/dev/null | grep -q "/dev/dri" ; then
                echo "pid $p comm=$(cat $t 2>/dev/null)"
                ls -l /proc/$p/fd 2>/dev/null | grep "/dev/dri" | sed 's/^/   /'
            fi
        done
        drv=$(basename "$(readlink -f /sys/class/drm/card0/device/driver 2>/dev/null)")
        [ -n "$drv" ] || drv=sunxi-drm
        cid=$(timeout 10 modetest -M "$drv" -c 2>/dev/null | awk '$3=="connected" && $4=="DSI-1" {print $1; exit}')
        crtc=$(timeout 10 modetest -M "$drv" -p 2>/dev/null | awk '/^CRTCs:/{f=1;next} f && $1 ~ /^[0-9]+$/ {print $1; exit}')
        echo "--- drv=[$drv] cid=[$cid] crtc=[$crtc]"
        if [ -n "$cid" ] && [ -n "$crtc" ] ; then
            echo "--- modetest -s $cid@$crtc:#0 -v   (does a flip event ever arrive?)"
            timeout 45 modetest -M "$drv" -s "$cid@$crtc:#0" -v > /tmp/ft.out 2>&1
            rc=$?
            head -40 /tmp/ft.out
            echo "--- flip_test rc=$rc   (0 = flip events arrived, 124 = it hung)"
        else
            echo "--- could not parse connector/crtc"
        fi
        echo "--- drm state after the test"
        head -28 /sys/kernel/debug/dri/0/state 2>&1
        echo "--- interrupts after the test"
        grep -iE "disp|lcd|dsi|vblank|panfrost|mali|gpu|tcon" /proc/interrupts | head -25
        echo "--- dmesg tail"
        dmesg | tail -40
    } > $CH/flip_test.txt 2>&1
    sync
    log "drm: flip test done"
    vis "flip test: $(grep -o 'flip_test rc=[0-9]*' $CH/flip_test.txt | tail -1)"
}

# ---------------------------------------------------- DRM MODESET TEST ------
# Last step of the boot, after every sample above is already synced to the card,
# so a wedge here costs nothing.  With ES dead nobody holds DRM master, so
# modetest can take it and set 720x960 on connector 133 / crtc 94 directly.
#   bars appear on the panel -> the CRTC accepts a new fb, the fault is 100%
#                               inside SDL's SwapWindow / page-flip wait
#   logo stays frozen        -> even a bare modeset does not reach the panel,
#                               the problem is below userspace (DTB / DE / DSI)
#   rc 124                   -> the commit itself blocks in the kernel
drm_modeset_test() {
    local drv cid crtc rc
    {
        echo "===== drm_modeset_test  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- processes holding /dev/dri"
        for t in /proc/[0-9]*/comm ; do
            p=${t#/proc/} ; p=${p%/comm}
            if ls -l /proc/$p/fd 2>/dev/null | grep -q "/dev/dri" ; then
                echo "pid $p comm=$(cat $t 2>/dev/null)"
                ls -l /proc/$p/fd 2>/dev/null | grep "/dev/dri" | sed 's/^/   /'
            fi
        done
        drv=$(basename "$(readlink -f /sys/class/drm/card0/device/driver 2>/dev/null)")
        [ -n "$drv" ] || drv=sunxi-drm
        cid=$(timeout 10 modetest -M "$drv" -c 2>/dev/null | awk '$3=="connected" && $4=="DSI-1" {print $1; exit}')
        crtc=$(timeout 10 modetest -M "$drv" -p 2>/dev/null | awk '/^CRTCs:/{f=1;next} f && $1 ~ /^[0-9]+$/ {print $1; exit}')
        echo "--- drv=[$drv] cid=[$cid] crtc=[$crtc]"
        if [ -n "$cid" ] && [ -n "$crtc" ] ; then
            echo "--- modetest -M $drv -s $cid@$crtc:#0  (timeout 20)"
            timeout 20 modetest -M "$drv" -s "$cid@$crtc:#0" > /tmp/mt.out 2>&1
            rc=$?
            cat /tmp/mt.out | head -20
            echo "--- modeset rc=$rc"
            echo "--- drm state after the test: plane fb owners"
            awk '/^plane\[/{pl=$0} /allocated by/{print pl"  ||  "$0}' /sys/kernel/debug/dri/0/state 2>/dev/null | head -10
        else
            rc=1
            echo "--- could not parse connector/crtc"
        fi
        echo "--- dmesg tail after the modeset"
        dmesg | tail -30
        echo "RESULT modeset_rc=$rc"
    } > $CH/drm_modeset_test.txt 2>&1
    sync
    log "drm: modeset test done"
    vis "DRM modeset: $(grep -o 'modeset_rc=.*' $CH/drm_modeset_test.txt | tail -1)"
}


# ------------------------------------------------------------- DRM PROBE ----
# v11 evidence, read-only by default.  modetest is in the v44 image and can do
# one bare atomic modeset with a dumb buffer - the same ioctl both labwc and
# SDL block in - but if drm_atomic_commit deadlocks while holding a DRM core
# lock the fbcon stops painting as well, and then /dev/console (the only
# channel that survives a missing mount) goes blind.  That would cost us the
# one thing we actually need this boot: the screen verdicts.
# So the dump below is all sysfs/debugfs plus `modetest -c/-p`, which only
# enumerate.  The modeset itself is armed separately with mt.on, and then:
#   rc 0   -> the kernel can commit; the fault is in wlroots/SDL
#   rc 124 -> the commit never returned; no userspace display stack can work
#             on this kernel and the fix has to be in the DTB/driver
#   rc 1   -> modetest could not even find the connector/crtc, read the dump
drm_probe() {
    local drv cid crtc rc
    {
        echo "===== drm_probe  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- drm drivers"
        for c in /sys/class/drm/card[0-9]* ; do
            case "${c##*/}" in *-*) continue ;; esac
            echo "${c##*/} driver=$(basename "$(readlink -f $c/device/driver 2>/dev/null)")"
            grep -E '^(DRIVER|OF_COMPATIBLE_0)=' $c/device/uevent 2>/dev/null
        done
        echo "--- connector status"
        for s in /sys/class/drm/card*-*/status ; do echo "$s = $(cat $s 2>/dev/null)" ; done
        echo "--- card0-DSI-1 modes"
        cat /sys/class/drm/card0-DSI-1/modes 2>&1 | head -10
        echo "--- fb0 modes"
        cat /sys/class/graphics/fb0/modes 2>&1
        # the sunxi DRM driver keeps a very readable atomic state dump in debugfs
        grep -q ' /sys/kernel/debug ' /proc/mounts || mount -t debugfs none /sys/kernel/debug 2>/dev/null
        echo "--- debugfs mounted: $(grep -q ' /sys/kernel/debug ' /proc/mounts && echo yes || echo no)"
        echo "--- debugfs dri dir"
        ls /sys/kernel/debug/dri 2>&1
        echo "--- debugfs state"
        head -50 /sys/kernel/debug/dri/0/state 2>&1
        echo "--- debugfs summary"
        head -30 /sys/kernel/debug/dri/0/summary 2>&1

        drv=$(basename "$(readlink -f /sys/class/drm/card0/device/driver 2>/dev/null)")
        [ -n "$drv" ] || drv=$(grep -m1 '^DRIVER=' /sys/class/drm/card0/device/uevent 2>/dev/null | cut -d= -f2)
        [ -n "$drv" ] || drv=sunxi-drm
        echo "--- drv=[$drv]"
        echo "--- modetest -c (connectors)"
        timeout 10 modetest -M "$drv" -c 2>&1 | head -60
        echo "--- modetest -p (crtcs)"
        timeout 10 modetest -M "$drv" -p 2>&1 | head -30
        cid=$(timeout 10 modetest -M "$drv" -c 2>/dev/null \
              | awk '$3=="connected" && $4=="DSI-1" {print $1; exit}')
        crtc=$(timeout 10 modetest -M "$drv" -p 2>/dev/null \
              | awk '/^CRTCs:/{f=1;next} f && $1 ~ /^[0-9]+$/ {print $1; exit}')
        echo "--- parsed cid=[$cid] crtc=[$crtc]"
        # The bare-modeset test is the one probe that can wedge the display
        # stack for good: if drm_atomic_commit deadlocks while holding a DRM
        # core lock, fbcon stops painting too and /dev/console (our only
        # screen-side channel) goes blind.  So it is opt-in only - create an
        # empty file named mt.on next to this script and it runs.
        if [ ! -f $CH/mt.on ] ; then
            rc=skip
            echo "--- modeset test skipped (create mt.on to arm it)"
            echo "--- would have run: modetest -M $drv -s $cid@$crtc:#0"
        elif [ -n "$cid" ] && [ -n "$crtc" ] ; then
            echo "--- atomic modeset test: modetest -s $cid@$crtc:#0  (timeout 20)"
            # redirect first: piping into head would report head's status, not the timeout's
            timeout 20 modetest -M "$drv" -s "$cid@$crtc:#0" > /tmp/mt.out 2>&1
            rc=$?
            head -20 /tmp/mt.out
            echo "--- modeset rc=$rc"
        else
            rc=1
            echo "--- modeset skipped (could not parse connector/crtc)"
        fi
        echo "--- dmesg tail after probe"
        dmesg | tail -25
        echo "RESULT modeset_rc=$rc"
    } > $CH/drm_probe.txt 2>&1
    sync
    log "drm: probe done, $(grep -o 'modeset_rc=.*' $CH/drm_probe.txt | tail -1)"
    vis "DRM probe: $(tail -1 $CH/drm_probe.txt)  (t=$(cut -d' ' -f1 /proc/uptime))"
}

# --------------------------------------------------------- ES FORENSICS -----
# If ES blocks, ask the kernel where.  /proc/<pid>/stack names the function
# the task is asleep in - drm_atomic_commit / drm_wait_one_vblank would end
# the argument - and /proc/<pid>/wchan / syscall show the blocking call.
es_forensics() {
    local t p c
    {
        echo "===== es_forensics  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- everything: pid  comm  state  wchan"
        for t in /proc/[0-9]*/comm ; do
            p=${t#/proc/} ; p=${p%/comm}
            c=$(cat $t 2>/dev/null)
            echo "$p  $c  $(awk '/^State:/{print $2}' /proc/$p/status 2>/dev/null)  $(cat /proc/$p/wchan 2>/dev/null)"
        done
        echo
        for t in /proc/[0-9]*/comm ; do
            p=${t#/proc/} ; p=${p%/comm}
            c=$(cat $t 2>/dev/null)
            case "$c" in
                emulationstatio|dbus-run-sessio|dbus-daemon|stdbuf|timeout) ;;
                *) continue ;;
            esac
            echo "===== pid $p  comm=$c ====="
            awk '/^(Name|State|PPid|Threads|VmRSS)/{print}' /proc/$p/status 2>/dev/null
            echo "wchan  : $(cat /proc/$p/wchan 2>/dev/null)"
            echo "syscall: $(cat /proc/$p/syscall 2>/dev/null)"
            echo "stack  :"
            head -15 /proc/$p/stack 2>&1
            echo "drm fds:"
            ls -l /proc/$p/fd 2>/dev/null | grep -E 'dri|fb' | head -6
            echo
        done
        echo "--- dmesg tail"
        dmesg | tail -60
    } > $CH/es_forensics.txt 2>&1
    sync
    log "kms: forensics written"
    vis "forensics written (t=$(cut -d' ' -f1 /proc/uptime))"
}

kill_by_comm() {
    for t in /proc/[0-9]*/comm ; do
        p=${t#/proc/} ; p=${p%/comm}
        case "$(cat $t 2>/dev/null)" in
            "$1") log "kms: kill -9 pid $p ($1)" ; kill -9 "$p" 2>/dev/null ;;
        esac
    done
}

es_on_kms() {
    log "kms: killing whoever holds DRM master"
    for p in labwc labwc-launch splash-mpv mpv fbv emulationstatio ; do
        kill_by_comm "$p"
    done
    sleep 2
    . /etc/profile.d/xdg.sh 2>/dev/null
    export HOME=/userdata/system
    # SDL 2.32 (libSDL2-2.0.so.0.3200.10) only knows SDL_KMSDRM_DEVICE_INDEX and
    # SDL_KMSDRM_REQUIRE_DRM_MASTER - the SDL_VIDEO_KMSDRM_DEVICE name v10 used
    # is from another backend and was silently ignored.
    export SDL_VIDEODRIVER=kmsdrm
    export SDL_KMSDRM_DEVICE_INDEX=0
    export SDL_KMSDRM_REQUIRE_DRM_MASTER=1
    export SDL_NOMOUSE=1
    unset WAYLAND_DISPLAY DISPLAY
    log "kms: launching /usr/bin/emulationstation (kmsdrm idx 0, XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR)"
    vis "ES on kmsdrm, watch the screen"
    echo "started $(date) uptime=$(cut -d' ' -f1 /proc/uptime)" > "$CH/es.marker"
    cd /userdata 2>/dev/null
    # v12 tried `--vsync 0` here: no effect at all, so the block is not the
    # vsync gate.  Dropped again to keep one variable less.
    stdbuf -o0 -e0 timeout 190 dbus-run-session -- /usr/bin/emulationstation \
        --no-splash --debug > "$CH/kms_es.log" 2>&1
    rc=$?
    rm -f "$CH/es.marker"
    log "kms: emulationstation returned $rc"
    {
        echo "rc=$rc  uptime=$(cut -d' ' -f1 /proc/uptime)"
        echo "kms_es.log bytes: $(wc -c < $CH/kms_es.log 2>/dev/null)"
        echo "--- dmesg tail"
        dmesg | tail -40
    } > "$CH/es_verdict.txt" 2>&1
    sync
    vis "ES rc=$rc at t=$(cut -d' ' -f1 /proc/uptime)"
    stage "es rc=$rc"
}

if [ -f $CH/estart.on ] ; then
    # Everything printed after t+38 is invisible: ES owns the panel from then on
    # and never repaints it, so the console has nowhere to draw.  The useful
    # messages therefore go out just before ES starts and again once ES is dead
    # and the plane is back on sunxi_fbdev.
    ( sleep 30
      vis "NOTE: FROM t+38 THE SCREEN GOES BLACK ON PURPOSE - ES TAKES THE PANEL"
      vis "WAIT ABOUT 4 MINUTES. A MESSAGE WILL SAY WHEN IT IS SAFE TO POWER OFF." ) &
    ( sleep 12 ; drm_probe ) &
    ( sleep 36 ; drm_trace on ) &
    ( sleep 38 ; es_on_kms ) &
    ( sleep 95 ; drm_trace off ) &
    ( sleep 110 ; es_forensics ) &
    ( sleep 120 ; es_deep a ) &
    # take ES down ourselves: the plane goes back to sunxi_fbdev, the console
    # becomes visible again, and modetest can grab DRM master
    ( sleep 140
      log "kms: stopping ES to free DRM master"
      for p in emulationstatio dbus-run-sessio ; do kill_by_comm "$p" ; done
      sleep 5 ) &
    ( sleep 150 ; drm_modeset_test ) &
    ( sleep 162 ; flip_test ) &
    ( sleep 215 ; irq_check idle ) &
    ( sleep 222 ; vis "ALL DONE - LOGS ARE WRITTEN - IT IS SAFE TO POWER OFF NOW" ) &
fi

# ================================================================ JOYPAD ====
stage "joypad"
if [ ! -f $CH/joypad.off ] && [ -f $CH/rgp_joypad.ko ] ; then
    insmod $CH/rgp_joypad.ko 2>/tmp/jp.err && log "joypad insmod OK" \
        || log "joypad insmod FAILED: $(cat /tmp/jp.err 2>/dev/null)"
fi

# ================================================================= AUDIO ====
# Debug hook for the next round: if the panic survives the module blacklist,
# the next suspect is the audio stack (pipewire + the vendor audiocodec).
# Create an empty file named noaudio.on on this partition and S06audio becomes
# a no-op on the following boot - no script edit needed.
if [ -f $CH/noaudio.on ] ; then
    stage "noaudio"
    printf '#!/bin/sh\necho "[S06audio] masked by a527 noaudio.on"\nexit 0\n' > /etc/init.d/S06audio
    chmod +x /etc/init.d/S06audio 2>/dev/null
    log "noaudio.on -> S06audio masked: $(head -2 /etc/init.d/S06audio | tail -1)"
fi

# ================================================================== WIFI ====
# off by default: three SDIO drivers were the suspect, prove the base boot first
stage "wifi"
if [ -f $CH/wifi.on ] ; then
    # The vendor 8723ds.ko is the ONLY driver that ever produced wlan0 on this
    # board, and it is deliberately NOT in the kernel module_blacklist, so an
    # explicit insmod still works even though modprobe.d says "blacklist 8723ds".
    if [ -f $CH/8723ds.ko ] ; then
        insmod $CH/8723ds.ko 2>/tmp/w.err && log "wifi.on -> vendor 8723ds insmod OK" \
            || log "wifi.on -> vendor 8723ds insmod FAILED: $(cat /tmp/w.err 2>/dev/null)"
    else
        modprobe rtw_8723ds >>$LOG 2>&1
        log "wifi.on -> no 8723ds.ko on the channel, tried rtw_8723ds"
    fi
    sleep 3
    log "wifi.on -> links: $(ip -o link 2>/dev/null | cut -d: -f2 | tr '\n' ' ')"
else
    log "wifi skipped (no wifi.on on the channel)"
fi

stage "idle"
log "end of setup $(date)"
