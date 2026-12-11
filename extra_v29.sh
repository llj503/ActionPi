#!/bin/sh
# A527 extra.sh  v30  - live channel hook, executed by /boot/boot-custom.sh
# (S00bootcustom), i.e. BEFORE /etc/init.d/S06modprobe reads /etc/modules.conf.
#
# ============================================================================
# WHAT v29 CHANGES (v28 + the 2x2 is now complete, and the radio is the suspect)
# ============================================================================
# The missing corner got measured, and it is decisive:
#     ES off  + wifi on   -> 1030 s stable                     (v22)
#     ES on   + wifi off  -> 15 MINUTES STABLE, across a reboot (v28)
#     ES on   + wifi on   -> stall at 17 / 122 / 167 / 541 s    (v25/v26/v27)
# So EmulationStation is NOT the problem and the SD card on its own is not the
# problem either.  The radio has to be present for the box to wedge.  That
# finally narrows a week of "it froze again" down to one subsystem.
#
# v28 also produced an accidental extra data point: with wifi.off there is no
# wlan device at all, and opening the ES wifi menu still froze the panel.  That
# is the UI thread blocking on a helper that is waiting for a radio that is not
# there - a second, separate bug worth remembering, and NOT the same one.
#
# WHAT THE RADIO DOES THAT IT SHOULD NOT (the new suspect)
# dmesg, over and over, for as long as the link is up:
#     rtw_set_ps_mode(wlan1) Enter 802.11 power save - WIFI-TRAFFIC_IDLE
#     rtw_set_ps_mode(wlan1) Leave 802.11 power save - WIFI-LPS_CTRL_*
#     rtl8723d_set_FwPwrMode_cmd(): FW LPS mode = 2 / 0
# Every one of those reprograms the firmware and re-clocks the SDIO side.  The
# stall is a request to mmc0 that never completes and never errors, which is
# what a lost/glitched clock looks like from the block layer, not what a dying
# card looks like (a dying card reports timeouts and I/O errors).  The two mmc
# hosts sit in the same controller block and almost certainly share PLL_PERI0.
# rtw_lps_level=0 did not stop the flapping, so calm_radio() turns power save
# off from the cfg80211 side instead, at t+35 and again at t+125.
#
# THREE BUGS OF MINE, FIXED:
#   1. v28 armed the heartbeat inside the wifi-only else-branch, so the one
#      boot that most needed timing data (wifi.off) produced no beat.txt at
#      all.  It is arm_beat() now, called from both branches.
#   2. v28 ran harden_io before /userdata was mounted ("left alone"), so
#      commit=120 and bgmusic=0 did nothing on the boot meant to test them.
#      It waits up to 40 s for the mount now.
#   3. the heartbeat now runs 80 iterations (20 min) instead of 60.
#
# Also: system.language=zh_CN is written directly, because the menu never
# managed to persist it (lang.txt shows the key does not exist in
# batocera.conf).  That is the only reliable way to find out whether this image
# actually renders Chinese or merely offers the menu entry.
#
# ============================================================================
# WHAT v28 CHANGES (v27 + one controlled experiment: ES on, radio off)
# ============================================================================
# The 2x2 has one corner missing, and it is the one that decides everything:
#     ES off + wifi on   -> 1030 s stable          (v22, measured)
#     ES on  + wifi on   -> stall at 17 / 122 / 167 / 541 s   (v25/v26/v27)
#     ES on  + wifi off  -> THIS BOOT
# If ES alone is stable, the freeze needs both, and the next move is on the
# radio side (SDIO interrupt load, roaming scans).  If ES alone also stalls,
# the card is the whole story and no driver tuning will save it.
#
# v27 bought real time - the stall moved from ~2 min to ~9 min - and v27 also
# finally captured the live kernel stack instead of guessing:
#     kworker/2:1H  mmc_blk_rw_wait+0x17c  <- request issued, never completed
#                   mmc_blk_mq_issue_rq+0x2f4
#                   mmc_mq_queue_rq / blk_mq_dispatch_rq_list
#     jbd2/mmcblk0p6 stuck behind it, emulationstation Dl behind that.
# A block request that never returns and never errors out.  At that point even
# "dmesg" stops answering, so nothing new can be learned from that boot.
#
# With wifi.off there is no shell at all, so this version also writes one small
# file to the card: lang.txt answers the menu-language question offline (is the
# setting persisted? does this image even ship a Chinese ES catalogue?).
# Nothing else changed - v27's I/O hardening, early dropbear and the beat/D
# watchdog all stay exactly as they were.
#
# ============================================================================
# WHAT v27 CHANGES (v26 + the boot that died at t=17, and one wrong theory gone)
# ============================================================================
# CORRECTION, first.  v26's own log disproved the shared-controller theory:
#     mmc: mmc0 on 4020000.sdmmc   card 'SDABC' type=SD     <- the TF card
#     mmc: mmc1 on 4021000.sdmmc                            <- the SDIO radio
# Two different sunxi-mmc controllers.  The radio and the card do not share a
# bus, so "SDIO steals the controller from the SD card" is dead and buried.
#
# The four boots, for the record:
#     ES off + wifi on   -> 1030 s, stable (this was v22)
#     ES on  + wifi on   -> stall at t=122 (v25), t=167 (v25), t=17 (v26)
# The onset is random, the signature is always the block layer on mmcblk0
# (kworker in mmc_blk_rw_wait, jbd2/mmcblk0p6 in __wait_on_buffer, 20+ tasks
# in submit_bio_wait), and the kernel never prints a single error - requests
# that stop completing, not a card reporting bad blocks.
#
# The t=17 boot is the informative one.  run.log stops dead at "end of setup"
# (t=9) and beat.txt holds exactly one line, 16.80 ... D=3 load=0.90 - and on
# the console init then hung inside
#     Starting system: dos2unix: converting file /userdata/system/batocera.conf
# which is an EXT4 WRITE on mmcblk0p6.  dropbear (S50) never ran, which is why
# port 22 was closed instead of open the way it was during the earlier stalls.
#
# So v27 stops trying to make the radio behave and starts making the card do
# less work, because ES running is the only variable that separates the stable
# boot from the three dead ones:
#   * / and /userdata remounted noatime,nodiratime,commit=120.  ext4 commits
#     every 5 s by default; on this card that is constant write traffic for
#     nothing.  120 s is the same durability as a normal desktop.
#   * vm.dirty_writeback_centisecs 500 -> 12000, dirty_expire_centisecs
#     12000, dirty_background_ratio 10.  Same idea one layer up: fewer,
#     larger flushes instead of a wake-up every 5 s.
#   * audio.bgmusic=0.  ES streams background music off this card for as long
#     as it is up - the only continuous read it does.  If any single read
#     pattern is going to trip this, it is that one.
#   * the sync in the heartbeat loop is GONE.  Flushing everything, at the
#     exact moment tasks are already blocked, was the worst possible idea.
#   * NO new logging.  v26 already moved the bulk to tmpfs and that part
#     worked: this boot wrote no dmesg.txt, no net dump, no es_maps at all.
#
# And the one thing that makes the next failure cheap instead of expensive:
#   * dropbear is started from here at t+25, not by S50.  The t=17 boot never
#     reached S50, so the only way to see the stall was to pull the card - by
#     which time the kernel had stopped writing.  Now a hang later in init
#     still leaves a live shell to read /proc, dmesg and the D-state list from.
#
# ============================================================================
# WHAT v26 CHANGES (v25 + the freeze that v25 finally reproduced on demand)
# ============================================================================
# WiFi IS SOLVED.  Boot #2 of v25 needed NO intervention at all:
#     wifi: scan: 8 BSS heard / [360JDCWiFi-E378] IS visible to the handheld
#     connman2: wlan already has an address, repair not needed
#     net: connected on its own by t+90
# Once connman has stored the profile, S08connman associates by itself within
# ~30 s of boot (beat.txt: wlan4=1 at 31.21).  The whole five-rung ladder is
# now a safety net for a fresh card only - in the normal case it never fires.
#
# THE REMAINING BUG: ES + WiFi freezes the box in the BLOCK LAYER at ~t+126.
# Evidence (card, boot #2, no connman restart involved):
#     run.log     : repair not needed / connected on its own
#     beat.txt    : last beat 121.60, then nothing
#     dmesg.txt   : last line t=116.02 "cfg80211_rtw_scan(wlan0)" with no
#                   matching "survey done" - that scan NEVER completed
#     live /proc  : kworker/2:1H+kblockd in mmc_blk_rw_wait,
#                   jbd2/mmcblk0p6 in __wait_on_buffer,
#                   20+ tasks in submit_bio_wait / __lock_buffer,
#                   loadavg 28 on 8 cores, ES advancing 1 tick per 4 s
#     no mmc errors anywhere - it is a wait, not a timeout
# Both the SD card and the SDIO radio enumerate on the same host:
#     [3.407] mmc0: new ultra high speed SDR104 SDXC card at address b36b
#     [9.508] mmc1: new high speed SDIO card at address 0001
# The biggest self-inflicted load was ours: a 4 KB dmesg snapshot every 10 s
# (RTW spams "Turbo EDCA" every 2 s, so it always changed), 27-35 KB netdumps
# at t+60/120/360, and 209 KB es_maps snapshots - all onto the same card that
# the radio shares a controller with.
#
# v26 therefore changes ONE thing at a time, and it is the cheapest thing:
#   * all verbose logs go to /tmp/extra_out (tmpfs).  Card keeps only
#     run.log + stage.txt + the 100-byte beat.txt, plus err.txt which is only
#     created when the kernel actually complains.
#   * rtw_drv_log_level=1 silences the RTW ring-buffer spam (it was thousands
#     of lines per boot and every one of them spelled a new dmesg snapshot).
#   * a D-state watchdog counts blocked tasks every 20 s and folds the count
#     into beat.txt - so a stall is visible in 100 bytes even if ssh is gone.
#   * the mmc host mapping is logged once, early, so the shared-controller
#     question stops being an inference.
# If the box now survives 15+ minutes with ES running, the freeze was I/O
# pressure and the answer is "never write logs to the card while ES runs".
# If it still freezes with no writes of ours, then ES's own read load plus the
# SDIO radio is the trigger and the next lever is the SDIO side, not the card.
#
# ============================================================================
# WHAT v25 CHANGES (v24 + the timing rule that two boots proved the hard way)
# ============================================================================
# Two boots bracket the answer:
#
#   v22, `batocera-wifi enable` at uptime ~90
#        -> *AO 360JDCWiFi-E378, wlan1 192.168.0.26/24, State = online,
#           dropbear pid 1883 on 22, still online at t+240.  IT WORKED.
#   v23, the same call at uptime ~45
#        -> beat.txt ends at 30.20 and early.txt was never written: the whole
#           box died inside that call.
#
# S08connman explains it: its `start` case ends with `wifi_enable &`, a
# BACKGROUND loop of ten scan/connect rounds that can run for a minute.  A
# reload at t+45 kills connmand while that loop is still working; the fresh
# connmand and the old loop then fight over wlan0/wlan1 and the rtl8723ds SDIO
# path wedges.  At uptime ~90 the loop has finished - hence v22.
#
# RULE, do not break it again: never restart connman before roughly t+120
# uptime.  v25 climbs instead, cheapest first:
#
#   A  t+90   no restart at all: connmanctl enable wifi / scan wifi / explicit
#             connect per matching service            -> gentlea.txt
#   B  t+150  the proven call, batocera-wifi enable   -> reloada.txt
#   C  t+210  the same once more                      -> reloadb.txt
#   D  t+270  wpa_supplicant with scan_ssid=1, then static 192.168.0.177/24
#             via 192.168.0.1                         -> manual.txt
#   E  t+330  connmanctl tether wifi on A527 linuxlinux -> tether.txt
#
# and, new and important: dmesg is mirrored to dmesg.txt every 10 s (only when
# it changed).  v23's hang left exactly two heartbeat lines and no kernel log,
# so from now on the kernel log has to be on the card BEFORE a freeze.  If a
# boot dies again, dmesg.txt is the answer and it costs nothing to keep.
#
# Known good, do not regress: 8723ds loads with
# rtw_ips_mode=0 rtw_lps_level=0 rtw_btcoex_enable=0; the box ran 1030 s
# without freezing; dropbear is up from S50 unaided; root password is "linux"
# (S35securepasswd writes it); connman associates on wlan1, never assume wlan0;
# the address is DHCP, so find_handheld.ps1 exists instead of guessing.
#
# ============================================================================
# WHAT v22 ADDED (kept, still current)
# ============================================================================
# v21 was never observed.  It was pushed with rtw_ips_mode=0, the card went back
# into the handheld, and the box never appeared on the LAN.  So v22 is built to
# answer questions instead of assuming the answer:
#
# 1. THE DEVICE NOW LOOKS FIRST.  Before anything is configured, wlan0 is
#    brought up and scanned with `iw dev wlan0 scan`.  Result goes to scan.txt:
#    every SSID, its freq and its signal, plus `iw reg get` and the supported
#    interface modes.  This settles the question a PC cannot settle - the host
#    adapter here sees ONLY "360JDCWiFi-E378-5G" and never the 2.4 GHz name,
#    twice in a row, even with the 2.4 GHz radio switched on.  Whether that is a
#    PC-side limitation, a hidden SSID or band steering is irrelevant once the
#    handheld reports what IT can hear.
#
# 2. TWO SSID SLOTS, NOT ONE.  /etc/init.d/S08connman's wifi_slots() walks
#    wifi.ssid, wifi2.ssid, wifi3.ssid ... and writes one connman config per
#    slot, each with Autoconnect=true.  So the 2.4 GHz name and the 5 GHz name
#    can both be configured with the same passphrase and connman picks whichever
#    is in range - no fallback logic of ours involved, and no way to guess wrong.
#    wifi.cfg gains ssid2= / key2=.  If the scan reveals a "360JDC*" name that
#    is not one of the configured slots, it is appended as an extra slot with
#    the same key, so a renamed 2.4 GHz SSID still gets a chance this boot.
#
# 3. THE POST-MORTEM IS NOW WRITTEN FOUR TIMES.  v21 wrote net.txt once, 90 s
#    in; if the box died at 60 s there was nothing at all.  v22 writes net60 /
#    net120 / net240 and rewrites net.txt each time, each followed by sync, and
#    a beat.txt heartbeat every 15 s carrying uptime, stage and whether wlan has
#    an address - so a freeze is pinned to a 15 s window and the last healthy
#    line survives on the card.
#
# 4. A FOUR-STEP LADDER TO A SHELL.  v21 proved sshd is not the problem:
#    dropbear was pid 1817 with port 22 listening the whole time, and the box
#    stayed up for 1030 s.  What was missing was an address - ip -4 addr showed
#    only lo, ip route was empty, connman sat at "idle", and dmesg had scan
#    after scan with not one join or auth message.  connman never asked the
#    driver to associate at all.  So v22 stops trusting one script:
#      t+75   drive connman by hand at the radio's pace, logging every step,
#             into connman2.txt  (this alone repairs the "wifi_enable() looked
#             at an empty service table" case)
#      t+150  plan B, no connman: wpa_supplicant + wpa_cli with scan_ssid=1,
#             then a static 192.168.0.177/24 via 192.168.0.1 into manual.txt.
#             The workshop LAN is known (PC 192.168.0.33, gw 192.168.0.1 =
#             c8:5b:a0:e7:e3:78), .177 answered nothing when probed, and sshd
#             only needs an address - no DHCP client required.  scan_ssid=1
#             also covers "the 2.4 GHz name is hidden", and if the passphrase
#             is wrong wpa.dbg names the failed 4-way handshake.
#      t+240  connmanctl tether wifi on A527 linuxlinux - the box becomes its
#             own AP, so the router stops being part of the problem.
#    tether.off on the boot partition suppresses only the last step.
#
# 5. AND ONE GUARD AGAINST SHOOTING OURSELVES.  insmod rejects the WHOLE
#    invocation if any parameter name or type is wrong, so a bad name in an
#    unverified power-management fix silently costs the radio and explains "no
#    address" perfectly.  The names in v21 were therefore checked against the
#    binary (parm=rtw_ips_mode ... parmtype=int, parm=rtw_lps_level ...
#    parmtype=int, so they were fine), and load_mod() now retries with no
#    parameters at all if the parameterised insmod fails.  The parameter set is
#    also overridable from wifi.cfg via modp=..., and v22 adds
#    rtw_btcoex_enable=0 because this is a combo radio on a board with a
#    half-wired BT side.
#
# ============================================================================
# WHAT v21 ADDED (kept, still current)
# ============================================================================
# The USB gadget console turned out to be a bad dependency: the ttyGS0 respawn
# loop re-execs `sh -i` once a second, and with no host holding the port that
# shell hits EOF immediately, so the tty is reset in a loop and writes land
# nowhere.  v21 stops depending on it entirely and provisions over the card.
#
# 1. CONTROLLER MAPPING  (new stage "input")
#    `adc_gamepad` was always detected - ES logged "Added UNCONFIGURED
#    joystick" - because /userdata/system/configs/emulationstation/es_input.cfg
#    had never been written.  v21 installs it from the channel (es_input.cfg)
#    immediately before ES starts, which also fixes the ordering: the file has
#    to exist before ES reads its config, and /userdata is not mounted until
#    t+20, so it cannot be done at the top of this script.
#
#    Device facts (measured, not guessed):
#      GUID            19000000330100008811000000000000
#      buttons 12      304 305 307 308 310 311 312 313 314 315 317 318
#                      = BTN_SOUTH/EAST/NORTH/WEST, TL, TR, TL2, TR2,
#                        SELECT, START, THUMBL, THUMBR
#      axes 4          0=X 1=Y 3=RX 4=RY  (ABS bitmap 3001b)
#      hat 1           ABS_HAT0X/Y = 16/17  -> d-pad
#
# 2. WIFI + SSH  (stage "wifi" rewritten)
#    The image already carries the whole native stack: connmand, wpa_supplicant,
#    wpa_cli, connmanctl, iw, dropbear, and /usr/bin/batocera-wifi.
#    /etc/init.d/S08connman reads wifi.enabled/ssid/key/country straight out of
#    /userdata/system/batocera.conf, writes /var/lib/connman/batocera_wifi1.config
#    with Autoconnect=true, then connects by itself.
#
#    The one hard constraint: S08connman's wifi_enable() waits only 15 s for a
#    `wlan` line in /proc/net/dev and then gives up with
#    "Wifi Hardware not detected after 15s".  This script runs at S00bootcustom,
#    i.e. BEFORE it, so the module is loaded here and wlan0 is already up when
#    connman looks.  That ordering is the whole trick.
#
#    Credentials live in wifi.cfg on the boot partition (ssid=/key=/country=),
#    so they never end up inside this script and can be edited from Windows.
#
#    root password needs no work at all: /etc/init.d/S35securepasswd writes
#    /run/batocera.shadow every boot, and with system.security.enabled != 1 it
#    uses the literal "linux".  /etc/init.d/S50dropbear only skips startup when
#    system.ssh.enabled is explicitly "0", so sshd is on by default.
#
# ============================================================================
# WHERE WE WERE (v18-v20, unchanged below)
# ============================================================================
# v18 broke the deadlock and the panel now shows EmulationStation.  The recipe
# that did it, all four parts, is kept verbatim in this file:
#   1. S06audio masked and SDL_AUDIODRIVER=dummy
#      -> ES links libpulse, Window::update() calls AudioManager::update()
#         every frame, this board has no sound device, and the result was a
#         futex the main thread never came back from.  v17 measured that
#         deadlock precisely (0 ticks, 0 voluntary context switches in 85 s).
#   2. vblank_mode=0 (Mesa's own swap throttling off)
#   3. ES held back until /userdata is really mounted
#         v17 launched at uptime 15.98 while p6 mounted at 20.14, so
#         verifyHomeFolderExists() ran against the read-only squashfs root.
#   4. S31emulationstation masked, so labwc never races ES for DRM master.
#
# The ioctl tracer settled the other half of the question at the same time:
# modeset was never broken.  ES did SetCrtc fb=143, SetCrtc fb=145,
# PageFlip fb=146, all rc=0, and debugfs showed plane[89] holding fb 146
# "allocated by emulationstatio" with crtc[94] active and tcon0 err=0.
#
# ============================================================================
# v19: STOP PULLING THE CARD OUT
# ============================================================================
# Everything up to now has been steered through the FAT32 boot partition,
# which costs one physical card swap per experiment and has already eaten one
# round to a chkdsk artifact (FOUND.000/FILE0001.CHK was a chunk of a v16 log).
#
# v19 puts a network on the OTG port and an sshd on top of it, so from now on
# the loop is:
#       ssh root@10.0.0.2        (or ssh root@169.254.99.99 with no setup)
#       tail -f /mnt/ch/run.log ; cat /tmp/kms_es.log ; vi /boot/extra.sh
#
# The kernel side was already complete; nothing had ever written
# /sys/kernel/config/usb_gadget.  a527-usbnet.sh now does, and the evidence
# that it should work is in that file's header.
#
# ES itself is no longer put on a 170 s leash: it runs until it exits or the
# machine is powered off, because the point of this round is a device you can
# actually sit in front of while ssh'd into it.
#
# ============================================================================
# v20: LANDSCAPE
# ============================================================================
# The panel is 720x960, so KMS gives ES a portrait mode and ES lays the menu
# out as a portrait screen.  ES has its own rotation switch (the binary holds
# "screenrotate" / "ScreenRotate" / "Invalid screenrotate supplied."), it does
# not need labwc, and it does not need a different KMS mode: it keeps 720x960
# and rotates the render, so the UI becomes a logical 960x720 landscape.
#
# The knob is rotate.cfg on this partition, one character, 0/1/2/3 =
# 0/90/180/270 degrees.  Default is 1.  If the menu lands upside down, write 3.
# If ES rejects the flag it is relaunched without it, so the failure mode is
# "portrait again", never a black panel.
#
# Also in v20: the CDC-ACM console now runs under a respawn loop.  v19 parked a
# single `sh -i` on /dev/ttyGS0 and that shell died the first time the gadget
# was unbound (the tty vanishes, the read returns EOF); when the tty came back
# nothing was reading it and every write to COM22 failed with ERROR_SEM_TIMEOUT.
#
# Flag files (this partition), all optional:
#   estart.on      run the ES experiment at all (required for any of this)
#   rotate.cfg     screen rotation, one character: 0 1 2 3 (default 1)
#   usbnet.off     do not build the USB gadget / sshd
#   usbacm.off     RNDIS only, no CDC-ACM serial function
#   usbip.on       192.168.42.2/24 instead of 10.0.0.2/24
#   iotrace.off    do not LD_PRELOAD kmsiotrace.so
#   audio.on       leave S06audio enabled and do NOT force SDL_AUDIODRIVER
#   nopixel.off    skip fbdump (the framebuffer read-back)
#   s31.on         keep the real S31emulationstation (labwc)
#   joycond.on     keep the real S97joycond
#   joypad.off     do not insmod rgp_joypad.ko
#   wifi.on        insmod the vendor 8723ds.ko
#   noaudio.on     mask S06audio (implied by default)
#   hb.off         no heartbeat
#   essecs         number of seconds to let ES run (default 0 = until it exits)
#   tether.off     do not fall back to connman wifi tethering when wlan has
#                  no address by t+180 (v22)

