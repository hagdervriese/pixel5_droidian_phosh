#!/bin/sh
set -eu

# 1. Load audio & camera kernel modules in exact dependency order BEFORE
# Android init starts HALs (cam_req_mgr_late MUST load after every camera
# subdev driver, and cam_cci_late MUST load last).
for m in \
    drv2624 \
    hdmi_dlkm \
    snd-soc-rt5514 \
    snd-soc-cs35l41-i2c \
    adsp_loader_dlkm \
    machine_dlkm \
    leds-qpnp-flash-v2 \
    vd6281_module \
    cam-sync \
    cam_smmu_api \
    cam_cpas \
    cam_cdm \
    cam_ife_csid17x \
    cam_ife_csid_lite17x \
    cam_vfe \
    cam_isp \
    cam_res_mgr \
    cam_cci \
    cam_csiphy \
    cam_actuator \
    cam_sensor \
    cam_eeprom \
    cam_ois \
    cam_flash \
    cam_a5 \
    cam_ipe \
    cam_bps \
    cam_icp \
    cam_jpeg_enc \
    cam_jpeg_dma \
    cam_jpeg \
    cam-fd-hw-mgr \
    cam_fd \
    cam_lrme_hw \
    cam_lrme \
    cam_custom_context \
    cam_custom_dev \
    cam_sensor_vsync_dev \
    cam_gyro_core \
    fw-update \
    cam_req_mgr_late \
    cam_cci_late \
; do
    modprobe "$m" 2>/dev/null || true
done

# 2. Ensure camera V4L2 device nodes and flicker sensor are owned by
# system:camera (1000:1006) before Android camera provider starts.
for dev in /dev/video* /dev/media* /dev/v4l-subdev* /dev/vd6281; do
    [ -c "$dev" ] || continue
    chown 1000:1006 "$dev" 2>/dev/null || true
    chmod 0660 "$dev" 2>/dev/null || true
done

# 3. Ensure vibrator transient trigger and sysfs nodes are owned by system:system.
if [ -w /sys/class/leds/vibrator/trigger ]; then
    echo transient > /sys/class/leds/vibrator/trigger 2>/dev/null || true
fi
for f in /sys/class/leds/vibrator/*; do
    [ -e "$f" ] && chown 1000:1000 "$f" 2>/dev/null || true
done

# 4. Boot ADSP/CDSP and set RELATED subsystem restart level.
[ -w /sys/kernel/boot_adsp/boot ] && echo 1 > /sys/kernel/boot_adsp/boot || true
[ -w /sys/kernel/boot_cdsp/boot ] && echo 1 > /sys/kernel/boot_cdsp/boot || true
for f in /sys/bus/msm_subsys/devices/subsys*/restart_level; do
    [ -w "$f" ] && echo RELATED > "$f" || true
done

# 5. Ensure modem firmware (/vendor/firmware_mnt) and persist (/mnt/vendor/persist)
# are mounted both on host and inside the LXC Android rootfs.
LXC_ROOT=/var/lib/lxc/android/rootfs
SLOT="$(grep -o 'androidboot\.slot_suffix=..' /proc/cmdline 2>/dev/null | head -n1 | cut -d= -f2 || true)"
MODEM_DEV="/dev/disk/by-partlabel/modem${SLOT}"
if [ -b "$MODEM_DEV" ] && [ -d /vendor/firmware_mnt ] && ! mountpoint -q /vendor/firmware_mnt; then
    mount -t vfat -o ro,shortname=lower,uid=0,gid=1000,dmask=227,fmask=337 "$MODEM_DEV" /vendor/firmware_mnt || true
fi
if mountpoint -q /vendor/firmware_mnt && [ -d "$LXC_ROOT/vendor/firmware_mnt" ] && ! mountpoint -q "$LXC_ROOT/vendor/firmware_mnt"; then
    mount --bind /vendor/firmware_mnt "$LXC_ROOT/vendor/firmware_mnt" || true
fi

PERSIST_DEV="/dev/disk/by-partlabel/persist"
if [ -b "$PERSIST_DEV" ] && ! mountpoint -q /mnt/vendor/persist; then
    mkdir -p /mnt/vendor/persist
    mount -t ext4 -o nosuid,nodev,noatime,barrier=1 "$PERSIST_DEV" /mnt/vendor/persist || true
fi

# 6. Bind-mount host-side audio_policy_configuration.xml (droid-vendor-overlay
# only overlays LXC's /vendor, whereas PulseAudio Droid reads host /vendor).
AUDIO_POL=/usr/lib/droid-vendor-overlay/etc/audio_policy_configuration.xml
if [ -f "$AUDIO_POL" ] && [ -f /vendor/etc/audio_policy_configuration.xml ] && ! mountpoint -q /vendor/etc/audio_policy_configuration.xml; then
    mount --bind "$AUDIO_POL" /vendor/etc/audio_policy_configuration.xml || true
fi

