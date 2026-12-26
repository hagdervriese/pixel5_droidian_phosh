#!/bin/sh
set -eu

# Run upstream Droidian mount-android. On Linux 4.19 (Pixel 5), droidian-apex
# occasionally hits -EAGAIN ("loop_set_status: loopX has still dirty pages")
# when mounting multiple APEX loop devices back-to-back while udev probes them.
if /usr/lib/lxc-android/mount-android; then
    exit 0
fi

# Retry ONLY APEXes that are not yet mounted under /android/apex/ so we never
# create duplicate mounts (which cause Android 14 apexd to abort).
if [ -d /android/apex ]; then
    for apex in /android/system/apex/*.apex /android/system/system_ext/apex/*.apex; do
        [ -f "$apex" ] || continue
        name="$(basename "$apex" .apex)"
        if grep -q " /android/apex/${name} " /proc/mounts 2>/dev/null; then
            continue
        fi
        for try in 1 2 3 4 5; do
            if /usr/sbin/droidian-apex mount "$apex"; then
                break
            fi
            sleep 0.25
        done
    done
fi

# Verify critical APEXes are mounted
for req in com.android.vndk.v34 com.android.runtime com.android.i18n com.android.media; do
    if ! grep -q " /android/apex/${req} " /proc/mounts 2>/dev/null; then
        echo "ERROR: Required APEX ${req} failed to mount!" >&2
        exit 1
    fi
done
exit 0
