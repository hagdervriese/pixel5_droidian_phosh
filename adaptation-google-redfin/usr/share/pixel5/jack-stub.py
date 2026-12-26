#!/usr/bin/env python3
import fcntl, os, struct, time
UI_SET_EVBIT = 0x40045564
UI_SET_SWBIT = 0x4004556d
UI_DEV_CREATE = 0x5501
EV_SW = 0x05
SW_HEADPHONE_INSERT = 0x02
fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
fcntl.ioctl(fd, UI_SET_EVBIT, EV_SW)
fcntl.ioctl(fd, UI_SET_SWBIT, SW_HEADPHONE_INSERT)
# struct uinput_user_dev: name[80], id(4xH), ff_effects_max(I), absmax[64](i), absmin[64](i), absfuzz[64](i), absflat[64](i)
uidev = struct.pack('80sHHHHI', b'pixel5-headset-jack-stub', 0x06, 0x18d1, 0x0001, 1, 0) + b'\x00' * (64 * 4 * 4)
os.write(fd, uidev)
fcntl.ioctl(fd, UI_DEV_CREATE)
while True:
    time.sleep(3600)
