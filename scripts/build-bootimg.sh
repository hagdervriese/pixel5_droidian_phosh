#!/usr/bin/env bash
set -euo pipefail

# Builds Pixel 5 (redfin) Boot Header v3 boot.img & vendor_boot.img for Droidian
# inside the droidian-redfin-builder:trixie container (zero host dpkg-deb/mkbootimg needed):
# - Extracts verified halium-14 kernel Image.lz4, DTBs, and vendor_ramdisk
# - Packs Droidian initramfs-tools-halium + pixel5-console (console=null fix)
#   as a SINGLE clean gzip-9 cpio stream (Linux 4.19 rejects unaligned concat gzip)
# - Verifies combined boot + vendor_boot ramdisk < 15.00 MiB (Pixel 5 dtb_offset)
# - Sets vendor_boot cmdline with droidian.lvm.prefer (and NO systempart=)
# - Writes out/flash/SHA256SUMS

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"
CONTAINER_NAME="${CONTAINER_NAME:-}"
UT_FLASH_DIR="${UT_FLASH_DIR:-${ROOT_DIR}/workdir/kernel-out}"
INITRD_IN="${INITRD_IN:-${ROOT_DIR}/workdir/initrd/initrd.img-halium-generic}"
OUT_DIR="${ROOT_DIR}/out/flash"

for req in boot.img vendor_boot.img vbmeta.img; do
    if [[ ! -f "${UT_FLASH_DIR}/${req}" ]]; then
        echo "ERROR: Missing ${UT_FLASH_DIR}/${req}" >&2
        echo "Run ./scripts/build-kernel.sh first or set UT_FLASH_DIR=/path/to/kernel-flash-dir" >&2
        exit 1
    fi
done

mkdir -p "${OUT_DIR}" "$(dirname "${INITRD_IN}")"

# Download official Droidian initrd .deb on host if INITRD_IN does not yet exist
INITRD_DEB_DIR="${ROOT_DIR}/workdir/initrd"
if [[ ! -f "${INITRD_IN}" ]]; then
    echo ">>> Fetching official Droidian linux-initramfs-halium-generic package..."
    python3 - "${INITRD_DEB_DIR}" <<'PYEOF'
import gzip, hashlib, os, re, sys, urllib.request

cache_dir = sys.argv[1]
base = "http://releases.droidian.org/snapshots/101"
idx_url = f"{base}/dists/rolling/main/binary-arm64/Packages.gz"
idx = gzip.decompress(
    urllib.request.urlopen(
        urllib.request.Request(idx_url, headers={"User-Agent": "droidian-redfin/1.0"}),
        timeout=30,
    ).read()
).decode("utf-8", "ignore")

found = None
for stanza in idx.split("\n\n"):
    if re.search(r"^Package: linux-initramfs-halium-generic$", stanza, re.M):
        fn = re.search(r"^Filename: (\S+)", stanza, re.M).group(1)
        sha = re.search(r"^SHA256: ([0-9a-f]+)", stanza, re.M).group(1)
        found = (fn, sha)
        break
if not found:
    raise SystemExit("ERROR: linux-initramfs-halium-generic not found in Droidian 101 archive")

fn, sha = found
deb_path = os.path.join(cache_dir, os.path.basename(fn))
if not (os.path.isfile(deb_path) and hashlib.sha256(open(deb_path, "rb").read()).hexdigest() == sha):
    data = urllib.request.urlopen(
        urllib.request.Request(f"{base}/{fn}", headers={"User-Agent": "droidian-redfin/1.0"}),
        timeout=120,
    ).read()
    if hashlib.sha256(data).hexdigest() != sha:
        raise SystemExit("ERROR: SHA256 mismatch for linux-initramfs-halium-generic")
    with open(deb_path, "wb") as f:
        f.write(data)
print(f"    Cached {deb_path}")
PYEOF
fi

UT_FLASH_REAL="$(realpath "${UT_FLASH_DIR}")"
PODMAN_ARGS=(--rm --log-driver=none)
if [[ -n "${CONTAINER_NAME}" ]]; then
    PODMAN_ARGS+=(--name "${CONTAINER_NAME}")
fi
PODMAN_ARGS+=(
    -v "${ROOT_DIR}:/work"
    -v "${UT_FLASH_REAL}:/inputs/kernel-flash:ro"
)