CH=/mnt/ch
# ---------------------------------------------------------------- v26 log ---
# WHY EVERYTHING MOVED TO RAM
#   One physical card carries both p1 (this vfat channel) and p5/p6 (ext4
#   userdata), and on this board the rtl8723ds enumerates on the SAME sunxi-mmc
#   host as that card:
#       [3.407] mmc0: new ultra high speed SDR104 SDXC card
#       [9.508] mmc1: new high speed SDIO card at address 0001
#   Boot #2 died in the block layer at t~126 s with ZERO connman intervention
#   (run.log: "connman2: repair not needed", "net: connected on its own"):
#       kworker/2:1H+kblockd | mmc_blk_rw_wait
#       jbd2/mmcblk0p6-      | __wait_on_buffer
#       20+ tasks            | submit_bio_wait / __lock_buffer
#   and the last things written before it froze were the t+120 netdump (27 KB)
#   and a 4 KB dmesg snapshot every 10 s.  The RTW scan that started at
#   t=116.02 never came back - it held the shared host while the FAT write
#   waited for it, and vice versa.
#   So: verbose logs go to tmpfs now.  Only run.log, stage.txt and the 100-byte
#   beat.txt stay on the card, and err.txt appears ONLY if the kernel complains.
#   Everything else is read over ssh from /tmp/extra_out.
OUT=/tmp/extra_out
mkdir -p $OUT 2>/dev/null
LOG=$CH/run.log
UD=/userdata/a527
VER="extra.sh v30"
NOWRITE=0
# 0 = no leash.  v18 used 170 to bound the experiment; the experiment is over.
ES_SECS=0
if [ -f $CH/essecs ] ; then
    _e=$(tr -dc '0-9' < $CH/essecs 2>/dev/null)
    [ -n "$_e" ] && ES_SECS=$_e
fi

# ---------------------------------------------------------------- plumbing --
# vis() is the only output channel that has never failed: it writes straight to
# tty0, i.e. the panel, and needs no mount, no file, no permission.
vis() { echo "### A527 $*" > /dev/console 2>/dev/null ; }

# /userdata is NOT mounted yet when this script starts (EXT4 recovery finishes
# around t+19), so the fallback directory is only usable later in the boot.
ud_dir() { if [ -d /userdata/system ] ; then mkdir -p $UD 2>/dev/null ; echo $UD ; fi ; }

# one attempt at repairing the vfat mount after errors=remount-ro kicked in
wrepair() {
    [ "$NOWRITE" = 1 ] && return 1
    mount -o remount,rw $CH 2>/dev/null
    touch $CH/.w 2>/dev/null && { rm -f $CH/.w 2>/dev/null ; return 0 ; }
    NOWRITE=1
    return 1
}

log() {
    printf '[extra] %s\n' "$*" >> $LOG 2>/dev/null \
        || { wrepair && printf '[extra] %s\n' "$*" >> $LOG 2>/dev/null ; }
    d=$(ud_dir) ; [ -n "$d" ] && printf '[extra] %s\n' "$*" >> $d/run.log 2>/dev/null
    return 0
}

# stdin -> $1, with repair and a /userdata fallback.  The temp file MUST be
# unique per destination: cw() is called from parallel subshells and a single
# shared /tmp/.cwtxt made them overwrite each other (v15 bug).
cw() {
    cwt=/tmp/.cwt.$(basename "$1")
    cat > $cwt 2>/dev/null
    if cp -f $cwt "$1" 2>/dev/null ; then rm -f $cwt ; return 0 ; fi
    wrepair
    if cp -f $cwt "$1" 2>/dev/null ; then
        log "cw: remount repaired $(basename "$1")" ; rm -f $cwt ; return 0
    fi
    d=$(ud_dir)
    if [ -n "$d" ] && cp -f $cwt "$d/$(basename "$1")" 2>/dev/null ; then
        log "cw: $(basename "$1") fell back to $d (channel write failed)"
    else
        log "cw: $(basename "$1") LOST (channel and /userdata unwritable)"
    fi
    rm -f $cwt
    return 1
}

res() { echo "$*" >> /tmp/res.txt 2>/dev/null ; }

