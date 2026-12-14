#!/usr/bin/env python3
# Azahar qt-config.ini [Controls] 输入映射：3DS 按键直连实体手柄 Action Pi Controller。
#
# 背景：默认 profile 是键盘映射（engine:keyboard），手柄按了没反应。
# 本脚本写入 ActionPi profile（api:joystick 裸索引，不依赖 SDL_GAMECONTROLLERCONFIG）：
#   实体手柄键码（evdev，按码序 = SDL joystick 按钮索引）：
#     304 SOUTH=b0 305 EAST=b1 307 NORTH=b2 308 WEST=b3
#     310 TL=b4 311 TR=b5 312 TL2=b6 313 TR2=b7
#     314 SELECT=b8 315 START=b9 316 MODE=b10 317 THUMB=b11 318 THUMB2=b12
#   设备约定（与 OSD 一致）：A=BTN_EAST B=BTN_SOUTH X=BTN_NORTH Y=BTN_WEST
#   方向键 = ABS_HAT0X/Y（SDL hat 0）；左摇杆 = 轴0/1(ABS_X/Y)，右摇杆 = 轴2/3(ABS_Z/ABS_RX)
#   ZL/ZR = TL2/TR2 实体键。
# maptype:all + api:joystick => 绑定任意 joystick 的裸按钮/轴，无需 GUID。
#
# 注意：所有写入的键都必须同时写 key\default=false，否则 ini 陷阱
# （default=true 表示取编译默认值，会无视 ini 里的实际值）。
import os

PATH = "/userdata/roms/3ds/azahar/config/azahar-emu/qt-config.ini"


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().splitlines()
    except OSError:
        return []


def upsert(lines, section, key, value):
    start = next((i for i, l in enumerate(lines) if l.strip() == "[%s]" % section), None)
    if start is None:
        if lines and lines[-1]:
            lines.append("")
        start = len(lines)
        lines.append("[%s]" % section)
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("[")), len(lines))
    if isinstance(value, bool):
        rendered = "true" if value else "false"
    else:
        s = str(value)
        rendered = '"%s"' % s if "," in s else s
    idx = next((i for i in range(start + 1, end) if lines[i].startswith(key + "=")), None)
    if idx is None:
        lines.insert(end, "%s=%s" % (key, rendered))
    else:
        lines[idx] = "%s=%s" % (key, rendered)


def main():
    os.makedirs(os.path.dirname(PATH), exist_ok=True)
    lines = load(PATH)

    B = "engine:sdl,maptype:all,api:joystick,"
    binds = {
        "button_a": B + "button:1",        # BTN_EAST（设备的 A）
        "button_b": B + "button:0",        # BTN_SOUTH（设备的 B）
        "button_x": B + "button:2",        # BTN_NORTH
        "button_y": B + "button:3",        # BTN_WEST
        "button_l": B + "button:4",        # BTN_TL
        "button_r": B + "button:5",        # BTN_TR
        "button_zl": B + "button:6",       # BTN_TL2
        "button_zr": B + "button:7",       # BTN_TR2
        "button_select": B + "button:8",   # BTN_SELECT
        "button_start": B + "button:9",    # BTN_START
        "button_home": B + "button:10",    # BTN_MODE
        "button_debug": B + "button:11",   # BTN_THUMB
        "button_up": B + "hat:0,direction:up",
        "button_down": B + "hat:0,direction:down",
        "button_left": B + "hat:0,direction:left",
        "button_right": B + "hat:0,direction:right",
        "circle_pad": B + "axis_x:0,axis_y:1,deadzone:0.100000",
        "c_stick": B + "axis_x:2,axis_y:3,deadzone:0.100000",
    }
    for k, v in binds.items():
        upsert(lines, "Controls", "profiles\\1\\" + k, v)
        upsert(lines, "Controls", "profiles\\1\\" + k + "\\default", False)
    upsert(lines, "Controls", "profiles\\1\\name", "ActionPi")
    upsert(lines, "Controls", "profiles\\1\\name\\default", False)
    upsert(lines, "Controls", "profiles\\1\\input_maptype", 2)
    upsert(lines, "Controls", "profiles\\1\\input_maptype\\default", False)
    upsert(lines, "Controls", "profiles\\size", 1)
    upsert(lines, "Controls", "profile", 0)
    upsert(lines, "Controls", "profile\\default", False)

    with open(PATH, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print("input-profile: ActionPi written (%d binds)" % len(binds))


if __name__ == "__main__":
    main()