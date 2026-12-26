#!/usr/bin/env bash
set -euo pipefail

# Safe fastboot flashing script for Google Pixel 5 (redfin) — Droidian + Phosh (Halium 14)
# NEVER touches vendor, dtbo, modem, radio, or bootloader partitions!

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLASH_DIR="${ROOT_DIR}/out/flash"

for f in vbmeta.img boot.img vendor_boot.img userdata.img; do
    if [ ! -f "${FLASH_DIR}/${f}" ]; then
        echo "ERROR: Missing ${FLASH_DIR}/${f}" >&2
        exit 1
    fi
done

usb_reset_fastboot() {
    python3 - <<'PYEOF'
import fcntl, glob, os
for d in glob.glob("/sys/bus/usb/devices/*"):
    p = os.path.join(d, "idProduct")
    if os.path.exists(p) and open(p).read().strip() == "4ee0":
        bus = int(open(os.path.join(d, "busnum")).read())
        dev = int(open(os.path.join(d, "devnum")).read())
        node = f"/dev/bus/usb/{bus:03d}/{dev:03d}"
        fd = os.open(node, os.O_WRONLY)
        fcntl.ioctl(fd, 0x5514, 0)  # USBDEVFS_RESET
        os.close(fd)
PYEOF
    sleep 0.6
}

echo ">>> Checking connected fastboot device..."
usb_reset_fastboot
fastboot devices
PRODUCT="$(fastboot getvar product 2>&1 | awk '/product:/ {print $2}' | tr -d '\r' || true)"
echo ">>> Product: ${PRODUCT:-unknown}"
if [ "${PRODUCT}" != "redfin" ]; then
    echo "ERROR: Expected product 'redfin', got '${PRODUCT}'. Aborting!" >&2
    exit 1
fi

echo ">>> Flashing vbmeta (disable-verity/verification)..."
usb_reset_fastboot
fastboot --disable-verity --disable-verification flash vbmeta "${FLASH_DIR}/vbmeta.img"

echo ">>> Flashing boot..."
usb_reset_fastboot
fastboot flash boot "${FLASH_DIR}/boot.img"

echo ">>> Flashing vendor_boot..."
usb_reset_fastboot
fastboot flash vendor_boot "${FLASH_DIR}/vendor_boot.img"

echo ">>> Flashing Droidian LVM userdata..."
usb_reset_fastboot
fastboot flash userdata "${FLASH_DIR}/userdata.img"

echo ">>> Done! Rebooting Pixel 5 into Droidian..."
usb_reset_fastboot
fastboot reboot