echo ">>> Packing Boot Header v3 boot.img & vendor_boot.img inside ${IMAGE_NAME}..."
podman run "${PODMAN_ARGS[@]}" "${IMAGE_NAME}" bash -euo pipefail -c '
    INITRD_IN="/work/workdir/initrd/initrd.img-halium-generic"
    OUT_DIR="/work/out/flash"
    mkdir -p "${OUT_DIR}"

    if [[ ! -f "${INITRD_IN}" ]] || ! gzip -t "${INITRD_IN}" >/dev/null 2>&1; then
        DEB_PATH="$(find /work/workdir/initrd -maxdepth 1 -name "linux-initramfs-halium-generic*.deb" | head -n 1)"
        if [[ -z "${DEB_PATH}" ]]; then
            echo "ERROR: Missing linux-initramfs-halium-generic .deb in /work/workdir/initrd" >&2
            exit 1
        fi
        TMP_EXT="$(mktemp -d /tmp/initrd-deb.XXXXXX)"
        dpkg-deb -x "${DEB_PATH}" "${TMP_EXT}"
        FOUND="$(find "${TMP_EXT}" -type f -name "initrd.img-halium-generic" | head -n 1)"
        if [[ -z "${FOUND}" ]]; then
            echo "ERROR: initrd.img-halium-generic not found inside ${DEB_PATH}" >&2
            exit 1
        fi
        cp -f "${FOUND}" "${INITRD_IN}"
        rm -rf "${TMP_EXT}"
        gzip -t "${INITRD_IN}"
        echo "    Extracted ${INITRD_IN}"
    fi

    WORK="$(mktemp -d /tmp/bootimg.XXXXXX)"
    trap "rm -rf \"${WORK}\"" EXIT

    echo ">>> 1. Extracting verified kernel, DTB, and vendor_ramdisk..."
    python3 - /inputs/kernel-flash/boot.img /inputs/kernel-flash/vendor_boot.img "${WORK}" <<PYEOF
import os, struct, sys

boot_path, vboot_path, work = sys.argv[1:4]

