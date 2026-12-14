#!/bin/sh
# Azahar Qt 前端（含 OSD 菜单）启动器：手柄中继 + weston + azahar-qt
# 用法: azahar-qt-launch.sh <rom>
# 退出码约定: azahar-qt 以 42 退出 = OSD 请求重新开始本游戏 -> 进程级重建（规避 mali 栈热重启崩溃）
ROM="$1"
B=/userdata/system/azahar-qt
MALI=/userdata/system/mali-wayland
DATA=/userdata/roms/3ds/azahar
LOG="$DATA/logs/azahar-qt.log"
mkdir -p "$DATA/share" "$DATA/config/azahar-emu" "$DATA/cache" "$DATA/logs"

# 0) 清理残留实例：ES 按 A 启动时若旧的 azahar-qt 还占着 weston/配置，
#    新实例会秒退（表现为"按A打不开"），这里启动前先清场。
if pgrep -x azahar-qt >/dev/null 2>&1; then
    killall -9 azahar-qt >/dev/null 2>&1
    sleep 1
fi

# 1) 手柄中继（旧方案，仅当脚本存在时启用；游戏输入已由 ActionPi 输入映射直连实体手柄）
if [ -f /userdata/system/rgp-relay.py ] && ! pgrep -f "rgp-rela[y].py" >/dev/null 2>&1; then
    nohup python3 /userdata/system/rgp-relay.py >> /userdata/system/logs/rgp-relay.log 2>&1 &
    sleep 0.5
fi

# 2) weston（已在跑则复用；weston.ini 必须在启动前就位）
mkdir -p /tmp/wtest
cp /userdata/system/x11/weston.ini /tmp/wtest/weston.ini 2>/dev/null
if ! pgrep -x weston >/dev/null 2>&1; then
    sh /userdata/system/x11/start-wayland.sh
    sleep 1
fi
WLPATH=$(ls /tmp/wtest/run/wayland-* 2>/dev/null | head -1)
WLSOCK=${WLPATH##*/}
[ -n "$WLSOCK" ] || WLSOCK=wayland-1

# 3) 运行（退出码 42 则重新拉起，其余退出码收工回 ES）
while :; do
    # 日志保护：超过 20MB 先截断，防止崩溃风暴写爆 exFAT
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 20000000 ]; then
        : > "$LOG"
    fi
    # graphics_api 纠偏：config->Save() 会把 key\default 标记洗回 true，
    # 启动会无视 ini 实际值取编译默认值。这里只把 default 压回 false，
    # 数值本身尊重 OSD 的选择（qt-config 值 / custom 每游戏覆盖）。
    # 显式覆盖：/userdata/system/azahar-qt/force-vulkan 或 force-opengl 标记存在时强制对应后端。
    python3 - <<'PYEOF'
import sys, glob, os
FORCE = None
if os.path.exists("/userdata/system/azahar-qt/force-vulkan"):
    FORCE = "\\x2"
elif os.path.exists("/userdata/system/azahar-qt/force-opengl"):
    FORCE = "\\x1"
def fix(path, is_custom):
    s = open(path, encoding="utf-8").read()
    out = []
    seen = False
    for ln in s.splitlines(True):
        if ln.startswith("graphics_api="):
            seen = True
            if FORCE:
                out.append("graphics_api=@Variant(\\0\\0\\0\\x81\\0\\0\\0\\0\\0\\0\\0" + FORCE + ")\n")
            else:
                out.append(ln)
        elif ln.startswith("graphics_api\\default="):
            out.append("graphics_api\\default=false\n")
        elif FORCE and is_custom and ln.startswith("graphics_api\\use_global="):
            out.append("graphics_api\\use_global=true\n")
        else:
            out.append(ln)
    if not seen and not is_custom:
        out.append("graphics_api=@Variant(\\0\\0\\0\\x81\\0\\0\\0\\0\\0\\0\\0" + (FORCE or "\\x1") + ")\n")
    open(path, "w", encoding="utf-8").write("".join(out))
try:
    fix("/userdata/roms/3ds/azahar/config/azahar-emu/qt-config.ini", False)
    for f in glob.glob("/userdata/roms/3ds/azahar/config/azahar-emu/custom/*.ini"):
        fix(f, True)
    sys.stderr.write("ini-fixed: %s\n" % (FORCE and ("forced" + FORCE) or "respect-OSD"))
except Exception as e:
    sys.stderr.write("ini-fix-failed: %r\n" % (e,))
