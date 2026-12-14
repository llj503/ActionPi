import struct, time, sys
EV_SYN = 0; EV_KEY = 1; EV_ABS = 3
def ev(t, c, v):
    return struct.pack('llHHi', 0, 0, t, c, v)
f = open('/dev/input/event7', 'wb', buffering=0)
BTN_SOUTH = 304
BTN_EAST = 305
def tap(code):
    f.write(ev(EV_KEY, code, 1) + ev(EV_SYN, 0, 0))
    time.sleep(0.08)
    f.write(ev(EV_KEY, code, 0) + ev(EV_SYN, 0, 0))
    time.sleep(0.05)
dur = float(sys.argv[1]) if len(sys.argv) > 1 else 60.0
end = time.time() + dur
f.write(ev(EV_ABS, 0, 900) + ev(EV_SYN, 0, 0))
while time.time() < end:
    tap(BTN_SOUTH)
    tap(BTN_EAST)
    f.write(ev(EV_ABS, 0, -900) + ev(EV_SYN, 0, 0))
    time.sleep(0.3)
    f.write(ev(EV_ABS, 0, 900) + ev(EV_SYN, 0, 0))
f.write(ev(EV_ABS, 0, 0) + ev(EV_SYN, 0, 0))
print('inject done')