stage() {
    printf '%s\n' "$*" > $CH/stage.txt 2>/dev/null
    log "STAGE $*"
    vis "stage: $*"
}

# ------------------------------------------------------------------ start ---
[ -d $CH ] || mkdir -p $CH
: > /tmp/res.txt 2>/dev/null
: > $LOG 2>/dev/null

# THE LESSON OF v15: nothing may print to the console while a test runs.  The
# console is tty0 + a 115200 baud serial port, and printk() is synchronous
# there; one debug line per frame drops the display interrupt rate in half.
echo 1 > /proc/sys/kernel/printk 2>/dev/null

log "$VER start $(date) uptime=$(cut -d' ' -f1 /proc/uptime)"
vis "$VER alive on tty0, $(date '+%H:%M:%S')"
stage "start"

if touch $CH/.wtest 2>/dev/null ; then
    rm -f $CH/.wtest
    log "channel writable"
else
    log "CHANNEL NOT WRITABLE - file log goes to /userdata/a527 instead"
    vis "CHANNEL NOT WRITABLE (logs to /userdata)"
fi

# ======================================================= PANIC DEFUSED =======
# The stock kernel is built with CONFIG_PANIC_ON_OOPS=y; one bad task (the oops
# in eventpoll_release_file at t=19.3 s) used to kill the whole boot.
echo 0 > /proc/sys/kernel/panic_on_oops 2>/dev/null
log "panic_on_oops=$(cat /proc/sys/kernel/panic_on_oops 2>/dev/null) panic=$(cat /proc/sys/kernel/panic 2>/dev/null) console=$(cut -d' ' -f1 /proc/sys/kernel/printk 2>/dev/null)"
log "cmdline: $(tr ' ' '\n' < /proc/cmdline | grep -E '^(console|panic_on_oops|module_blacklist)=' | tr '\n' ' ')"

# ============================================================== DEBUGFS ======
# v16 read /sys/kernel/debug/dri/0/state and got nothing at all: debugfs was
# not mounted in that boot (v15 got lucky).  Every plane section was silently
# empty and the "empty" was mistaken for "no DRM activity".  Mount it here and
# log the evidence, so an empty result can never be ambiguous again.
mkdir -p /sys/kernel/debug 2>/dev/null
mount -t debugfs none /sys/kernel/debug 2>/dev/null
DBG=0
[ -e /sys/kernel/debug/dri/0/state ] && DBG=1
log "debugfs: mounts=$(mount 2>/dev/null | grep -c debugfs) state=$( [ $DBG = 1 ] && echo present || echo MISSING )"
if [ -e /sys/kernel/debug/dri/0 ] ; then
    log "debugfs dri/0: $(ls /sys/kernel/debug/dri/0 2>/dev/null | tr '\n' ' ')"
fi

# Which sunxi-mmc host owns each mmc host?  The boot log suggests the SDXC card
# and the SDIO radio share 4021000.sdmmc (mmc0 + mmc1), which would make every
# concurrent card write and radio scan a contention point rather than a
# curiosity.  This settles it in one line per host, once per boot, for free:
# the resolved sysfs path ends in .../<controller>.sdmmc/mmc_host/mmcN.
for _mh in /sys/class/mmc_host/mmc* ; do
    [ -e "$_mh" ] || continue
    _mv=$(readlink -f "$_mh" 2>/dev/null)
    # .../4021000.sdmmc/mmc_host/mmc0 -> 4021000.sdmmc
    _mp=${_mv%%/mmc_host/*}
    log "mmc: $(basename "$_mh") on ${_mp##*/}  ($_mv)"
    for _cd in "$_mh"/*/ ; do
        [ -f "$_cd/name" ] || continue
        log "mmc:   card '$(cat "$_cd/name" 2>/dev/null)' type=$(cat "$_cd/type" 2>/dev/null) cid=$(cat "$_cd/cid" 2>/dev/null)"
    done
done
log "mmc: block devices: $(ls /sys/block 2>/dev/null | tr '\n' ' ')"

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

# S06modprobe reads /etc/modules.conf, so remove them there too (snd_seq stays)
if [ -f /etc/modules.conf ] ; then
    cp -f /etc/modules.conf /tmp/modules.conf.orig 2>/dev/null
    grep -vE '^(bcmdhd|vin_v4l2|vipcore|8723ds)[[:space:]]*$' /tmp/modules.conf.orig > /etc/modules.conf 2>/dev/null
    log "modules.conf was [$(tr '\n' ' ' < /tmp/modules.conf.orig)] now [$(tr '\n' ' ' < /etc/modules.conf)]"
fi

# ===================================================== SERVICE MASK ==========
# S97joycond only exists for Nintendo Joy-Cons and this board has no bluetooth.
# Its `pgrep -x joycond` walks getdents64(/proc), which is where this kernel
# logs refcount_warn_saturate -> the 08:07 boot stopped dead there.
if [ ! -f $CH/joycond.on ] && [ -f /etc/init.d/S97joycond ] ; then
    printf '#!/bin/sh\n# masked by a527 extra.sh (no bluetooth on this board)\nexit 0\n' \
        > /etc/init.d/S97joycond 2>/dev/null && {
        chmod +x /etc/init.d/S97joycond 2>/dev/null
        log "S97joycond masked"
    }
fi

# While estart.on is present S31emulationstation is replaced by a no-op, so
# labwc never starts and never races ES for DRM master.
if [ -f $CH/estart.on ] && [ ! -f $CH/s31.on ] && [ -f /etc/init.d/S31emulationstation ] ; then
    printf '#!/bin/sh\n# masked by a527 extra.sh v17 (kmsdrm experiment, see estart.on)\nexit 0\n' \
        > /etc/init.d/S31emulationstation 2>/dev/null && {
        chmod +x /etc/init.d/S31emulationstation 2>/dev/null
        log "S31emulationstation masked -> no compositor, KMS is ours alone"
    }
fi

# ================================================================== USB ====
# The single biggest workflow change of this round: a cable instead of a card
# reader.  a527-usbnet.sh builds an RNDIS + CDC-ACM gadget on the OTG port,
# addresses it 10.0.0.2/24 plus 169.254.99.99/16, and starts dropbear.
#
# It runs backgrounded and under timeout, because a gadget bring-up that hangs
# must never be able to stop ES from starting - the panel is the one thing we
# already know works.
stage "usb"
if [ -f $CH/usbnet.off ] ; then
    log "usb: usbnet.off present, USB gadget skipped"
elif [ ! -f $CH/a527-usbnet.sh ] ; then
    log "usb: a527-usbnet.sh MISSING from the channel, cannot build the gadget"
else
    (
        # /userdata is where the dropbear host key and authorized_keys live
        i=0
        while [ ! -d /userdata/system ] && [ $i -lt 45 ] ; do sleep 1 ; i=$((i+1)) ; done
        log "usb: /userdata/system ready after ${i}s, starting the gadget"
        timeout 180 sh $CH/a527-usbnet.sh start
        log "usb: a527-usbnet.sh returned $?"
    ) &
fi

# ============================================================ HEARTBEAT ====
# one direct overwrite every 30 s, no temp file, no rename, no sync
if [ ! -f $CH/hb.off ] ; then
    (
        while : ; do
            {
                echo "uptime=$(cut -d' ' -f1 /proc/uptime)  $(date '+%H:%M:%S')"
                echo "stage=$(cat $CH/stage.txt 2>/dev/null)"
                echo "res:"; cat /tmp/res.txt 2>/dev/null
                echo "mem=$(free -m 2>/dev/null | sed -n '2p')"
            } > $OUT/hb.txt 2>/dev/null
            sleep 30
        done
    ) &
fi

# ========================================================= DRM HELPERS =======
drmids() {
    drv=$(basename "$(readlink -f /sys/class/drm/card0/device/driver 2>/dev/null)")
    [ -n "$drv" ] || drv=sunxi-drm
    cid=$(timeout 10 modetest -M "$drv" -c 2>/dev/null | awk '$3=="connected" {print $1; exit}')
    [ -n "$cid" ] || cid=133
    crtc=$(timeout 10 modetest -M "$drv" -p 2>/dev/null | awk '/^CRTCs:/{f=1;next} f && $1 ~ /^[0-9]+$/ {print $1; exit}')
    [ -n "$crtc" ] || crtc=94
}

dri_holders() {
    echo "--- /dev/dri file descriptors"
    for t in /proc/[0-9]*/comm ; do
        p=${t#/proc/} ; p=${p%/comm}
        if ls -l /proc/$p/fd 2>/dev/null | grep -q "/dev/dri" ; then
            echo "pid $p comm=$(cat $t 2>/dev/null)"
            ls -l /proc/$p/fd 2>/dev/null | grep "/dev/dri" | sed 's/^/   /'
        fi
    done
}

# plane -> fb -> who allocated it.  "plane[89] fb=146 allocated by =
# emulationstatio" is the line that proves a modeset reached the CRTC.
plane_owners() {
    awk '/^plane\[/ { pl=$1 }
         /^[ \t]*fb=/ { fb=$0 ; sub(/^[ \t]*fb=/, "", fb) }
         /allocated by/ { print pl, "fb=" fb, $0 }' /sys/kernel/debug/dri/0/state 2>/dev/null
}

# The whole state file, unparsed.  It is ~5 KB and it is the only place that
# says which framebuffer the scanout is actually holding.  sunxi-drm emits
# plane[...] blocks only - v16 grepped for "crtc[" and could never match.
dri_state() {
    tag=$1
    {
        echo "===== dri_state $tag  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- debugfs mounted: $(mount 2>/dev/null | grep -c debugfs)"
        echo "--- state bytes: $(wc -c < /sys/kernel/debug/dri/0/state 2>&1)"
        echo "--- plane owners"
        plane_owners
        echo "--- clients"
        head -20 /sys/kernel/debug/dri/0/clients 2>&1
        echo "--- full state"
        cat /sys/kernel/debug/dri/0/state 2>&1
    } | cw $OUT/dri_state_$tag.txt
    log "dri_state $tag written"
}

# ============================================================== ES PROBE ====
# wchan + per-thread CPU ticks + interrupt counters.  Three samples so
# "still loading", "wedged" and "idle waiting for input" can be told apart:
# an idle SDL_WaitEventTimeout shows futex and a slowly ticking main thread.
es_state() {
    tag=$1
    {
        echo "===== es_state $tag  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        for t in /proc/[0-9]*/comm ; do
            p=${t#/proc/} ; p=${p%/comm}
            case "$(cat $t 2>/dev/null)" in
                emulationstatio)
                    echo "--- pid=$p"
                    echo "wchan  =$(cat /proc/$p/wchan 2>/dev/null)"
                    echo "syscall=$(cat /proc/$p/syscall 2>/dev/null)"
                    awk '/^(State|Threads|VmRSS|voluntary_ctxt)/{print}' /proc/$p/status 2>/dev/null
                    echo "--- per-thread (tid / comm / state / wchan / cpu ticks)"
                    for th in /proc/$p/task/* ; do
                        echo "  ${th##*/} [$(cat $th/comm 2>/dev/null)] $(awk '{print $3}' $th/stat 2>/dev/null) $(cat $th/wchan 2>/dev/null) $(awk '{print $14+$15}' $th/stat 2>/dev/null)"
                    done | head -24
                    echo "--- all fds (a pulse socket would show up here)"
                    ls -l /proc/$p/fd 2>/dev/null | head -45
                    echo "--- unix sockets the system knows about"
                    grep -E "pulse|wayland|dbus" /proc/net/unix 2>/dev/null | head -8
                    echo "--- maps saved separately (es_maps_$tag.txt)"
                    cat /proc/$p/maps 2>/dev/null | cw $OUT/es_maps_$tag.txt
                    ;;
            esac
        done
        echo "--- interrupts (disp + gpu)"
        grep -iE "disp|lcd|dsi|vblank|tcon|mali|gpu|panfrost|job" /proc/interrupts 2>/dev/null | head -14
        echo "--- sound cards / audio daemons"
        cat /proc/asound/cards 2>&1 | head -6
        ps 2>/dev/null | grep -iE "pulse|pipewire|alsa|audio" | grep -v grep | head -5
        echo "--- load / processes"
        cat /proc/loadavg 2>/dev/null
        ps 2>/dev/null | head -14
    } | cw $OUT/es_state_$tag.txt
    log "es_state $tag written"
}

snap() { es_state "$1" ; dri_state "$1" ; }

# ============================================================== PIXEL PROOF ==
# v17 closed every other question: plane[89] holds fb=146 "allocated by
# emulationstatio" with crtc[94] enable=1 active=1 and tcon0 err=0.  The only
# thing left to know is whether those pixels are black.  fbdump re-exports the
# buffer through drmModeGetFB2 + drmPrimeHandleToFD + mmap, prints statistics
# and can write the raw frame to the channel so it can be turned into a PNG.
fbdump_now() {
    tag=$1 ; out=$2
    [ -f $CH/nopixel.off ] && { log "kms: nopixel.off, no fbdump" ; return 0 ; }
    [ -f $CH/fbdump ] || { log "kms: fbdump missing" ; return 1 ; }
    {
        echo "===== fbdump $tag  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        dri_holders
        if [ -n "$out" ] ; then
            echo "--- raw frame goes to $out"
            timeout 60 $CH/fbdump $OUT/$out 2>&1
        else
            timeout 60 $CH/fbdump 2>&1
        fi
        echo "--- exit=$?"
    } | cw $OUT/fbdump_$tag.txt
    log "kms: fbdump $tag done"
}