PYEOF
    # 输入映射：写入 ActionPi profile（3DS 按键直连实体手柄，见脚本内注释）
    python3 /userdata/system/azahar-input-profile.py 2>>"$LOG"

    # 崩溃对策：关闭 list-repeat 重复绘制记录（Experiments4 LegacyListRepeat=524288）。
    # 该机制的 RepeatDrawKey/DrawArrays 帧存在栈溢出，会破坏 LoadVertices 栈槽
    # （SubmitVertex this=0 崩溃）并触发 stack-smash abort；关闭后按普通方式绘制。
    for _d in "$DATA/share/azahar-emu" "$DATA"; do
        [ -d "$_d" ] && printf 'debug.azahar.experiment4=524288\n' > "$_d/diag.txt"
    done

    if [ -n "$ROM" ]; then
        env XDG_RUNTIME_DIR=/tmp/wtest/run WAYLAND_DISPLAY="$WLSOCK" \
            QT_QPA_PLATFORM=wayland \
            XDG_DATA_HOME="$DATA/share" XDG_CONFIG_HOME="$DATA/config" XDG_CACHE_HOME="$DATA/cache" HOME="$DATA" \
            LD_PRELOAD=/userdata/system/mali-wayland/libsigtrace.so:/userdata/system/mali-wayland/libeglfix.so \
            LD_LIBRARY_PATH="$B/libs:$MALI" \
            QT_PLUGIN_PATH="$B/qt-plugins" \
            FONTCONFIG_FILE="$B/fonts.conf" \
            QT_WAYLAND_FRAME_CALLBACK_TIMEOUT=0 \
            AZAHAR_NO_QT_APPLETS=1 AZAHAR_QT_SESSION=1 \
            SDL_AUDIODRIVER=alsa QT_OPENGL=GLES2 QT_THREADED_OPENGL=0 LANG=en_US.UTF-8 \
            ENABLE_WSI_LAYER=1 VK_LOADER_LAYERS_DISABLE=VK_LAYER_MANGOHUD_overlay_aarch64,VK_LAYER_KNULLI_overlay VK_ICD_FILENAMES=/userdata/system/mali-wayland/mali_icd_local.json VK_DRIVER_FILES=/userdata/system/mali-wayland/mali_icd_local.json VK_ADD_IMPLICIT_LAYER_PATH="$MALI" \
            "$B/azahar-qt" -f "$ROM" >> "$LOG" 2>&1
    else
        env XDG_RUNTIME_DIR=/tmp/wtest/run WAYLAND_DISPLAY="$WLSOCK" \
            QT_QPA_PLATFORM=wayland \
            XDG_DATA_HOME="$DATA/share" XDG_CONFIG_HOME="$DATA/config" XDG_CACHE_HOME="$DATA/cache" HOME="$DATA" \
            LD_PRELOAD=/userdata/system/mali-wayland/libsigtrace.so:/userdata/system/mali-wayland/libeglfix.so \
            LD_LIBRARY_PATH="$B/libs:$MALI" \
            QT_PLUGIN_PATH="$B/qt-plugins" \
            FONTCONFIG_FILE="$B/fonts.conf" \
            QT_WAYLAND_FRAME_CALLBACK_TIMEOUT=0 \
            AZAHAR_NO_QT_APPLETS=1 AZAHAR_QT_SESSION=1 \
            SDL_AUDIODRIVER=alsa QT_OPENGL=GLES2 QT_THREADED_OPENGL=0 LANG=en_US.UTF-8 \
            ENABLE_WSI_LAYER=1 VK_LOADER_LAYERS_DISABLE=VK_LAYER_MANGOHUD_overlay_aarch64,VK_LAYER_KNULLI_overlay VK_ICD_FILENAMES=/userdata/system/mali-wayland/mali_icd_local.json VK_DRIVER_FILES=/userdata/system/mali-wayland/mali_icd_local.json VK_ADD_IMPLICIT_LAYER_PATH="$MALI" \
            "$B/azahar-qt" >> "$LOG" 2>&1
    fi
    RC=$?
    [ "$RC" -eq 42 ] || break
    sleep 1
done

# 4) 收 weston，退出回 ES
killall -TERM weston >/dev/null 2>&1
sleep 2
if pgrep -x weston >/dev/null 2>&1; then killall -9 weston >/dev/null 2>&1; fi
killall weston-keyboard weston-desktop-shell >/dev/null 2>&1
exit $RC