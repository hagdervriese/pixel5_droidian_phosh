#!/bin/sh
# Keep the screen from auto-blanking/locking while Camera is open (e.g. during
# video recording), while still allowing manual lock via the Power button.
if command -v gnome-session-inhibit >/dev/null 2>&1; then
    exec gnome-session-inhibit --inhibit idle --app-id droidian-camera --reason "Camera active" /usr/bin/droidian-camera "$@"
fi
if command -v systemd-inhibit >/dev/null 2>&1; then
    exec systemd-inhibit --what=idle --who="Camera" --why="Camera active" /usr/bin/droidian-camera "$@"
fi
exec /usr/bin/droidian-camera "$@"
