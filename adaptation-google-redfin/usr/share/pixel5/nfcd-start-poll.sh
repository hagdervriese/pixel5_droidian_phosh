#!/bin/sh
set -eu

# Wait for nfcd to register /nfc0 on org.neard, then power on and start
# Initiator poll loop so ndef-read / NFC clients work immediately whenever
# nfcd.service is enabled (NFCD_NO_STOP_POLL_LOOP=1 keeps polling active).
i=0
while [ "$i" -lt 20 ]; do
    if gdbus call --system --dest org.neard --object-path /nfc0 \
        --method org.freedesktop.DBus.Properties.Get org.neard.Adapter Enabled >/dev/null 2>&1; then
        gdbus call --system --dest org.neard --object-path /nfc0 \
            --method org.freedesktop.DBus.Properties.Set org.neard.Adapter Powered "<true>" >/dev/null 2>&1 || true
        gdbus call --system --dest org.neard --object-path /nfc0 \
            --method org.neard.Adapter.StartPollLoop Initiator >/dev/null 2>&1 || true
        exit 0
    fi
    i=$((i + 1))
    sleep 0.25
done
exit 0
