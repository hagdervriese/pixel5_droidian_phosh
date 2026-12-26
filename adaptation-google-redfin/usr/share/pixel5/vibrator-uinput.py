#!/usr/bin/env python3
"""
Clean-room Linux uinput FF_RUMBLE/FF_PERIODIC -> /sys/class/leds/vibrator bridge
for Google Pixel 5 (redfin, TI DRV2624 LRA) so Phosh's feedbackd drives native haptics.
"""
import ctypes
import fcntl
import os
import select
import struct
import sys

# Linux input / uinput ioctl constants (aarch64)
EV_SYN = 0x00
EV_FF = 0x15
EV_UINPUT = 0x0101
UI_FF_UPLOAD = 1
UI_FF_ERASE = 2

FF_RUMBLE = 0x50
FF_PERIODIC = 0x51

UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502
UI_SET_EVBIT = 0x40045564
UI_SET_FFBIT = 0x4004556B

# struct ff_replay { __u16 length; __u16 delay; }
# struct ff_trigger { __u16 button; __u16 interval; }
# struct ff_effect (48 bytes on aarch64): type(H), id(h), direction(H), trigger(HH), replay(HH), u(32B)
class FfTrigger(ctypes.Structure):
    _fields_ = [("button", ctypes.c_uint16), ("interval", ctypes.c_uint16)]

class FfReplay(ctypes.Structure):
    _fields_ = [("length", ctypes.c_uint16), ("delay", ctypes.c_uint16)]

class FfEffect(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_uint16),
        ("id", ctypes.c_int16),
        ("direction", ctypes.c_uint16),
        ("trigger", FfTrigger),
        ("replay", FfReplay),
        # 2-byte pad + 32-byte union aligned to 8 bytes on aarch64 (sizeof == 48)
        ("u", ctypes.c_uint64 * 4),
    ]

class UinputFfUpload(ctypes.Structure):
    _fields_ = [
        ("request_id", ctypes.c_uint32),
        ("retval", ctypes.c_int32),
        ("effect", FfEffect),
        ("old", FfEffect),
    ]

class UinputFfErase(ctypes.Structure):
    _fields_ = [
        ("request_id", ctypes.c_uint32),
        ("retval", ctypes.c_int32),
        ("effect_id", ctypes.c_uint32),
    ]

def _IOW(t, nr, size):
    return (1 << 30) | (size << 16) | (t << 8) | nr

def _IOWR(t, nr, size):
    return (3 << 30) | (size << 16) | (t << 8) | nr

UI_BEGIN_FF_UPLOAD = _IOWR(ord('U'), 200, ctypes.sizeof(UinputFfUpload))
UI_END_FF_UPLOAD   = _IOW(ord('U'), 201, ctypes.sizeof(UinputFfUpload))
UI_BEGIN_FF_ERASE  = _IOWR(ord('U'), 202, ctypes.sizeof(UinputFfErase))
UI_END_FF_ERASE    = _IOW(ord('U'), 203, ctypes.sizeof(UinputFfErase))

VIB_BASE = "/sys/class/leds/vibrator"

def vibrate_ms(duration_ms: int):
    try:
        if duration_ms <= 0:
            with open(f"{VIB_BASE}/activate", "w") as f:
                f.write("0\n")
            return
        dur = max(15, min(int(duration_ms), 2500))
        with open(f"{VIB_BASE}/state", "w") as f:
            f.write("1\n")
        with open(f"{VIB_BASE}/duration", "w") as f:
            f.write(f"{dur}\n")
        with open(f"{VIB_BASE}/activate", "w") as f:
            f.write("1\n")
    except OSError as e:
        print(f"pixel5-vibrator: sysfs error: {e}", file=sys.stderr, flush=True)

def main():
    # Ensure transient trigger is active
    try:
        with open(f"{VIB_BASE}/trigger", "w") as f:
            f.write("transient\n")
    except OSError:
        pass

    fd = os.open("/dev/uinput", os.O_RDWR | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_FF)
    fcntl.ioctl(fd, UI_SET_FFBIT, FF_RUMBLE)
    fcntl.ioctl(fd, UI_SET_FFBIT, FF_PERIODIC)

    # struct uinput_user_dev: name[80], id(4xH), ff_effects_max(I), abs[4*64](i)
    uidev = struct.pack("80sHHHHI", b"pixel5-vibrator", 0x06, 0x18D1, 0x4EE7, 1, 16) + b"\x00" * (64 * 4 * 4)
    os.write(fd, uidev)
    fcntl.ioctl(fd, UI_DEV_CREATE)

    effects = {}  # id -> duration_ms
    # struct input_event on 64-bit: timeval(qq), type(H), code(H), value(i) = 24 bytes
    ev_fmt = "qqHHi"
    ev_size = struct.calcsize(ev_fmt)

    try:
        while True:
            r, _, _ = select.select([fd], [], [], 60.0)
            if not r:
                continue
            data = os.read(fd, ev_size * 16)
            for off in range(0, len(data), ev_size):
                if off + ev_size > len(data):
                    break
                _, _, etype, code, value = struct.unpack_from(ev_fmt, data, off)
                if etype == EV_UINPUT and code == UI_FF_UPLOAD:
                    up = UinputFfUpload()
                    up.request_id = value
                    fcntl.ioctl(fd, UI_BEGIN_FF_UPLOAD, up)
                    eid = up.effect.id
                    dur = up.effect.replay.length or 50
                    effects[eid] = dur
                    up.retval = 0
                    fcntl.ioctl(fd, UI_END_FF_UPLOAD, up)
                elif etype == EV_UINPUT and code == UI_FF_ERASE:
                    er = UinputFfErase()
                    er.request_id = value
                    fcntl.ioctl(fd, UI_BEGIN_FF_ERASE, er)
                    effects.pop(er.effect_id, None)
                    er.retval = 0
                    fcntl.ioctl(fd, UI_END_FF_ERASE, er)
                elif etype == EV_FF:
                    if value > 0:
                        vibrate_ms(effects.get(code, 50))
                    else:
                        vibrate_ms(0)
    finally:
        try:
            fcntl.ioctl(fd, UI_DEV_DESTROY)
        except OSError:
            pass
        os.close(fd)

if __name__ == "__main__":
    sys.exit(main())
