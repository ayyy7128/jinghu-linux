#!/usr/bin/env python3
import os
import struct
import time

DEV = "/dev/input/event0"
BL = "/sys/class/backlight/panel0-backlight/brightness"
SAVE = "/tmp/jinghu-saved-brightness"
EV_KEY = 1
KEY_POWER = 116
FMT = "llHHI"
SZ = struct.calcsize(FMT)

def toggle_screen():
    try:
        cur = int(open(BL).read().strip())
    except Exception:
        cur = 1500
    if cur > 0:
        try:
            open(SAVE, "w").write(str(cur))
        except Exception:
            pass
        try:
            open(BL, "w").write("0")
        except Exception:
            pass
    else:
        try:
            prev = int(open(SAVE).read().strip())
        except Exception:
            prev = 1500
        if prev < 200:
            prev = 1500
        try:
            open(BL, "w").write(str(prev))
        except Exception:
            pass

def main():
    while not os.path.exists(DEV):
        time.sleep(1)
    press_ts = None
    with open(DEV, "rb") as f:
        while True:
            data = f.read(SZ)
            if len(data) != SZ:
                time.sleep(0.1)
                continue
            sec, usec, etype, code, val = struct.unpack(FMT, data)
            if etype == EV_KEY and code == KEY_POWER:
                now = sec + usec / 1e6
                if val == 1:
                    press_ts = now
                elif val == 0 and press_ts is not None:
                    dur = now - press_ts
                    press_ts = None
                    if dur < 1.5:
                        toggle_screen()

if __name__ == "__main__":
    main()
