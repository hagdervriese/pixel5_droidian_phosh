#!/usr/bin/env python3
"""
Event-driven Pixel 5 (sm7250) UI smoothness and screen-off power manager.
Listens on system D-Bus for org.adishatz.Mps ScreenStateChanged(bool):
- Screen ON (true):
    * Immediately resumes Android camera.provider (SIGCONT) if paused.
    * Restores responsive Pixel 5 schedutil rate limits and balanced cpusets
      after mobile-power-saver restores schedutil.
    * Re-enables ST21NFC polling if NFC was powered before screen lock.
- Screen OFF (false):
    * Stops ST21NFC RF polling and powers down the NFC adapter before
      mobile-power-saver freezes nfcd.
    * Cleanly stops geoclue.service so Android gnss@2.1-service-qti powers
      down the GPS hardware instead of remaining active while frozen.
    * Cleanly closes droidian-camera if left open on lock and pauses
      camera.provider@2.7-service-google (SIGSTOP) to eliminate idle polling.
"""
import os
import signal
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

CAMERA_PROVIDER_MATCH = "android.hardware.camera.provider@2.7-service-google"

_pending_on_timers: list[int] = []
_pending_off_timers: list[int] = []
_nfc_paused_by_us = False
_camera_paused_by_us = False


def write_sysfs(path: str, val: str):
    try:
        with open(path, "w") as f:
            f.write(val + "\n")
    except OSError:
        pass


def _run_quiet(cmd: list[str], timeout: float = 4.0) -> subprocess.CompletedProcess | None:
    try:
        return subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None


def _cancel_timers(timer_list: list[int]):
    while timer_list:
        tid = timer_list.pop()
        try:
            GLib.source_remove(tid)
        except Exception:
            pass


def _find_pids_by_argv0(substr: str) -> list[int]:
    pids: list[int] = []
    needle = substr.encode("utf-8")
    try:
        entries = os.listdir("/proc")
    except OSError:
        return pids
    for entry in entries:
        if not entry.isdigit():
            continue
        try:
            raw = open(f"/proc/{entry}/cmdline", "rb").read()
        except OSError:
            continue
        argv0 = raw.split(b"\x00", 1)[0]
        if needle in argv0:
            pids.append(int(entry))
    return pids


def _signal_camera_provider(sig: int) -> bool:
    signalled = False
    for pid in _find_pids_by_argv0(CAMERA_PROVIDER_MATCH):
        try:
            os.kill(pid, sig)
            signalled = True
        except OSError:
            pass
    return signalled


def pause_camera_provider():
    global _camera_paused_by_us
    if _signal_camera_provider(signal.SIGSTOP):
        _camera_paused_by_us = True
    return False


def resume_camera_provider():
    global _camera_paused_by_us
    _signal_camera_provider(signal.SIGCONT)
    _camera_paused_by_us = False
    return False


def _is_nfcd_active() -> bool:
    res = _run_quiet(["systemctl", "is-active", "--quiet", "nfcd.service"], timeout=2.0)
    return res is not None and res.returncode == 0


def pause_nfc():
    global _nfc_paused_by_us
    if not _is_nfcd_active():
        _nfc_paused_by_us = False
        return
    # Only pause/restore if NFC adapter is currently powered on
    prop = _run_quiet(
        [
            "gdbus", "call", "--system",
            "--dest", "org.neard",
            "--object-path", "/nfc0",
            "--method", "org.freedesktop.DBus.Properties.Get",
            "org.neard.Adapter", "Powered",
        ],
        timeout=2.5,
    )
    if prop is None or prop.returncode != 0 or "true" not in prop.stdout.lower():
        _nfc_paused_by_us = False
        return

    _run_quiet(
        [
            "gdbus", "call", "--system",
            "--dest", "org.neard",
            "--object-path", "/nfc0",
            "--method", "org.neard.Adapter.StopPollLoop",
        ],
        timeout=2.5,
    )
    _run_quiet(
        [
            "gdbus", "call", "--system",
            "--dest", "org.neard",
            "--object-path", "/nfc0",
            "--method", "org.freedesktop.DBus.Properties.Set",
            "org.neard.Adapter", "Powered", "<false>",
        ],
        timeout=2.5,
    )
    _nfc_paused_by_us = True


def resume_nfc():
    global _nfc_paused_by_us
    if not _nfc_paused_by_us or not _is_nfcd_active():
        return False
    _run_quiet(
        [
            "gdbus", "call", "--system",
            "--dest", "org.neard",
            "--object-path", "/nfc0",
            "--method", "org.freedesktop.DBus.Properties.Set",
            "org.neard.Adapter", "Powered", "<true>",
        ],
        timeout=3.0,
    )
    _run_quiet(
        [
            "gdbus", "call", "--system",
            "--dest", "org.neard",
            "--object-path", "/nfc0",
            "--method", "org.neard.Adapter.StartPollLoop", "Initiator",
        ],
        timeout=3.0,
    )
    _nfc_paused_by_us = False
    return False


def stop_geoclue():
    # Stopping geoclue cleanly releases Android's gnss@2.1-service-qti GPS hardware;
    # D-Bus activation restarts geoclue automatically whenever an app requests location.
    _run_quiet(["systemctl", "stop", "geoclue.service"], timeout=5.0)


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


def handle_screen_off():
    _cancel_timers(_pending_on_timers)
    _cancel_timers(_pending_off_timers)

    # 1. Shut down ST21NFC RF field before mobile-power-saver freezes nfcd.
    pause_nfc()

    # 2. Cleanly stop geoclue so Android gnss@2.1-service-qti releases GPS hardware.
    stop_geoclue()

    # 3. Close droidian-camera cleanly if left open on screen lock so ISP/sensor
    #    power rails turn off, then pause camera.provider's idle loop.
    cam_app_pids = _find_pids_by_argv0("droidian-camera")
    if cam_app_pids:
        for pid in cam_app_pids:
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                pass
        _pending_off_timers.append(GLib.timeout_add(1500, pause_camera_provider))
    else:
        pause_camera_provider()


def handle_screen_on():
    _cancel_timers(_pending_off_timers)
    _cancel_timers(_pending_on_timers)

    # 1. Resume camera.provider immediately so Camera opens with zero delay.
    resume_camera_provider()

    # 2. Wait 400ms for mobile-power-saver to finish flipping governors back to schedutil.
    _pending_on_timers.append(GLib.timeout_add(400, apply_tuning))

    # 3. Wait 700ms for mobile-power-saver to unfreeze nfcd before re-enabling RF polling.
    _pending_on_timers.append(GLib.timeout_add(700, resume_nfc))


def on_mps_signal(conn, sender, path, iface, sig, params, user_data):
    try:
        enabled = bool(params.unpack()[0])
    except Exception:
        return
    if enabled:
        handle_screen_on()
    else:
        handle_screen_off()


def _on_exit(signum, frame):
    # Never leave camera.provider paused if this service stops or restarts.
    resume_camera_provider()
    sys.exit(0)


def main():
    signal.signal(signal.SIGTERM, _on_exit)
    signal.signal(signal.SIGINT, _on_exit)

    # Ensure camera.provider is running on startup in case of prior crash.
    resume_camera_provider()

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
