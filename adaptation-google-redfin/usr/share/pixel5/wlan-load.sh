#!/bin/sh
set -eu
for i in $(seq 1 30); do
    if lxc-info -n android -s 2>/dev/null | grep -q RUNNING; then
        break
    fi
    sleep 1
done
sleep 2
modprobe wlan 2>/dev/null || true