# A dup of a master DRM file outlives the process that created it: ES forks
# children (batocera-padsinfo, batocera-planemode...) which inherit its DRM fds,
# so kill -9 on ES alone left a master behind and v17's closing kmsprobe got
# "drmSetMaster rc=-1 Device or resource busy" followed by EACCES on every
# SetCrtc.  Kill every /dev/dri holder until the list is empty.
dri_kill_all() {
    n=0
    while [ $n -lt 12 ] ; do
        found=0
        for t in /proc/[0-9]*/comm ; do
            p=${t#/proc/} ; p=${p%/comm}
            if ls -l /proc/$p/fd 2>/dev/null | grep -q "/dev/dri" ; then
                found=1
                log "kms: dri holder pid $p ($(cat $t 2>/dev/null)) -> kill -9"
                kill -9 "$p" 2>/dev/null
            fi
        done
        [ "$found" = 0 ] && { log "kms: no /dev/dri holders left after ${n}s" ; return 0 ; }
        sleep 1
        n=$((n+1))
    done
    log "kms: /dev/dri holders STILL present after 12 s"
    return 1
}

kill_by_comm() {
    for t in /proc/[0-9]*/comm ; do
        p=${t#/proc/} ; p=${p%/comm}
        case "$(cat $t 2>/dev/null)" in
            "$1") log "kms: kill -9 pid $p ($1)" ; kill -9 "$p" 2>/dev/null ;;
        esac
    done
}

# ============================================================== IOCTL TRACE ==
# kmsiotrace.so hooks ioctl() in libc and counts DRM commands.  It is the only
# instrument that can see SDL's statically linked libdrm.  Smoke-tested with
# modetest BEFORE ES runs: if the tracer is broken we must know at t=10 s, not
# after wasting a whole boot.
iotrace_arm() {
    [ -f $CH/iotrace.off ] && { log "kms: iotrace.off -> no LD_PRELOAD" ; res "iotrace=off" ; return 1 ; }
    [ -f $CH/kmsiotrace.so ] || { log "kms: kmsiotrace.so missing" ; res "iotrace=missing" ; return 1 ; }
    cp -f $CH/kmsiotrace.so /tmp/kmsiotrace.so 2>/dev/null || { log "kms: cannot copy tracer to /tmp" ; res "iotrace=nocopy" ; return 1 ; }
    : > /tmp/kms_io.log 2>/dev/null
    rm -f /tmp/kms_io.log 2>/dev/null
    LD_PRELOAD=/tmp/kmsiotrace.so /usr/bin/modetest -M sunxi-drm -c >/dev/null 2>&1
    rc=$?
    got=$(grep -c 'KMSIOTRACE armed' /tmp/kms_io.log 2>/dev/null)
    io=$(grep -c 'SUM ' /tmp/kms_io.log 2>/dev/null)
    log "kms: tracer smoke test modetest rc=$rc armed=$got sum_lines=$io"
    if [ "$got" -gt 0 ] ; then
        res "iotrace=armed"
        vis "IOCTL TRACER ARMED (smoke test ok)"
        return 0
    fi
    res "iotrace=DEAD"
    vis "IOCTL TRACER FAILED ITS SMOKE TEST"
    return 1
}

uipress_now() {
    [ -f $CH/nouinput.off ] && return 0
    [ -f $CH/uipress ] || { log "kms: uipress missing" ; return 1 ; }
    cp -f $CH/uipress /tmp/uipress 2>/dev/null
    chmod +x /tmp/uipress 2>/dev/null
    log "kms: uipress $*"
    /tmp/uipress "$@" >> /tmp/kms_ui.log 2>&1
    log "kms: uipress rc=$? out=[$(tr '\n' '|' < /tmp/kms_ui.log 2>/dev/null | tail -c 200)]"
}

# ------------------------------------------------------- controller mapping --
# ES reads es_input.cfg exactly once, at startup.  So this must run after
# /userdata is mounted and before launch_es - hence it is called from
# es_on_kms(), not from the top of the script where /userdata is still absent.
ES_CFG_DIR=/userdata/system/configs/emulationstation
ES_CFG=$ES_CFG_DIR/es_input.cfg

es_input_provision() {
    if [ -f $CH/es_input.cfg.off ] ; then
        log "input: es_input.cfg.off present, not installing the mapping"
        return 0
    fi
    if [ ! -f $CH/es_input.cfg ] ; then
        log "input: es_input.cfg MISSING from the channel - ES stays unconfigured"
        return 1
    fi
    mkdir -p $ES_CFG_DIR 2>/dev/null

    if cmp -s $CH/es_input.cfg $ES_CFG ; then
        log "input: mapping already current, $(wc -c < $ES_CFG 2>/dev/null) B"
        return 0
    fi
    # keep whatever was there for one boot so a bad mapping can be diffed
    [ -f $ES_CFG ] && cp -f $ES_CFG $ES_CFG.prev 2>/dev/null

    if cp -f $CH/es_input.cfg $ES_CFG 2>/dev/null ; then
        log "input: installed es_input.cfg, $(wc -c < $ES_CFG 2>/dev/null) B, guid 19000000330100008811000000000000"
        return 0
    fi
    log "input: FAILED to write $ES_CFG (dir present=$([ -d $ES_CFG_DIR ] && echo yes || echo no))"
    return 1
}

es_on_kms() {
    stage "es"
    for p in labwc labwc-launch splash-mpv fbv emulationstatio dbus-run-sessio ; do
        kill_by_comm "$p"
    done
    sleep 2

    # v17 launched ES at uptime 15.98 while /userdata (p6) only mounted at
    # 20.14, so verifyHomeFolderExists() ran against a read-only rootfs and
    # every setting was read from defaults.  Wait for the real thing first.
    i=0
    while [ ! -d /userdata/system ] && [ $i -lt 40 ] ; do sleep 1 ; i=$((i+1)) ; done
    log "kms: /userdata/system present after ${i}s wait"

    # v21: the pad mapping has to be on disk before ES opens its config
    es_input_provision

    . /etc/profile.d/xdg.sh 2>/dev/null
    export HOME=/userdata/system
    # SDL 2.32 only knows SDL_KMSDRM_DEVICE_INDEX and SDL_KMSDRM_REQUIRE_DRM_MASTER
    export SDL_VIDEODRIVER=kmsdrm
    export SDL_KMSDRM_DEVICE_INDEX=0
    export SDL_KMSDRM_REQUIRE_DRM_MASTER=1
    export SDL_NOMOUSE=1
    unset WAYLAND_DISPLAY DISPLAY

    if [ ! -f $CH/audio.on ] ; then
        export SDL_AUDIODRIVER=dummy
        log "kms: SDL_AUDIODRIVER=dummy (audio lock taken out of the picture)"
    fi
    # Mesa's own swap throttling, independent of SDL's swap interval
    export vblank_mode=0
    log "kms: vblank_mode=0"

    if iotrace_arm ; then
        export LD_PRELOAD=/tmp/kmsiotrace.so
    fi

    echo "started $(date) uptime=$(cut -d' ' -f1 /proc/uptime)" | cw $OUT/es.marker
    # ---- rotation ----------------------------------------------------------
    # The panel has exactly one mode, 720x960, i.e. it is portrait-native and
    # ES therefore lays the UI out as a portrait 720x960 screen.  ES carries a
    # rotation switch of its own -- the binary contains the strings
    # "screenrotate", "ScreenRotate" and "Invalid screenrotate supplied." --
    # and it works the way we need: the KMS mode stays 720x960 and ES rotates
    # the render, so the UI comes out as a logical 960x720 landscape.
    #
    #   0 = 0 deg  1 = 90 deg  2 = 180 deg  3 = 270 deg
    #
    # 1 and 3 are the two landscape directions; if the UI comes out upside
    # down, put 3 in rotate.cfg (or 1 to come back).  rotate.cfg is a plain
    # one-character file on the boot partition, so it can be changed without
    # touching this script or reflashing anything.
    ROT=1
    if [ -f $CH/rotate.cfg ] ; then
        _r=$(tr -dc '0-3' < $CH/rotate.cfg 2>/dev/null | head -c 1)
        [ -n "$_r" ] && ROT=$_r
    fi

    log "kms: launching /usr/bin/emulationstation (kmsdrm idx 0, leash=${ES_SECS}s, screenrotate=$ROT)"
    vis "ES STARTING - IT NEEDS ~60 s BEFORE ANYTHING CAN APPEAR"
    vis "rotation $ROT (1 = landscape, 3 = landscape the other way)"
    cd /userdata 2>/dev/null
    # ---- locale -------------------------------------------------------------
    # ES loads its UI strings with gettext from
    # /usr/share/locale/<lang>/LC_MESSAGES/emulationstation2.mo.  gettext keys
    # off LANG/LC_ALL, and this script launches the binary directly instead of
    # going through batocera's wrapper, so the environment was empty and every
    # locale fell back to C -> English UI even with system.language=zh_CN.
    # Evidence from the ES log: "TTS::setLanguage() ... zh_CN (Mandarin)" only
    # appears once LANG is exported, and ${lang} in theme paths already
    # resolved to "zh" before that - ES knew the language, gettext did not.
    _esl=$(batocera-settings-get system.language 2>/dev/null)
    [ -n "$_esl" ] || _esl=en_US
    export LANG="${_esl}.UTF-8" LC_ALL="${_esl}.UTF-8"
    log "kms: locale LANG=$LANG (from system.language=$_esl)"
    # LOG TO TMPFS: a vfat write error must never be able to turn this redirect
    # into "cannot create" (that is what produced the fake rc=2 in v14).
    launch_es() {
        stdbuf -o0 -e0 timeout -k 5 $ES_SECS dbus-run-session -- \
            /usr/bin/emulationstation --no-splash --debug $1 > /tmp/kms_es.log 2>&1
    }
    launch_es "--screenrotate $ROT"
    rc=$?
    # A rejected flag must not leave a black panel behind: ES prints
    # "Invalid screenrotate supplied." and exits, so fall back to no rotation.
    if [ "$rc" != "0" ] && grep -qi "invalid screenrotate" /tmp/kms_es.log 2>/dev/null ; then
        log "kms: ES REJECTED --screenrotate $ROT, relaunching without rotation"
        vis "rotation flag rejected - falling back to portrait"
        launch_es ""
        rc=$?
    fi
    sz=$(wc -c < /tmp/kms_es.log 2>/dev/null)
    # The tracer prints only the first 24 of each command, so a line count is
    # NOT the call count.  The cumulative "SUM" line is the only honest source:
    #   SUM pid=1608 setcrtc=1(ok1) pageflip=0(ok0) atomic=0(ok0) addfb=...
    slast=$(grep 'SUM ' /tmp/kms_io.log 2>/dev/null | tail -1)
    sset=$(echo "$slast" | sed -n 's/.* setcrtc=\([0-9]*\).*/\1/p')
    sflip=$(echo "$slast" | sed -n 's/.* pageflip=\([0-9]*\).*/\1/p')
    satom=$(echo "$slast" | sed -n 's/.* atomic=\([0-9]*\).*/\1/p')
    saddfb2=$(echo "$slast" | sed -n 's/.* addfb2=\([0-9]*\).*/\1/p')
    [ -n "$sset" ] || sset="?"
    [ -n "$sflip" ] || sflip="?"
    [ -n "$satom" ] || satom="?"
    [ -n "$saddfb2" ] || saddfb2="?"
    log "kms: ES returned $rc, log $sz bytes"
    log "kms: ioctl totals setcrtc=$sset pageflip=$sflip atomic=$satom addfb2=$saddfb2"
    log "kms: ioctl last SUM | $slast"
    cp -f /tmp/kms_es.log $OUT/kms_es.log 2>/dev/null || cat /tmp/kms_es.log | cw $OUT/kms_es.log
    cp -f /tmp/kms_io.log $OUT/kms_io.log 2>/dev/null || cat /tmp/kms_io.log | cw $OUT/kms_io.log
    {
        echo "rc=$rc  uptime=$(cut -d' ' -f1 /proc/uptime)"
        echo "kms_es.log bytes: $sz"
        echo "iotrace totals: setcrtc=$sset pageflip=$sflip atomic=$satom addfb2=$saddfb2"
        echo "iotrace last SUM line: $slast"
        echo "tracer processes armed: $(grep -c 'KMSIOTRACE armed' /tmp/kms_io.log 2>/dev/null)"
        echo "--- every SETCRTC / PAGE_FLIP / ATOMIC line (first 60)"
        grep -E 'SETCRTC|PAGE_FLIP|ATOMIC' /tmp/kms_io.log 2>/dev/null | head -60
        echo "--- last 12 SUM lines"
        grep 'SUM ' /tmp/kms_io.log 2>/dev/null | tail -12
        echo "--- any FAIL"
        grep 'FAIL' /tmp/kms_io.log 2>/dev/null | head -20
        echo "--- uipress output"
        cat /tmp/kms_ui.log 2>/dev/null | tail -30
        echo "--- tail of ES log"
        tail -30 /tmp/kms_es.log 2>/dev/null
        echo "--- dmesg tail"
        dmesg | tail -30
    } | cw $OUT/es_verdict.txt
    res "es_rc=$rc"
    res "iotrace_setcrtc=$sset"
    res "iotrace_pageflip=$sflip"
    res "iotrace_atomic=$satom"
    vis "ES rc=$rc  setcrtc=$sset pageflip=$sflip atomic=$satom"
    stage "es done rc=$rc"
}

# ------------------------------------------------------------------ finish --
fini() {
    # make sure the console is ours again before printing anything
    for p in emulationstatio dbus-run-sessio uipress ; do kill_by_comm "$p" ; done
    sleep 2
    # ...but killing ES is not enough, its forked children hold dups of the
    # master DRM file (that is what broke v17's end marker).
    dri_kill_all

    # Closing marker: ES is dead, so kmsprobe can take master cleanly and paint
    # the panel.  If the user sees colours here, the panel path is alive and a
    # black screen during the ES phase really did belong to ES.
    if [ ! -f $CH/endprobe.off ] && [ -f $CH/kmsprobe ] ; then
        vis "FINAL CHECK - THE PANEL WILL NOW FLASH RED, BLUE, GREEN, WHITE"
        {
            echo "===== endprobe  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
            echo "--- who still has /dev/dri"
            dri_holders
            echo "--- clients"
            head -10 /sys/kernel/debug/dri/0/clients 2>&1
            timeout 40 $CH/kmsprobe 2>&1
            echo "--- exit=$?"
            plane_owners
        } > /tmp/ep.txt 2>&1
        cat /tmp/ep.txt | cw $OUT/endprobe.txt
        grep -E "SETCRTC (RED|BLUE)|flips_completed|fps|drmSetMaster" /tmp/ep.txt 2>/dev/null | while read -r l ; do vis "probe: $l" ; done
    fi

    {
        echo "===== final  uptime=$(cut -d' ' -f1 /proc/uptime) ====="
        echo "--- res"; cat /tmp/res.txt 2>/dev/null
        echo "--- files"; ls -l $CH 2>&1 | head -30
        echo "--- run.log"; tail -70 $LOG 2>&1
        echo "--- /userdata fallback"; ls -l $UD 2>&1 | head
        echo "--- mmc / fat errors this boot"
        dmesg | grep -iE "mmc|vfat|FAT-fs|remount|I/O error|EXT4" | tail -25
        echo "--- dmesg tail"; dmesg | tail -40
    } | cw $OUT/final.txt
    sync
    vis "---------------- v19 SUMMARY ----------------"
    while read -r l ; do vis "$l" ; done < /tmp/res.txt 2>/dev/null
    vis "ALL DONE - LOGS WRITTEN - SAFE TO POWER OFF NOW"
}

# ================================================================ SCHEDULE ==
# One serial chain.  Timers are relative to es_on_kms, not to boot, so they stay
# aligned even if the probe phase grows.
if [ -f $CH/estart.on ] ; then
    ( sleep 5
      vis "ES is starting.  It needs ~60 s before anything can appear."
      vis "wifi comes up on its own; the address is DHCP, use find_handheld.ps1"
      vis "password is linux.  A black panel for the first minute is normal." ) &

    (
        # Light instrumentation only.  "Is ES alive?" is answered.  This
        # round's question is the cable, and that one is answered by
        # /mnt/ch/usbwatch.txt, which a527-usbnet.sh rewrites every 20 s.
        ( sleep 45 ; snap a ) &
        ( sleep 70 ; fbdump_now p1 "" ) &
        # 95 s in, the tracer's SUM line says whether ES is flipping every
        # frame (a live UI does ~3600 pageflips a minute) or went quiet after
        # the first one the way it did in v17.
        ( sleep 95 ; snap b ) &
        # Mirror the ES log to the card, but only when it has actually grown:
        # this is a vfat partition on a slow card and it has already eaten one
        # round to corruption.  cw() is the v16-safe writer (unique temp name,
        # remount repair, /userdata fallback).
        ( last=0
          while : ; do
              sleep 120
              sz=$(wc -c < /tmp/kms_es.log 2>/dev/null)
              if [ -n "$sz" ] && [ "$sz" != "$last" ] ; then
                  cat /tmp/kms_es.log 2>/dev/null | cw $OUT/kms_es.log
                  cat /tmp/kms_io.log  2>/dev/null | cw $OUT/kms_io.log
                  last=$sz
              fi
          done ) &
        es_on_kms
        fini ) &
fi

# ================================================================ JOYPAD ====
stage "joypad"
if [ ! -f $CH/joypad.off ] && [ -f $CH/rgp_joypad.ko ] ; then
    insmod $CH/rgp_joypad.ko 2>/tmp/jp.err && log "joypad insmod OK" \
        || log "joypad insmod FAILED: $(cat /tmp/jp.err 2>/dev/null)"
fi

# ================================================================= AUDIO ====
# v18 flips this to ON by default.  ES links libpulse, Window::update() calls
# AudioManager::update() on every frame, and this board has no sound device at
# all - an audio lock that never wakes would freeze the main thread in a futex
# right after the first frame, which is exactly what v17 measured.  audio.on
# restores the old behaviour.
if [ -f $CH/audio.on ] ; then
    log "audio.on -> S06audio left alone, SDL_AUDIODRIVER not forced"
elif [ -f /etc/init.d/S06audio ] ; then
    printf '#!/bin/sh\n# masked by a527 extra.sh v18 (audio deadlock test)\nexit 0\n' > /etc/init.d/S06audio
    chmod +x /etc/init.d/S06audio 2>/dev/null
    log "S06audio masked (v18 default; create audio.on to keep it)"
fi

# ================================================================== WIFI ====
stage "wifi"

WLOG=$CH/wifi.log
: > $WLOG 2>/dev/null

# separate file on purpose: this half of the boot is the one that needs a
# post-mortem when the radio does not come up, and wifi.log is small enough to
# read straight off the card.
wlog() {
    printf '[wifi %s] %s\n' "$(cut -d' ' -f1 /proc/uptime)" "$*" >> $WLOG 2>/dev/null
    log "wifi: $*"
}

has_wlan() { grep -q '^ *wlan' /proc/net/dev 2>/dev/null ; }

# true when some wlan interface already carries an IPv4 address - that is the
# only thing that matters, because sshd is already listening by then
has_wlan4() { ip -o -4 addr show 2>/dev/null | grep -q ' wlan' ; }

load_mod() {   # $1 = .ko on the channel, $2 = module name for modprobe, $3.. = params
    ko=$1 ; mn=$2
    shift 2
    if [ -f "$ko" ] ; then
        if insmod "$ko" "$@" 2>/tmp/w.err ; then
            wlog "insmod $(basename "$ko") $* OK"
            return 0
        fi
        wlog "insmod $(basename "$ko") FAILED: $(cat /tmp/w.err 2>/dev/null)"
        # One retry with no parameters at all.  A single rejected parameter name
        # or type aborts the entire insmod, and losing the radio over a typo in
        # an UNVERIFIED power-management fix would waste the whole boot.
        if [ "$#" -gt 0 ] ; then
            if insmod "$ko" 2>/tmp/w.err2 ; then
                wlog "insmod $(basename "$ko") with NO params OK (the params above were rejected)"
                return 0
            fi
            wlog "insmod $(basename "$ko") with NO params also FAILED: $(cat /tmp/w.err2 2>/dev/null)"
        fi
        return 1
    fi
    if modprobe "$mn" >/dev/null 2>&1 ; then
        wlog "modprobe $mn OK"
        return 0
    fi
    wlog "no $ko and modprobe $mn failed too"
    return 1
}

wait_wlan() {  # $1 = seconds to wait
    i=0
    while [ "$i" -lt "$1" ] ; do
        has_wlan && return 0
        sleep 1
        i=$((i + 1))
    done
    return 1
}

# tr -d '\r' is not cosmetic: wifi.cfg is edited on Windows, and a CRLF line
# ending would hand connman a passphrase with a trailing \r - association then
# fails with nothing useful in any log.
cfgval() { sed -n "s/^$1=//p" $CH/wifi.cfg 2>/dev/null | head -n 1 | tr -d '\r' ; }

# literal prefix match on the key, so dots in "wifi.ssid" are not regex
setkv() {      # $1 file, $2 key, $3 value
    f=$1 ; k=$2 ; v=$3
    [ -f "$f" ] || : > "$f"
    awk -v k="$k" -v v="$v" '
        index($0, k"=") == 1 { if (!done) { print k"="v ; done = 1 } ; next }
        { print }
        END { if (!done) print k"="v }
    ' "$f" > "$f.v22" 2>/dev/null && mv -f "$f.v22" "$f"
    return 0
}

# ------------------------------------------------------- heartbeat (v29) ---
# Outside the wifi branch on purpose: with wifi.off there is no shell and no
# other channel, so the 100-byte beat line is the ONLY evidence a wifi-less
# boot can leave behind.  v28 armed it inside the else-branch and that boot
# produced no beat.txt at all.
arm_beat() {
    [ -f $CH/hb.off ] && return 0
    : > $CH/beat.txt 2>/dev/null
    ( n=0
      while [ "$n" -lt 80 ] ; do
          _dc=$(ps -eo stat 2>/dev/null | grep -c '^D')
          [ -n "$_dc" ] || _dc=0
          printf '%s stage=%s wlan4=%s mods=%s D=%s load=%s\n' \
              "$(cut -d' ' -f1 /proc/uptime)" \
              "$(cat $CH/stage.txt 2>/dev/null)" \
              "$(ip -o -4 addr show 2>/dev/null | grep -c ' wlan')" \
              "$(lsmod 2>/dev/null | grep -cE '8723|aic')" \
              "$_dc" \
              "$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)" \
              >> $CH/beat.txt 2>/dev/null
          # no sync: a full flush at the moment tasks are already blocked is
          # the worst possible thing to do, and 100 bytes can wait
          sleep 15
          n=$((n + 1))
      done ) &

    # err.txt: only appears if the kernel actually complains, so the steady
    # state cost is zero card I/O - dmesg is read out of kernel memory.
    ( while : ; do
          _e=$(dmesg 2>/dev/null | tail -40 \
                | grep -iE 'mmc[0-9]:|mmc_blk|I/O error|timed out|timeout|blocked for more than|kernel BUG|Unable to handle' )
          if [ -n "$_e" ] ; then
              printf '=== %s uptime=%s\n%s\n' "$(date)" \
                  "$(cut -d' ' -f1 /proc/uptime)" "$_e" >> $CH/err.txt 2>/dev/null
              sync
          fi
          sleep 20
      done ) &
    wlog "heartbeat + D-state watchdog armed (beat.txt), err.txt on demand"
}

# ----------------------------------------------------- calm the radio (v29) --
# THE NEW SUSPECT.  dmesg is full of this, over and over, for as long as the
# link is up:
#     rtw_set_ps_mode(wlan1) Enter 802.11 power save - WIFI-TRAFFIC_IDLE
#     rtw_set_ps_mode(wlan1) Leave 802.11 power save - WIFI-LPS_CTRL_*
#     rtl8723d_set_FwPwrMode_cmd(): FW LPS mode = 2 / 0
# Every transition reprograms the firmware and re-clocks the SDIO side.  The
# stall is a block request to mmc0 that never completes and never errors - what
# a lost clock looks like, not what a failing card looks like.  If the two mmc
# hosts share PLL_PERI0, an SDIO clock change during an SD transfer would do
# exactly that.  Whether or not that is the mechanism, the radio has no reason
# to power-save on a handheld that is plugged into a wall most of the time, so
# turn it off and see if the stall goes with it.
calm_radio() {
    has_wlan || { log "calm: no wlan interface, nothing to calm" ; return 0 ; }
    for _w in wlan0 wlan1 ; do
        [ -e /sys/class/net/$_w ] || continue
        if iw dev $_w set power_save off 2>/dev/null ; then
            log "calm: $_w power_save off"
        else
            log "calm: $_w power_save off FAILED"
        fi
    done
    log "calm: iw dev wlan0 get power_save -> $(iw dev wlan0 get power_save 2>&1 | head -1)"
}

if [ -f $CH/wifi.off ] ; then
    wlog "wifi.off present - driver not loaded, wifi settings untouched"
    arm_beat
else
    # ---- 1. get a wlan interface up -------------------------------------
    # S08connman runs after this script and its wifi_enable() gives up after
    # 15 s if /proc/net/dev has no wlan line, so the module has to be in now.
    if has_wlan ; then
        wlog "wlan already present before any insmod"
    else
        # Exactly ONE vendor driver per boot.
        # v21 fell back from 8723ds to the AIC8800 pair inside the same boot and
        # the machine froze a few seconds after ES appeared.  Both drivers are
        # legitimately built for this kernel (vermagic=5.15.147 SMP preempt
        # mod_unload aarch64, and channel/8723ds.ko is byte-identical to the
        # vendor copy), so the fault is in probing - and probing two radios in
        # one boot produces a log nobody can read.  Pick one with mod= in
        # wifi.cfg: mod=8723ds (default) | mod=aic8800 | mod=none
        WMOD=$(cfgval mod)
        [ -n "$WMOD" ] || WMOD=8723ds
        wlog "wifimod selected: $WMOD  (change with mod= in wifi.cfg)"
        case "$WMOD" in
            8723ds)
                # ---- THE FIX for the 2026-11-27 freeze --------------------
                # That boot's dmesg ends here and then there is nothing at all:
                #   [57.455756] RTW: ==>rtw_ps_processor .fw_state(8)
                #   [57.456437] RTW: ==>ips_enter cnts:4
                #   [57.456448] RTW: nolinked power save enter
                #   [57.456454] RTW: ===> rtw_ips_pwr_down...................
                #   [57.479546] RTW: <=== rtw_ips_pwr_down....... in 24ms
                # No oops, no hung-task print, and the independent snapshot
                # monitors stopped writing too - so the whole box died, not
                # just ES.  The 4th IPS entry never came back; the wake-up at
                # t=54 had to power the chip on and re-download firmware
                # (write_fw:1, 284 ms), and that up/down cycle is what wedges
                # SDIO in the end.  With no AP associated the driver does this
                # on a timer, so it always ends the same way.
                # rtw_ips_mode=0 = IPS_NONE, rtw_lps_level=0 = no leisure PS.
                #
                # Both names were verified against the binary before shipping:
                #   grep -a -o 'parm=[A-Za-z0-9_:.-]*' channel/8723ds.ko
                #     parm=rtw_ips_mode:The default IPS mode   parmtype=...:int
                #     parm=rtw_lps_level:The default LPS level parmtype=...:int
                #     parm=rtw_btcoex_enable:BT co-existence on/off, 0:off,1:on,2:by efuse
                # so a rejected-parameter abort is not the likely story - but
                # load_mod() retries with no parameters anyway, because that
                # failure mode would cost a whole boot to discover.
                #
                # rtw_btcoex_enable=0 is new in v22: this is a combo radio, the
                # board exposes a sunxi-bt rfkill, and BT co-existence on a
                # half-wired BT side is a cheap thing to rule out.
                #
                # rtw_drv_log_level=1 is new in v26.  Default is 4 (_DRV_INFO_)
                # and this driver prints "Turbo EDCA" every 2 s plus a line for
                # every power-save transition, so the ring buffer changed
                # constantly - which meant the v25 dmesg mirror wrote 4 KB to
                # the card every 10 s for the whole session.  That is a lot of
                # FAT traffic on a card that shares an mmc host with the radio.
                # Verified in the binary: parm=rtw_drv_log_level:set log level
                # when insert driver module, default log level is _DRV_INFO_ = 4
                # Override the whole set from wifi.cfg with
                #     modp=rtw_ips_mode=0 rtw_lps_level=0
                WP=$(cfgval modp)
                [ -n "$WP" ] || WP="rtw_ips_mode=0 rtw_lps_level=0 rtw_btcoex_enable=0 rtw_drv_log_level=1"
                wlog "8723ds params: $WP"
                load_mod $CH/8723ds.ko 8723ds $WP
                if wait_wlan 25 ; then
                    wlog "wlan up after 8723ds"
                else
                    wlog "NO wlan after 8723ds (waited 25 s)"
                fi
                ;;
            aic8800)
                load_mod $CH/aic8800_bsp.ko  aic8800_bsp
                sleep 1
                load_mod $CH/aic8800_fdrv.ko aic8800_fdrv
                if wait_wlan 25 ; then
                    wlog "wlan up after aic8800"
                else
                    wlog "NO wlan after aic8800 (waited 25 s)"
                fi
                ;;
            none)
                wlog "mod=none - no wifi driver loaded on purpose"
                ;;
            *)
                wlog "unknown mod=$WMOD - nothing loaded"
                ;;
        esac
        wlog "dmesg after driver load: $(dmesg 2>/dev/null | tail -12 | tr '\n' '|')"
    fi
    wlog "links: $(ip -o link 2>/dev/null | cut -d: -f2 | tr '\n' ' ')"
    if command -v rfkill >/dev/null 2>&1 ; then
        rfkill unblock all 2>/dev/null
        wlog "rfkill: $(rfkill list 2>/dev/null | tr '\n' ' ')"
    fi

    # ---- 2. what can the radio actually hear? ---------------------------
    # This runs BEFORE connman owns the interface, so a plain nl80211 scan is
    # available without fighting wpa_supplicant.  It answers the one question
    # the PC cannot: the host adapter in this workshop sees
    # "360JDCWiFi-E378-5G" and never the 2.4 GHz name, even with the 2.4 GHz
    # radio enabled - twice confirmed.  scan.txt settles it from the device.
    WIF=$(ls /sys/class/net 2>/dev/null | grep '^wlan' | head -n 1)
    [ -n "$WIF" ] || WIF=wlan0
    ip link set "$WIF" up 2>/dev/null
    rfkill unblock all 2>/dev/null

    {
        echo "=== scan  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)  iface=$WIF"
        echo "--- iw present: $(command -v iw 2>/dev/null || echo NO)"
        echo "--- iw reg get"
        iw reg get 2>&1
        echo "--- supported interface modes (AP here would allow hostapd; there is none)"
        iw list 2>/dev/null | sed -n '/Supported interface modes/,/Band [0-9]/p' | head -20
        echo "--- ip link"
        ip -o link 2>&1
        echo "--- scan result: SSID / freq / signal"
    } > /tmp/scan.txt 2>&1

    if command -v iw >/dev/null 2>&1 ; then
        # iw scan has no timeout of its own and a sulking driver can sit in it
        # forever; the whole boot must not depend on that.
        TO=""
        command -v timeout >/dev/null 2>&1 && TO="timeout 25"
        _try=0
        while [ "$_try" -lt 3 ] ; do
            _try=$((_try + 1))
            if $TO iw dev "$WIF" scan > /tmp/scan.raw 2>/tmp/scan.err ; then
                echo "scan attempt $_try: OK" >> /tmp/scan.txt
                break
            fi
            echo "scan attempt $_try: FAILED $(cat /tmp/scan.err 2>/dev/null)" >> /tmp/scan.txt
            sleep 2
        done
        # iw prints freq and signal BEFORE the SSID line, so hold them and emit
        # one line per BSS when the SSID arrives.
        awk '
            /^\tfreq: /   { f = $2 }
            /^\tsignal: / { g = $2 }
            /^\tSSID: /   { s = $0 ; sub(/^\tSSID: /, "", s) ; if (s == "") s = "<hidden>" ; printf "%-34s freq=%-6s %s dBm\n", s, f, g }
        ' /tmp/scan.raw 2>/dev/null | sort -u >> /tmp/scan.txt 2>&1
    else
        echo "iw missing - no scan possible" >> /tmp/scan.txt
    fi
    cat /tmp/scan.txt | cw $OUT/scan.txt
    sync
    wlog "scan: $(grep -c 'dBm' /tmp/scan.txt 2>/dev/null) BSS heard, scan.txt is on the card"
    # echo the verdict per configured SSID into the small log as well, because
    # scan.txt is long and wifi.log is the file that gets read first
    for _s in "$(cfgval ssid)" "$(cfgval ssid2)" "$(cfgval ssid3)" ; do
        [ -n "$_s" ] || continue
        if grep -qF "$_s" /tmp/scan.txt 2>/dev/null ; then
            wlog "scan: [$_s] IS visible to the handheld"
        else
            wlog "scan: [$_s] NOT visible to the handheld"
        fi
    done

    # ---- 3. build the SSID slots ----------------------------------------
    # /etc/init.d/S08connman's wifi_slots() walks wifi.ssid, wifi2.ssid,
    # wifi3.ssid ... and writes one /var/lib/connman/batocera_wifiN.config per
    # slot, all with Autoconnect=true.  So BOTH band names can be configured at
    # once with the same passphrase and connman chooses whichever is in range -
    # no guessing, no fallback logic of ours to get wrong.
    BC=/userdata/system/batocera.conf
    i=0
    while [ ! -d /userdata/system ] && [ $i -lt 60 ] ; do sleep 1 ; i=$((i+1)) ; done
    wlog "/userdata/system ready after ${i}s"

    if [ ! -f $BC ] && [ -f /boot/batocera-boot.conf ] ; then
        cp -f /boot/batocera-boot.conf $BC 2>/dev/null \
            && wlog "seeded $BC from /boot/batocera-boot.conf"
    fi

    CTRY=$(cfgval country)
    [ -n "$CTRY" ] || CTRY=CN

    TAB=$(printf '\t')
    : > /tmp/slots.txt
    addslot() {   # $1 ssid, $2 key -- ignored if empty, deduplicated
        [ -n "$1" ] || return 1
        awk -F"$TAB" -v s="$1" '$1 == s { f = 1 } END { if (f) exit 0 ; exit 1 }' \
            /tmp/slots.txt 2>/dev/null && return 1
        printf '%s\t%s\n' "$1" "$2" >> /tmp/slots.txt
        return 0
    }
    addslot "$(cfgval ssid)"  "$(cfgval key)"
    addslot "$(cfgval ssid2)" "$(cfgval key2)"
    addslot "$(cfgval ssid3)" "$(cfgval key3)"
    # A "360JDC*" network the handheld can hear but that is not configured yet
    # (a renamed 2.4 GHz SSID, say) is added with the primary passphrase.  It
    # cannot hurt: if the key is wrong connman simply never associates.
    for _s in $(awk '/dBm/ { print $1 }' /tmp/scan.txt 2>/dev/null | grep '^360JDC') ; do
        addslot "$_s" "$(cfgval key)"
    done

    NS=$(grep -c . /tmp/slots.txt 2>/dev/null)
    if [ "${NS:-0}" -lt 1 ] ; then
        wlog "no ssid= in wifi.cfg - wifi settings left alone"
    else
        n=0
        while IFS="$TAB" read -r _s _k ; do
            [ -n "$_s" ] || continue
            n=$((n + 1))
            if [ "$n" = 1 ] ; then
                setkv $BC wifi.ssid "$_s"
                setkv $BC wifi.key  "$_k"
            else
                setkv $BC "wifi$n.ssid" "$_s"
                setkv $BC "wifi$n.key"  "$_k"
            fi
        done < /tmp/slots.txt
        # a previous round may have left higher slots behind; drop them, or
        # connman keeps trying a network nobody meant to configure
        _d=$((n + 1))
        while [ "$_d" -le 8 ] ; do
            awk -v k="wifi$_d." 'index($0, k) == 1 { next } { print }' \
                $BC > $BC.v22 2>/dev/null && mv -f $BC.v22 $BC
            _d=$((_d + 1))
        done
        setkv $BC wifi.enabled 1
        setkv $BC wifi.country "$CTRY"
        setkv $BC system.ssh.enabled 1
        wlog "batocera.conf: $n slot(s) -> $(cut -f1 /tmp/slots.txt | tr '\n' ' ')"
        wlog "verify: $(grep -E '^wifi\.|^wifi[0-9]+\.|^system\.ssh\.' $BC 2>/dev/null \
                 | sed 's/^\(wifi[0-9]*\.key=\).*/\1<redacted>/' | tr '\n' ' ')"
    fi

    # ---- 4. post-mortem, written several times, each time followed by sync
    # v21 wrote net.txt once at 90 s; a death at 60 s left nothing.  These are
    # cumulative: read the highest netNNN.txt that exists.
    netdump() {   # $1 = suffix
        {
            echo "=== net$1  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)"
            echo "--- ip -4 addr"        ; ip -o -4 addr show 2>&1
            echo "--- ip route"          ; ip route 2>&1
            echo "--- ip route get 1.1.1.1" ; ip route get 1.1.1.1 2>&1
            echo "--- rfkill"            ; rfkill list 2>&1
            echo "--- /proc/net/dev"     ; cat /proc/net/dev 2>&1
            echo "--- iw dev"            ; iw dev 2>&1
            echo "--- connman technologies" ; connmanctl technologies 2>&1
            echo "--- connman state"     ; connmanctl state 2>&1
            echo "--- connman services"  ; connmanctl services 2>&1
            echo "--- service detail"
            for _svc in $(connmanctl services 2>/dev/null | awk '{ print $NF }' \
                              | grep '^wifi_') ; do
                echo "  [$_svc]"
                connmanctl services "$_svc" 2>&1 | sed 's/^/    /'
            done
            echo "--- /var/lib/connman"
            ls -l /var/lib/connman 2>&1
            for _f in /var/lib/connman/batocera_wifi*.config ; do
                [ -f "$_f" ] && { echo "  [$_f]" ; sed 's/^/    /' "$_f" ; }
            done
            echo "--- wpa_supplicant"    ; ls -l /var/run/wpa_supplicant 2>&1
            echo "--- dropbear pid"      ; pidof dropbear 2>&1
            echo "--- listen on 22"      ; grep -c ':0016' /proc/net/tcp 2>&1
            echo "--- wifi modules"      ; lsmod 2>&1 | grep -E '8723|aic'
            echo "--- dmesg tail"
            dmesg 2>/dev/null | tail -30
        } | cw $OUT/net$1.txt
        sync
    }
    # Publish the address where it can be read without ssh, and teach the
    # workshop PC this box's MAC <-> IP so the address can be found from the
    # host side even if the DHCP lease changes.  Discovery cost this round an
    # hour because the address turned out to be 192.168.0.26 and not the static
    # one we had guessed.
    HOSTIP=$(cfgval host.ip) ; [ -n "$HOSTIP" ] || HOSTIP=192.168.0.33
    ip_publish() {   # $1 = suffix
        {
            echo "=== ip$1  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)"
            echo "--- wlan addresses"
            ip -o -4 addr show 2>&1 | grep ' wlan'
            echo "--- route"
            ip route 2>&1
            echo "--- link per interface (ssid/bssid/signal = really associated)"
            for _w in $(ls /sys/class/net 2>/dev/null | grep '^wlan') ; do
                echo "  [$_w]"
                iw dev "$_w" link 2>&1 | sed 's/^/    /'
            done
            echo "--- online service"
            connmanctl services 2>/dev/null | grep '^\*'
            echo "--- hostname"; hostname 2>&1
        } | cw $OUT/ip$1.txt
        if has_wlan4 && command -v ping >/dev/null 2>&1 ; then
            # one echo is enough for the PC to learn the mapping
            ping -c 2 -W 2 "$HOSTIP"     >/dev/null 2>&1
            ping -c 2 -W 2 192.168.0.1   >/dev/null 2>&1
        fi
        sync
    }

    # Plain `( ... ) &` on purpose: a backgrounded subshell is the one mechanism
    # that has always worked here.  setsid did not - see the 2026-11-27
    # switch1.log, where the watchdog was armed and then never ran at all.
    ( sleep 60  ; netdump 60  ) &
    ( sleep 120 ; netdump 120 ) &
    ( sleep 360 ; netdump 360 ) &
    wlog "net60/120/240.txt will be written after boot"
    ( sleep 45  ; ip_publish 45  ) &
    ( sleep 100 ; ip_publish 100 ) &
    ( sleep 340 ; ip_publish 340 ) &
    wlog "ip45/100/200.txt will be written after boot (host.ip=$HOSTIP)"

    # ---- 5. heartbeat: pins a freeze to a 15 s window --------------------
    # v29: the body moved out to arm_beat(), because in v28 it lived inside
    # this wifi-only else-branch and wifi.off therefore skipped the heartbeat
    # entirely - the one boot that most needed timing data had none.
    arm_beat

    # ---- 6. sshd, checked twice by hand ---------------------------------
    # S50dropbear only refuses to start when system.ssh.enabled=0, so this
    # should be a no-op - but "should" is not evidence, and pidof is.
    sshcheck() {   # $1 = tag for the log
        _p=$(pidof dropbear 2>/dev/null)
        if [ -n "$_p" ] ; then
            # written either way, so ssh.log always exists afterwards and its
            # absence means this code never ran, not that sshd was healthy
            printf '[ssh %s %s] dropbear running pid=%s\n' \
                "$1" "$(cut -d' ' -f1 /proc/uptime)" "$_p" >> $OUT/ssh.log 2>/dev/null
            log "ssh $1: dropbear running pid=$_p"
        else
            log "ssh $1: dropbear NOT running -> starting by hand"
            printf '[ssh %s %s] NOT running, starting by hand\n' \
                "$1" "$(cut -d' ' -f1 /proc/uptime)" >> $OUT/ssh.log 2>/dev/null
            /etc/init.d/S50dropbear start >> $OUT/ssh.log 2>&1
            sleep 1
            _p=$(pidof dropbear 2>/dev/null)
            printf '[ssh %s] after manual start pid=%s\n' "$1" "$_p" >> $OUT/ssh.log 2>/dev/null
            log "ssh $1: after manual start pid=$_p"
        fi
        sync
    }
    ( sleep 50 ; sshcheck t50 ) &
    ( sleep 80 ; sshcheck t80 ) &

    # ---- 6b. THE LADDER TO A SHELL --------------------------------------
    # WHAT IS PROVEN, and what killed a boot:
    #
    #   v22, reload at uptime ~90  ->  *AO 360JDCWiFi-E378, wlan1
    #                                  192.168.0.26/24, State = online,
    #                                  dropbear pid 1883, still up at t+240
    #   v23, reload at uptime ~45  ->  beat.txt stops at 30.20, early.txt never
    #                                  written: the whole box died inside
    #                                  `batocera-wifi enable`
    #
    # The mechanism is in S08connman itself: its `start` case ends with
    # `wifi_enable &`, a BACKGROUND loop of ten scan/connect rounds that can run
    # for a minute.  A reload at t+45 kills connmand while that loop is still
    # working, so the fresh connmand and the old loop fight over wlan0 and
    # wlan1 and the rtl8723ds SDIO path wedges.  At uptime ~90 the loop has
    # finished, which is exactly why v22 was fine.
    #
    # So v25 climbs in this order - cheapest and least invasive first:
    #
    #   A  t+90   NO restart at all: `connmanctl enable wifi`, `scan wifi`,
    #             then an explicit `connect` per matching service.  If the only
    #             thing wrong in v21 was that the connect never happened, this
    #             is enough, and nothing can be broken by it.
    #   B  t+150  the proven step: `batocera-wifi enable` (= S08connman reload),
    #             now far too late to race anything.
    #   C  t+210  the same once more.
    #   then plan B (wpa_supplicant + static) at t+270, hotspot at t+330.
    #
    # AND: dmesg is mirrored to dmesg.txt every 10 s, only when it changed.  A
    # hang leaves nothing else behind - v23's last words were two heartbeat
    # lines - so the kernel log has to be on the card BEFORE a freeze, not after.

    ( _last=""
      while : ; do
          _cur=$(dmesg 2>/dev/null | tail -60)
          if [ "$_cur" != "$_last" ] ; then
              printf '%s\n' "$_cur" | cw $OUT/dmesg.txt
              sync
              _last="$_cur"
          fi
          sleep 10
      done ) &
    log "net: dmesg.txt mirror armed (every 10 s, on change)"

    slot1() { cut -f1 /tmp/slots.txt 2>/dev/null | head -n 1 ; }
    key1()  { cut -f2 /tmp/slots.txt 2>/dev/null | head -n 1 ; }

    # A: nudge connman without restarting it - cannot wedge anything
    gentle_wifi() {   # $1 = tag
        _s=$(slot1)
        log "gentle$1: scan + connect only, NO connmand restart"
        {
            echo "=== gentle$1  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)"
            echo "--- state before" ; connmanctl state 2>&1
            echo "--- enable wifi"  ; connmanctl enable wifi 2>&1
            echo "--- scan wifi"    ; connmanctl scan wifi 2>&1
            sleep 7
            echo "--- services"
            connmanctl services 2>&1 | grep -E '^\*|360JDC'
            echo "--- connect per matching service"
            for _h in $(printf '%s' "$_s" | xxd -p | tr -d '\n') ; do
                for _svc in $(connmanctl services 2>/dev/null | awk '{ print $NF }' \
                                  | grep "^wifi_" | grep "_${_h}_") ; do
                    echo "  connect [$_svc]"
                    connmanctl connect "$_svc" 2>&1 | sed 's/^/    /'
                done
            done
            sleep 10
            echo "--- ip -4 addr" ; ip -o -4 addr show 2>&1 | grep ' wlan'
            echo "--- state"      ; connmanctl state 2>&1
            echo "--- iw link"
            for _w in $(ls /sys/class/net 2>/dev/null | grep '^wlan') ; do
                echo "  [$_w]"
                iw dev "$_w" link 2>&1 | sed 's/^/    /'
            done
            echo "--- dmesg tail" ; dmesg 2>/dev/null | tail -12
        } | cw $OUT/gentle$1.txt
        sync
    }

    # B / C: the proven step, deliberately late
    reload_wifi() {   # $1 = tag
        _s=$(slot1) ; _k=$(key1)
        log "reload$1: batocera-wifi enable [$_s] at uptime $(cut -d' ' -f1 /proc/uptime)"
        {
            echo "=== reload$1  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)"
            echo "--- batocera-wifi enable [$_s] (= S08connman reload)"
            if command -v batocera-wifi >/dev/null 2>&1 && [ -n "$_s" ] ; then
                timeout 60 /usr/bin/batocera-wifi enable "$_s" "$_k" "$CTRY" 2>&1
                echo "    rc=$?"
            else
                echo "    batocera-wifi missing or no ssid - skipped"
            fi
            echo "--- ip -4 addr after the reload"
            ip -o -4 addr show 2>&1 | grep ' wlan'
            echo "--- technologies"
            connmanctl technologies 2>&1 | grep -A4 '/wifi'
            echo "--- scan wifi" ; connmanctl scan wifi 2>&1
            sleep 7
            echo "--- services"
            connmanctl services 2>&1 | grep -E '^\*|360JDC'
            echo "--- connect per matching service"
            for _h in $(printf '%s' "$_s" | xxd -p | tr -d '\n') ; do
                for _svc in $(connmanctl services 2>/dev/null | awk '{ print $NF }' \
                                  | grep "^wifi_" | grep "_${_h}_") ; do
                    echo "  connect [$_svc]"
                    connmanctl connect "$_svc" 2>&1 | sed 's/^/    /'
                done
            done
            sleep 10
            echo "--- ip -4 addr" ; ip -o -4 addr show 2>&1 | grep ' wlan'
            echo "--- state"      ; connmanctl state 2>&1
            echo "--- iw link"
            for _w in $(ls /sys/class/net 2>/dev/null | grep '^wlan') ; do
                echo "  [$_w]"
                iw dev "$_w" link 2>&1 | sed 's/^/    /'
            done
            echo "--- dmesg tail" ; dmesg 2>/dev/null | tail -12
        } | cw $OUT/reload$1.txt
        sync
    }

    ( sleep 60
      if has_wlan4 ; then
          log "net: connected on its own by t+60"
      else
          gentle_wifi a
          if has_wlan4 ; then
              log "net: the GENTLE path connected it - no connmand restart needed"
          else
              # v26: the restart lives in stage 7 only, at t+120.  Two separate
              # restart paths used to race each other and neither respected the
              # "never before ~t+120" rule that two dead boots taught us.
              log "net: gentle failed - the connmand restart is stage 7's job at t+120"
          fi
      fi
      ip_publish tier1 ) &
    wlog "ladder armed: gentle probe at t+60, restart only via stage 7 at t+120"

    # calm the radio once the link is up (see calm_radio for why)
    ( sleep 35 ; calm_radio ; sleep 90 ; calm_radio ) &

    # ---- 7. connman repair, done by hand and logged -----------------------
    # WHAT v21 MEASURED (this is why the phases below exist):
    #   hb.txt           uptime 1030  -> the box never froze, IPS fix holds
    #   dropbear pid     1817, port 22 listening -> sshd was up the whole time
    #   ip -4 addr       only lo            ip route  -> empty
    #   connman state    idle               services  -> ..._3336304a..._managed_psk
    #                                                            listed, never connected
    #   dmesg            cfg80211_rtw_scan / rtw_indicate_scan_done, over and over,
    #                    and NOT ONE join/auth message.  connman never asked the
    #                    driver to associate at all.
    # S08connman's wifi_enable() is a backgrounded loop that assumes scan results
    # are already in after `sleep 1`; on this driver one scan takes ~1.4 s per
    # interface, so every iteration can look at an empty service table and skip
    # the connect.  Rather than guess, v22 does the same five steps itself, at a
    # pace the radio can keep, and writes every answer down.
    ( sleep 120
      if has_wlan4 ; then
          log "connman2: wlan already has an address, repair not needed"
      else
          log "connman2: no wlan address at t+120 - driving connman by hand"
          {
              echo "=== connman2  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)"
              # STEP 0: the exact command the EmulationStation wifi menu runs.
              # /usr/bin/batocera-wifi enable writes the same batocera.conf keys
              # this script already wrote, then does /etc/init.d/S08connman
              # reload (stop + start connmand, re-read config, re-run
              # wifi_enable) and finally waits up to 10 s for an address.  In
              # other words it is "pick the SSID and type the password", done
              # without a gamepad keyboard - and the reload is the one thing a
              # first-boot run cannot do for itself.
              _s1=$(cut -f1 /tmp/slots.txt 2>/dev/null | head -n 1)
              _k1=$(cut -f2 /tmp/slots.txt 2>/dev/null | head -n 1)
              echo "--- batocera-wifi enable [$_s1] (the ES menu path)"
              if command -v batocera-wifi >/dev/null 2>&1 && [ -n "$_s1" ] ; then
                  timeout 60 /usr/bin/batocera-wifi enable "$_s1" "$_k1" "$CTRY" 2>&1
                  echo "    rc=$?  (0 means it saw an address before giving up)"
              else
                  echo "    batocera-wifi missing or no ssid - skipped"
              fi
              has_wlan4 && log "connman2: the ES-menu path produced an address"
              echo "--- technologies"
              connmanctl technologies 2>&1
              echo "--- enable wifi"
              connmanctl enable wifi 2>&1
              sleep 2
              echo "--- technologies after enable"
              connmanctl technologies 2>&1
              echo "--- scan wifi"
              connmanctl scan wifi 2>&1
              # one 8723ds scan needs ~1.4 s per interface; give it 8
              sleep 8
              echo "--- services"
              connmanctl services 2>&1
              echo "--- connect, every service matching the configured SSIDs"
              for _h in $(cut -f1 /tmp/slots.txt 2>/dev/null | while read -r _x ; do
                              [ -n "$_x" ] && printf '%s' "$_x" | xxd -p | tr -d '\n' && echo
                          done) ; do
                  for _svc in $(connmanctl services 2>/dev/null | awk '{ print $NF }' \
                                    | grep "^wifi_" | grep "_${_h}_") ; do
                      echo "  connect [$_svc]"
                      connmanctl connect "$_svc" 2>&1 | sed 's/^/    /'
                  done
              done
              # then watch: does an address appear, and does the driver ever
              # see a join?  Both questions get answered here.
              _i=0
              while [ "$_i" -lt 8 ] ; do
                  sleep 4
                  _i=$((_i + 1))
                  echo "--- +$((_i * 4))s  state=$(connmanctl state 2>/dev/null | awk -F'= ' '/State =/{print $2}')"
                  ip -o -4 addr show 2>&1 | grep ' wlan' && break
              done
              has_wlan4 && log "connman2: GOT AN ADDRESS" \
                        || log "connman2: still no address after the manual repair"
              echo "--- final ip -4 addr" ; ip -o -4 addr show 2>&1
              echo "--- final state"      ; connmanctl state 2>&1
              echo "--- final services"   ; connmanctl services 2>&1
              echo "--- iw link"          ; iw dev wlan0 link 2>&1
              echo "--- dmesg from the repair" ; dmesg 2>/dev/null | tail -20
          } | cw $OUT/connman2.txt
          sync
      fi ) &
    wlog "connman repair armed for t+120 (connman2.txt)"

    # ---- 8. plan B: wpa_supplicant by hand + a static address ------------
    # This phase does not use connman at all.  It exists because everything
    # needed is already in the image (wpa_supplicant, wpa_cli, ip) and because
    # the LAN here is known: the workshop PC sits on 192.168.0.33/24 with
    # gateway 192.168.0.1 (c8:5b:a0:e7:e3:78, the 360 router), and 192.168.0.177
    # answered nothing when probed, so it is free.  With sshd already listening,
    # a static address is all that is missing - no DHCP client required.
    #
    # scan_ssid=1 is deliberate: it makes the supplicant probe for the SSID even
    # when it cannot see it in a scan, so this one phase covers BOTH "connman is
    # broken" and "the 2.4 GHz name is hidden".  If the passphrase is wrong the
    # 4-way handshake fails and wpa.dbg says so in plain words.
    ( sleep 270
      if has_wlan4 ; then
          log "manual: wlan already has an address, plan B not needed"
      else
          log "manual: no wlan address at t+270 - wpa_supplicant by hand"
          SIP=$(cfgval static.ip) ; [ -n "$SIP" ] || SIP=192.168.0.177
          SGW=$(cfgval static.gw) ; [ -n "$SGW" ] || SGW=192.168.0.1
          WIF2=$(ls /sys/class/net 2>/dev/null | grep '^wlan' | head -n 1)
          [ -n "$WIF2" ] || WIF2=wlan0
          # take the interface back from connman, otherwise two supplicants
          # fight over the same netdev and neither wins
          connmanctl disable wifi >/dev/null 2>&1
          sleep 1
          mkdir -p /var/run/wpa_supplicant 2>/dev/null
          {
              printf 'ctrl_interface=/var/run/wpa_supplicant\n'
              printf 'ap_scan=1\n'
              printf 'country=%s\n' "$CTRY"
          } > /tmp/wpa.conf
          # one network block per configured slot, best-effort on the key
          while IFS="$TAB" read -r _s _k ; do
              [ -n "$_s" ] || continue
              {
                  printf 'network={\n'
                  printf '\tssid="%s"\n' "$_s"
                  if [ -n "$_k" ] ; then
                      printf '\tpsk="%s"\n' "$_k"
                      printf '\tkey_mgmt=WPA-PSK\n'
                  else
                      printf '\tkey_mgmt=NONE\n'
                  fi
                  printf '\tscan_ssid=1\n'
                  printf '}\n'
              } >> /tmp/wpa.conf
          done < /tmp/slots.txt
          {
              echo "=== manual  $(date)  uptime=$(cut -d' ' -f1 /proc/uptime)"
              echo "--- iface=$WIF2 static=$SIP/24 gw=$SGW"
              echo "--- /tmp/wpa.conf"
              sed 's/psk=".*"/psk="<redacted>"/' /tmp/wpa.conf 2>&1 | sed 's/^/    /'
              echo "--- iw dev $WIF2 link before"
              iw dev "$WIF2" link 2>&1
              echo "--- rfkill unblock + link up"
              rfkill unblock all 2>&1
              ip link set "$WIF2" up 2>&1
              ip link set "$WIF2" down 2>&1
              ip link set "$WIF2" up 2>&1
              sleep 1
              echo "--- start wpa_supplicant (nl80211)"
              wpa_supplicant -B -i "$WIF2" -c /tmp/wpa.conf -f /tmp/wpa.dbg -D nl80211 2>&1
              sleep 3
              _st=$(wpa_cli -i "$WIF2" status 2>&1)
              case "$_st" in
                  *"wpa_state="*) : ;;
                  *)
                      echo "--- nl80211 driver failed, retrying with wext"
                      wpa_supplicant -B -i "$WIF2" -c /tmp/wpa.conf -f /tmp/wpa.dbg -D wext 2>&1
                      sleep 3
                      ;;
              esac
              # watch the supplicant: SCANNING -> ASSOCIATING -> 4WAY_HANDSHAKE
              # -> COMPLETED, or DISCONNECTED with a reason in wpa.dbg
              _i=0
              while [ "$_i" -lt 12 ] ; do
                  sleep 3
                  _i=$((_i + 1))
                  echo "--- +$((_i * 3))s $(wpa_cli -i "$WIF2" status 2>&1 \
                        | grep -E 'wpa_state|^ssid|^bssid|key_mgmt' | tr '\n' ' ')"
                  case "$(wpa_cli -i "$WIF2" status 2>/dev/null)" in
                      *"wpa_state=COMPLETED"*) break ;;
                  esac
              done
              _final=$(wpa_cli -i "$WIF2" status 2>&1)
              echo "--- final wpa_cli status"
              printf '%s\n' "$_final" | sed 's/^/    /'
              echo "--- iw dev $WIF2 link after"
              iw dev "$WIF2" link 2>&1
              case "$_final" in
                  *"wpa_state=COMPLETED"*)
                      echo "--- ASSOCIATED - applying the static address"
                      ip addr flush dev "$WIF2" 2>&1
                      ip addr add "$SIP/24" dev "$WIF2" 2>&1
                      ip route add default via "$SGW" dev "$WIF2" 2>&1
                      sleep 1
                      echo "--- ip -4 addr" ; ip -o -4 addr show 2>&1
                      echo "--- ip route"   ; ip route 2>&1
                      echo "--- ping gateway"
                      ping -c 3 -W 2 "$SGW" 2>&1
                      has_wlan4 && log "manual: ASSOCIATED and $SIP is up - try ssh root@$SIP" \
                                || log "manual: associated but the address did not stick"
                      ;;
                  *)
                      echo "--- NOT ASSOCIATED - the supplicant log is the answer"
                      ;;
              esac
              echo "--- /tmp/wpa.dbg (tail 60)"
              tail -60 /tmp/wpa.dbg 2>&1
              echo "--- dmesg tail" ; dmesg 2>/dev/null | tail -25
          } | cw $OUT/manual.txt
          sync
      fi ) &
    wlog "plan B (wpa_supplicant + static) armed for t+270 (manual.txt)"

    # ---- 9. last resort: become the access point ourselves --------------
    # connmand in this image really carries tethering (TetheringTechnologies,
    # PersistentTetheringMode, its own DHCP server, dnsproxy, ip_forward and
    # iptables MASQUERADE), while hostapd and dnsmasq are NOT in the image - so
    # connmanctl is the only way to raise an AP.  If four earlier rungs produced
    # no address by t+330 it is not going to, and this takes the router out of
    # the equation entirely: join "A527" with "linuxlinux" and ssh to the
    # gateway address the PC is handed.
    if [ -f $CH/tether.off ] ; then
        wlog "tether.off present - no hotspot fallback"
    else
        ( sleep 330
          if has_wlan4 ; then
              log "tether: wlan already has an address, fallback not needed"
          else
              log "tether: no wlan address at t+330 - raising a hotspot"
              {
                  echo "=== tether $(date) uptime=$(cut -d' ' -f1 /proc/uptime)"
                  # plan B may have left a supplicant holding the interface
                  wpa_cli -i wlan0 terminate >/dev/null 2>&1
                  sleep 1
                  ip addr flush dev wlan0 >/dev/null 2>&1
                  echo "--- connmanctl enable wifi"
                  connmanctl enable wifi 2>&1
                  sleep 2
                  echo "--- connmanctl tether wifi on A527 linuxlinux"
                  connmanctl tether wifi on A527 linuxlinux 2>&1
                  sleep 8
                  echo "--- connmanctl tether" ; connmanctl tether 2>&1
                  echo "--- ip -4 addr"        ; ip -o -4 addr show 2>&1
                  echo "--- ip route"          ; ip route 2>&1
                  echo "--- services"          ; connmanctl services 2>&1
                  echo "--- dmesg tail"        ; dmesg 2>/dev/null | tail -15
              } | cw $OUT/tether.txt
              sync
          fi ) &
        wlog "tether fallback armed for t+330 (create tether.off to disable)"
    fi