def align(val, page):
    return ((val + page - 1) // page) * page

with open(boot_path, "rb") as f:
    boot = f.read()
magic, ksize, rsize, osver, hsize = struct.unpack("<8sIIII", boot[:24])
assert magic == b"ANDROID!", f"Bad boot magic: {magic}"
k_off = 4096
kernel = boot[k_off:k_off + ksize]
with open(os.path.join(work, "Image.lz4"), "wb") as f:
    f.write(kernel)
print(f"    Extracted kernel Image.lz4: {ksize} bytes ({ksize/1048576:.2f} MiB)")

with open(vboot_path, "rb") as f:
    vboot = f.read()
magic, hver, psize, kaddr, raddr, vrsize = struct.unpack("<8sIIIII", vboot[:28])
assert magic == b"VNDRBOOT" and hver == 3, f"Bad vendor_boot: {magic} v{hver}"
header_size, dtb_size, dtb_addr = struct.unpack("<IIQ", vboot[2096:2112])
vr_off = align(header_size, psize)
dtb_off = vr_off + align(vrsize, psize)
vramdisk = vboot[vr_off:vr_off + vrsize]
dtb = vboot[dtb_off:dtb_off + dtb_size]
with open(os.path.join(work, "vendor_ramdisk.img"), "wb") as f:
    f.write(vramdisk)
with open(os.path.join(work, "dtb.img"), "wb") as f:
    f.write(dtb)
print(f"    Extracted vendor_ramdisk:   {vrsize} bytes ({vrsize/1048576:.2f} MiB)")
print(f"    Extracted dtb.img:          {dtb_size} bytes ({dtb_size/1048576:.2f} MiB)")
PYEOF

    echo ">>> 2. Repacking Droidian initramfs with pixel5-console fix as single gzip-9 cpio stream..."
    RD_DIR="${WORK}/rd"
    mkdir -p "${RD_DIR}"
    gzip -dc "${INITRD_IN}" | (cd "${RD_DIR}" && cpio -idmu --no-preserve-owner 2>/dev/null)

    mkdir -p "${RD_DIR}/scripts/init-bottom"
    cp -f /work/ramdisk-overlay/scripts/init-bottom/pixel5-console "${RD_DIR}/scripts/init-bottom/pixel5-console"
    chmod 755 "${RD_DIR}/scripts/init-bottom/pixel5-console"

    ORDER_FILE="${RD_DIR}/scripts/init-bottom/ORDER"
    if [[ -f "${ORDER_FILE}" ]]; then
        if ! grep -q "pixel5-console" "${ORDER_FILE}"; then
            printf "/scripts/init-bottom/pixel5-console \"\$@\"\n[ -e /conf/param.conf ] && . /conf/param.conf\n" >> "${ORDER_FILE}"
        fi
    else
        printf "/scripts/init-bottom/pixel5-console \"\$@\"\n[ -e /conf/param.conf ] && . /conf/param.conf\n" > "${ORDER_FILE}"
    fi

    if [[ -f "${RD_DIR}/scripts/halium" ]]; then
        python3 - "${RD_DIR}/scripts/halium" <<'\''PYEOF'\''
import sys
p = sys.argv[1]
txt = open(p).read()
old = "droidian_minienv() {\n\t# Executes the command preferring the minienv libraries\n"
new = "droidian_minienv() {\n\t# Executes the command preferring the minienv libraries\n\tif [ ! -x /minienv/lib/droidian-minienv-linker.so ]; then \"$@\"; return $?; fi\n"
if old in txt and "if [ ! -x /minienv/lib/droidian-minienv-linker.so ]" not in txt:
    open(p, "w").write(txt.replace(old, new, 1))
PYEOF
    fi

    for bin in lvm dmsetup e2fsck resize2fs blkid; do
        if ! find "${RD_DIR}" -name "$bin" | grep -q .; then
            echo "WARNING: Expected binary '\''$bin'\'' not found inside initrd!" >&2
        fi
    done

    if [[ -d "${RD_DIR}/usr/lib/modules" ]]; then
        rm -rf "${RD_DIR}/usr/lib/modules"/*
    fi
    if [[ -d "${RD_DIR}/lib/modules" && ! -L "${RD_DIR}/lib/modules" ]]; then
        rm -rf "${RD_DIR}/lib/modules"/*
    fi

    rm -rf \
        "${RD_DIR}/minienv" \
        "${RD_DIR}/usr/share/X11/xkb" \
        "${RD_DIR}/usr/lib/udev/hwdb.d" \
        "${RD_DIR}/usr/lib/udev/hwdb.bin" \
        "${RD_DIR}/usr/share/plymouth" \
        "${RD_DIR}/usr/lib/aarch64-linux-gnu/plymouth" \
        "${RD_DIR}/usr/bin/plymouth" \
        "${RD_DIR}/usr/sbin/plymouthd"

    CLEAN_RD="${WORK}/boot-ramdisk-redfin.img"
    (cd "${RD_DIR}" && find . | sort | cpio -o -H newc -R 0:0 2>/dev/null | gzip -9 > "${CLEAN_RD}")

    BOOT_RD_BYTES="$(stat -c %s "${CLEAN_RD}")"
    VENDOR_RD_BYTES="$(stat -c %s "${WORK}/vendor_ramdisk.img")"
    TOTAL_RD_BYTES=$(( BOOT_RD_BYTES + VENDOR_RD_BYTES ))
    MAX_RD_BYTES=$(( 15 * 1024 * 1024 ))

    python3 - "${BOOT_RD_BYTES}" "${VENDOR_RD_BYTES}" "${TOTAL_RD_BYTES}" "${MAX_RD_BYTES}" <<PYEOF
import sys
b, v, t, m = map(int, sys.argv[1:5])
print(">>> Ramdisk budget check:")
print(f"    boot ramdisk:        {b/1048576:6.2f} MiB ({b} B)")
print(f"    vendor_boot ramdisk: {v/1048576:6.2f} MiB ({v} B)")
print(f"    TOTAL:               {t/1048576:6.2f} MiB / {m/1048576:.2f} MiB max")
if t >= m:
    raise SystemExit("ERROR: Combined ramdisk exceeds Pixel 5 15 MiB dtb_offset window!")
PYEOF

    echo ">>> 3. Assembling Header v3 boot.img and vendor_boot.img..."
    VENDOR_CMDLINE="console=ttyMSM0,115200n8 androidboot.console=ttyMSM0 printk.devkmsg=on msm_rtb.filter=0x237 ehci-hcd.park=3 service_locator.enable=1 androidboot.memcg=1 cgroup.memory=nokmem lpm_levels.sleep_disabled=1 usbcore.autosuspend=7 androidboot.usbcontroller=a600000.dwc3 swiotlb=2048 androidboot.boot_devices=soc/1d84000.ufshc loop.max_part=7 loop.hw_queue_depth=31 snd_soc_cs35l41_i2c.async_probe=1 i2c_qcom_geni.async_probe=1 st21nfc.async_probe=1 spmi_pmic_arb.async_probe=1 ufs_qcom.async_probe=1 spi-geni-qcom.async_probe=1 cnss_utils.async_probe=1 droidian.lvm.prefer"

    mkbootimg \
        --header_version 3 \
        --os_version 14.0.0 \
        --os_patch_level 2023-11 \
        --kernel "${WORK}/Image.lz4" \
        --ramdisk "${CLEAN_RD}" \
        --cmdline "" \
        --output "${OUT_DIR}/boot.img" \
        --vendor_cmdline "${VENDOR_CMDLINE}" \
        --vendor_ramdisk "${WORK}/vendor_ramdisk.img" \
        --dtb "${WORK}/dtb.img" \
        --pagesize 4096 \
        --base 0x00000000 \
        --kernel_offset 0x00008000 \
        --ramdisk_offset 0x01000000 \
        --tags_offset 0x00000100 \
        --dtb_offset 0x01f00000 \
        --vendor_boot "${OUT_DIR}/vendor_boot.img"

    cp -f /inputs/kernel-flash/vbmeta.img "${OUT_DIR}/vbmeta.img"

    echo ">>> 4. Generating SHA256SUMS..."
    cd "${OUT_DIR}"
    SUM_FILES=()
    for f in boot.img vendor_boot.img vbmeta.img userdata.img; do
        if [[ -f "${f}" ]]; then
            SUM_FILES+=("${f}")
        fi
    done
    sha256sum "${SUM_FILES[@]}" > SHA256SUMS
    cat SHA256SUMS
    ls -lh "${SUM_FILES[@]}"
'