# 6b. Bind-mount Pixel 5 oFono binder.conf (radioInterface=1.5) cleanly over
# /etc/ofono/binder.conf (ofono-binder-plugin ignores binder.d/ and Android 14
# qcrild has an IRadio@1.2 DNS string concatenation quirk).
if [ -f /usr/share/pixel5/ofono-binder.conf ] && [ -f /etc/ofono/binder.conf ] && ! mountpoint -q /etc/ofono/binder.conf; then
    mount --bind /usr/share/pixel5/ofono-binder.conf /etc/ofono/binder.conf || true
fi

# 6b2. Bind-mount Pixel 5 touch-stream-restore.table (phone=0 dB instead of -15 dB,
# which maps to step 1/7 on Pixel 5's under-display earpiece).
if [ -f /usr/share/pixel5/touch-stream-restore.table ] && [ -f /etc/pulse/touch-stream-restore.table ] && ! mountpoint -q /etc/pulse/touch-stream-restore.table; then
    mount --bind /usr/share/pixel5/touch-stream-restore.table /etc/pulse/touch-stream-restore.table || true
fi

# 6c. Populate factory Bluetooth MAC for bluebinder_post.sh before bluebinder starts,
# and ensure /dev/uhid is owned by root:system (0660) so hardened bluetoothd
# (without CAP_DAC_OVERRIDE) can create BLE HID input devices.
if [ -x /usr/bin/droid/droid-get-bt-address.sh ]; then
    /usr/bin/droid/droid-get-bt-address.sh || true
fi
if [ -c /dev/uhid ]; then
    chown root:system /dev/uhid 2>/dev/null || true
    chmod 0660 /dev/uhid 2>/dev/null || true
fi

# 7. Mount an exec-capable tmpfs at /run/pixel5 (/run is mounted noexec)
# for clean-room boot-time vendor compatibility patches (zero vendor binaries in git).
mkdir -p /run/pixel5
if ! mountpoint -q /run/pixel5; then
    mount -t tmpfs -o mode=0755,size=8m,nosuid,nodev,exec tmpfs /run/pixel5
fi

# 8. Fallback SELinux bypass for vndservicemanager ONLY if droidian-quirks-api34's
# libselinux_stubs.so preload is not active.
VSM_SRC="$LXC_ROOT/vendor/bin/vndservicemanager"
if [ -f "$VSM_SRC" ] && [ ! -s "$LXC_ROOT/vendor/lib64/libselinux_stubs.so" ] && ! mountpoint -q "$VSM_SRC"; then
    if python3 -c '
import sys
p = bytearray(open(sys.argv[1], "rb").read())
patches = [
    (bytes.fromhex("a017009420008052a21700948001f837e00313aaa3170094c0030035"),
     bytes.fromhex("a0170094200080521f2003d51f2003d5e00313aa1f2003d51f2003d5")),
    (bytes.fromhex("63402f9101000014ff8301d1fd7b02a9f71b00f9f65704a9"),
     bytes.fromhex("63402f910100001420008052c0035fd6f71b00f9f65704a9")),
    (bytes.fromhex("636c209186ffff17ff4301d1fd7b03a9f44f04a9fdc30091"),
     bytes.fromhex("636c209186ffff1720008052c0035fd6f44f04a9fdc30091")),
]
if all(p.count(old) == 1 for old, _ in patches):
    for old, new in patches:
        i = p.index(old)
        p[i:i+len(old)] = new
    open(sys.argv[2], "wb").write(p)
' "$VSM_SRC" /run/pixel5/vndservicemanager 2>/dev/null && [ -s /run/pixel5/vndservicemanager ]; then
        chmod 0755 /run/pixel5/vndservicemanager
        mount --bind /run/pixel5/vndservicemanager "$VSM_SRC"
    fi
fi

# 9. Halium 14 omits Android netd (INetd@1.1). Stock vendor netmgrd blocks forever
# in NetmgrNetdClient::getInstance() waiting for INetd::getService(), preventing
# netmgrd from creating /dev/socket/netmgr/netmgr_connect_socket and leaving
# qcrild stuck with "unable to get dsi hndl" (4100). Return nullptr so all
# NetmgrNetdClient* wrappers take their safe null-check path and LTE data works.
NETMGRD_SRC="$LXC_ROOT/vendor/bin/netmgrd"
if [ -f "$NETMGRD_SRC" ] && ! mountpoint -q "$NETMGRD_SRC"; then
    if python3 -c '
import sys
p = bytearray(open(sys.argv[1], "rb").read())
sig = bytes.fromhex("fd7bbca9fc5f01a9f65702a9f44f03a9fd030091ff4308d156d03bd5371a00b0")
if p.count(sig) == 1:
    i = p.index(sig)
    p[i:i+8] = bytes.fromhex("000080d2c0035fd6")  # mov x0, #0; ret
    open(sys.argv[2], "wb").write(p)
' "$NETMGRD_SRC" /run/pixel5/netmgrd 2>/dev/null && [ -s /run/pixel5/netmgrd ]; then
        chmod 0755 /run/pixel5/netmgrd
        mount --bind /run/pixel5/netmgrd "$NETMGRD_SRC"
    fi
fi