fi

# ================================================== 10. spare the sd card ====
# Every stall this board has produced sits in the BLOCK LAYER on mmcblk0 -
# kworker/2:1H+kblockd in mmc_blk_rw_wait, jbd2/mmcblk0p6 in __wait_on_buffer,
# twenty-odd tasks in submit_bio_wait - with no kernel error anywhere.  Requests
# that never complete, not a card that reports failures.
#
# The mmc question is now settled, and it is NOT the radio: mmc0 sits on
# 4020000.sdmmc and mmc1 (SDIO) on 4021000.sdmmc, two different controllers.
#
# What the four boots say:
#   ES off, wifi on            -> 1030 s, no problem
#   ES on                       -> stall at t=17 .. t=167, position random
# and the t=17 boot died with init hung inside "dos2unix ... batocera.conf",
# i.e. on an ext4 write, right after the first heartbeat.  So the lever is not
# the radio, it is how much write work this card is asked to do while ES runs.
harden_io() {
    # v28 ran this while /userdata was still unmounted - run.log says
    # "/userdata is unmounted, left alone" - so commit=120 and the bgmusic
    # change silently did nothing on the very boot that was meant to test them.
    # Wait for the mount instead of assuming it.
    _w=0
    while [ "$_w" -lt 40 ] ; do
        awk '$2 == "/userdata" { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null && break
        sleep 1
        _w=$((_w + 1))
    done
    log "io: waited ${_w}s for /userdata to appear"
    for _mp in / /userdata ; do
        _fst=$(awk -v m="$_mp" '$2 == m { print $3 ; exit }' /proc/mounts 2>/dev/null)
        _dev=$(awk -v m="$_mp" '$2 == m { print $1 ; exit }' /proc/mounts 2>/dev/null)
        if [ "$_fst" != ext4 ] ; then
            log "io: $_mp is ${_fst:-unmounted}, left alone"
            continue
        fi
        if mount -o remount,noatime,nodiratime,commit=120 "$_mp" 2>/dev/null ; then
            log "io: $_mp ($_dev) remounted noatime,commit=120"
        else
            log "io: $_mp ($_dev) remount FAILED (still $_fst)"
        fi
    done
    # writeback defaults to every 5 s.  That is 12 journal wakes a minute for
    # nothing on a card that wedges under steady write traffic - batch it.
    for _kv in dirty_writeback_centisecs=12000 dirty_expire_centisecs=12000 \
               dirty_background_ratio=10 ; do
        if echo "${_kv#*=}" > /proc/sys/vm/${_kv%%=*} 2>/dev/null ; then
            log "io: vm.${_kv%%=*} = ${_kv#*=}"
        else
            log "io: vm.${_kv%%=*} FAILED"
        fi
    done
    # ES streams background music off the same card for as long as it is up.
    # It is the only continuous read ES does, so it is the first thing to go.
    if [ -x /usr/bin/batocera-settings-set ] ; then
        if batocera-settings-set audio.bgmusic 0 >/dev/null 2>&1 ; then
            log "io: audio.bgmusic=0 (no continuous read stream off the card)"
        else
            log "io: audio.bgmusic could not be set"
        fi
        # language: the ES menu writes this key when you pick a language, and
        # it never survived because the panel froze inside the menu - lang.txt
        # from that boot shows the key simply does not exist.  Write it here,
        # where nothing can interrupt it, so the next boot can answer whether
        # this image really renders Chinese or only offers the option.
        if batocera-settings-set system.language zh_CN >/dev/null 2>&1 ; then
            log "io: system.language=zh_CN written"
        else
            log "io: system.language could NOT be written"
        fi
        log "io: verify system.language=[$(batocera-settings-get system.language 2>/dev/null)] bgmusic=[$(batocera-settings-get audio.bgmusic 2>/dev/null)]"
    fi
    log "io: mounts now: $(awk '$3 == "ext4" { printf "%s(%s) ", $2, $4 }' /proc/mounts 2>/dev/null)"
}
harden_io

