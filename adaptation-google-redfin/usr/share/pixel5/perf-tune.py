#!/usr/bin/env python3
"""
Event-driven Pixel 5 (sm7250) UI smoothness tuner.
Listens on system D-Bus for org.adishatz.Mps ScreenStateChanged(true) so that
whenever the screen wakes up (after mobile-power-saver restores schedutil),
Pixel 5's responsive schedutil rate limits and balanced cpuset masks are
re-applied without interfering with screen-off standby power saving.
"""
import os
import subprocess
import sys
import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib

SCHEDUTIL_TUNING = {
    "policy0": {"up_rate_limit_us": "500", "down_rate_limit_us": "20000", "hispeed_load": "85", "hispeed_freq": "1363200"},
    "policy6": {"up_rate_limit_us": "500", "down_rate_limit_us": "20000", "hispeed_load": "85", "hispeed_freq": "1728000"},
    "policy7": {"up_rate_limit_us": "500", "down_rate_limit_us": "20000", "hispeed_load": "85", "hispeed_freq": "1766400"},
}

CPUSET_MASKS = {
    "/dev/cpuset/top-app/cpus": "0-7",
    "/dev/cpuset/foreground/cpus": "0-7",
    "/dev/cpuset/system-background/cpus": "0-5",
}


def write_sysfs(path: str, val: str):
    try:
        with open(path, "w") as f:
            f.write(val + "\n")
    except OSError:
        pass


def apply_tuning():
    # 1. Restore balanced cpusets (Android init.sm7250.rc restricts foreground
    #    to 0-5,7 and system-background to 2-5).
    for path, val in CPUSET_MASKS.items():
        if os.path.exists(path):
            write_sysfs(path, val)

    # 2. Ensure Phosh shell runs in top-app (0-7) rather than system-background (2-5).
    top_tasks = "/dev/cpuset/top-app/tasks"
    if os.path.exists(top_tasks):
        try:
            out = subprocess.check_output(["pidof", "phosh"], text=True).strip()
            for pid in out.split():
                tdir = f"/proc/{pid}/task"
                if os.path.isdir(tdir):
                    for tid in os.listdir(tdir):
                        write_sysfs(top_tasks, tid)
                else:
                    write_sysfs(top_tasks, pid)
        except (subprocess.CalledProcessError, OSError):
            pass

    # 3. Re-apply Pixel 5 schedutil rate limits when cluster is on schedutil
    #    (mobile-power-saver's powersave -> schedutil switch resets down_rate_limit_us to 1000us).
    for pol, params in SCHEDUTIL_TUNING.items():
        base = f"/sys/devices/system/cpu/cpufreq/{pol}"
        try:
            gov = open(f"{base}/scaling_governor").read().strip()
        except OSError:
            continue
        if gov != "schedutil":
            continue
        for k, v in params.items():
            p = f"{base}/schedutil/{k}"
            if os.path.exists(p):
                write_sysfs(p, v)
    return False


def on_mps_signal(conn, sender, path, iface, sig, params, user_data):
    try:
        enabled = params.unpack()[0]
    except Exception:
        return
    if enabled:
        # Wait 400ms for mobile-power-saver to finish flipping governors back to schedutil.
        GLib.timeout_add(400, apply_tuning)


def main():
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
    bus.signal_subscribe(
        None,
        "org.adishatz.Mps",
        "ScreenStateChanged",
        "/org/adishatz/Mps",
        None,
        Gio.DBusSignalFlags.NONE,
        on_mps_signal,
        None,
    )
    # Apply once at startup and once 15s later (after Android init.sm7250.rc completes boot).
    GLib.timeout_add_seconds(1, apply_tuning)
    GLib.timeout_add_seconds(15, apply_tuning)
    GLib.MainLoop().run()


if __name__ == "__main__":
    sys.exit(main())
