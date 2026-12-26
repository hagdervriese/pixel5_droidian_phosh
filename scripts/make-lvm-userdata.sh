#!/usr/bin/env bash
set -euo pipefail

# Runs inside the debos KVM fakemachine with full kernel loop + LVM + ext4 support.
# Produces an official Droidian-native LVM sparse userdata.img (PV -> VG droidian
# -> droidian-persistent 32M, droidian-reserved 32M, droidian-rootfs ext4).

OUT_DIR="${ARTIFACTDIR:-/work/workdir}"
mkdir -p "${OUT_DIR}"

ROOTFS_SIZE_MB="$(du -sm "${ROOTDIR}" | awk '{print $1}')"
IMG_SIZE_MB=$(( ROOTFS_SIZE_MB + 384 ))

WORK_TMP="$(mktemp -d /scratch/lvm-userdata.XXXXXX)"
LOOP_DEV=""
MNT_DIR="${WORK_TMP}/mnt"
mkdir -p "${MNT_DIR}"

cleanup() {
    set +e
    mountpoint -q "${MNT_DIR}" && umount "${MNT_DIR}"
    vgchange -an droidian 2>/dev/null || true
    if [ -n "${LOOP_DEV}" ]; then
        losetup -d "${LOOP_DEV}" 2>/dev/null || true
    fi
    rm -rf "${WORK_TMP}"
}
trap cleanup EXIT

echo ">>> Rootfs size: ${ROOTFS_SIZE_MB} MiB -> creating ${IMG_SIZE_MB} MiB raw LVM image..."
truncate -s "${IMG_SIZE_MB}M" "${WORK_TMP}/userdata.raw"

LOOP_DEV="$(losetup --find --show "${WORK_TMP}/userdata.raw")"
echo ">>> Loop device: ${LOOP_DEV}"

pvcreate -ff -y "${LOOP_DEV}"
vgcreate droidian "${LOOP_DEV}"
lvcreate --zero n -L 32M -n droidian-persistent droidian
lvcreate --zero n -L 32M -n droidian-reserved droidian
lvcreate --zero n -l 100%FREE -n droidian-rootfs droidian

vgchange -ay droidian
vgscan --mknodes -v
udevadm settle || sleep 2

ROOTFS_VOL="/dev/mapper/droidian-droidian--rootfs"
if [ ! -b "${ROOTFS_VOL}" ]; then
    ROOTFS_VOL="/dev/droidian/droidian-rootfs"
fi

echo ">>> Formatting ${ROOTFS_VOL} as ext4 (4.19-compatible flags)..."
mkfs.ext4 -F -O ^metadata_csum,^64bit,^orphan_file -L droidian-rootfs "${ROOTFS_VOL}"

echo ">>> Syncing Droidian rootfs into LVM volume..."
mount "${ROOTFS_VOL}" "${MNT_DIR}"
rsync -aHAX "${ROOTDIR}/" "${MNT_DIR}/"

# Fix home/droidian/.ssh ownership dynamically if injected
if [ -d "${MNT_DIR}/home/droidian/.ssh" ]; then
    DROIDIAN_UID="$(awk -F: '$1=="droidian"{print $3}' "${MNT_DIR}/etc/passwd" || echo 32011)"
    DROIDIAN_GID="$(awk -F: '$1=="droidian"{print $4}' "${MNT_DIR}/etc/passwd" || echo 32011)"
    chown -R "${DROIDIAN_UID}:${DROIDIAN_GID}" "${MNT_DIR}/home/droidian/.ssh"
fi

# Official Droidian stamp so initramfs auto-expands PV/VG/LV/ext4 to full userdata on first boot
mkdir -p "${MNT_DIR}/var/lib/halium"
touch "${MNT_DIR}/var/lib/halium/requires-lvm-resize"

sync
umount "${MNT_DIR}"
vgchange -an droidian
losetup -d "${LOOP_DEV}"
LOOP_DEV=""

echo ">>> Converting userdata.raw -> sparse ${OUT_DIR}/userdata.img..."
img2simg "${WORK_TMP}/userdata.raw" "${OUT_DIR}/userdata.img"
ls -lh "${OUT_DIR}/userdata.img"