# ============================================== 11. a shell before init ======
# The t=17 boot never reached S50dropbear, so the only way to look at that
# stall was to pull the card - by which time the kernel had already stopped
# writing anything.  Start sshd from here instead, as soon as the radio is up,
# so a hang later in init still leaves a live shell to inspect it with.
( sleep 25
  if pidof dropbear >/dev/null 2>&1 ; then
      log "ssh early: dropbear already running pid=$(pidof dropbear 2>/dev/null)"
  else
      /etc/init.d/S50dropbear start >> $OUT/ssh.log 2>&1
      log "ssh early: started dropbear by hand pid=$(pidof dropbear 2>/dev/null)"
  fi ) &
wlog "early dropbear armed for t+25 (a shell survives a later init hang)"

# ================================== 12. language, answered without a network ==
# The menu language question has been asked three times and never settled,
# because every attempt needed a live shell to look at.  With wifi.off there is
# no shell at all, so the answer gets written to the card instead: one small
# file, once, at boot.  It says what batocera.conf actually holds (a commented
# default means the menu change never persisted), what ES has for translations,
# and whether the Chinese catalogue exists in this image at all.
lang_probe() {
    {
        echo "===== language probe  $(date) ====="
        echo "--- system.language lines in batocera.conf"
        grep -inE 'system\.language' /userdata/system/batocera.conf 2>/dev/null | head -6
        echo "--- what the settings tool reports"
        echo "system.language = [$(batocera-settings-get system.language 2>/dev/null)]"
        echo "audio.bgmusic   = [$(batocera-settings-get audio.bgmusic 2>/dev/null)]"
        echo "--- es binary and resources"
        ls -l /usr/bin/emulationstation 2>/dev/null
        ls -d /usr/share/emulationstation/* 2>/dev/null
        echo "--- resources/ contents (translations could hide here)"
        ls /usr/share/emulationstation/resources 2>/dev/null | head -30
        echo "--- theme lang catalogues that exist"
        for t in /etc/emulationstation/themes/* /usr/share/emulationstation/themes/* ; do
            [ -d "$t/lang" ] && { echo "THEME $t:" ; ls "$t/lang" 2>/dev/null | tr '\n' ' ' ; echo ; }
        done
        echo "--- any translation catalogue at all"
        for d in /usr/share/emulationstation/locale /usr/share/emulationstation/locales \
                 /usr/share/locale /usr/share/emulationstation/resources/locale ; do
            [ -d "$d" ] && { echo "DIR $d:" ; ls "$d" 2>/dev/null | head -40 ; }
        done
        echo "--- files whose name mentions zh / zh_CN / Chinese"
        find /usr/share/emulationstation /usr/share/locale -maxdepth 4 \
             -iname '*zh*' -o -maxdepth 4 -iname '*hans*' 2>/dev/null | head -20
        echo "--- es started with locale:"
        tr '\0' ' ' < /proc/$(pidof emulationstation 2>/dev/null)/environ 2>/dev/null \
            | tr ' ' '\n' | grep -iE '^(LANG|LC_|LANGUAGE)' | head -5
        echo "===== end ====="
    } > $CH/lang.txt 2>/dev/null
    log "lang: probe written to lang.txt"
}
lang_probe

stage "idle"
log "end of setup $(date)"
