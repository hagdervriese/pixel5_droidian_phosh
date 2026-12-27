#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"
CONTAINER_NAME="${CONTAINER_NAME:-}"
UT_DEVICE_TAR="${UT_DEVICE_TAR:-${ROOT_DIR}/workdir/kernel-out/device_redfin.tar.xz}"
APT_DIR="${ROOT_DIR}/workdir/local-apt"

if [[ ! -f "${UT_DEVICE_TAR}" ]]; then
    echo "ERROR: Missing kernel modules tarball: ${UT_DEVICE_TAR}" >&2
    echo "Run ./scripts/build-kernel.sh first or set UT_DEVICE_TAR=/path/to/device_redfin.tar.xz" >&2
    exit 1
fi

mkdir -p "${APT_DIR}" "${ROOT_DIR}/workdir/build-deb"

echo ">>> Building adaptation-google-redfin & linux-modules-google-redfin .debs inside ${IMAGE_NAME}..."

PODMAN_ARGS=(--rm --log-driver=none)
if [[ -n "${CONTAINER_NAME}" ]]; then
    PODMAN_ARGS+=(--name "${CONTAINER_NAME}")
fi
podman run "${PODMAN_ARGS[@]}" \
    -v "${ROOT_DIR}:/work" \
    -v "${UT_DEVICE_TAR}:/inputs/device_redfin.tar.xz:ro" \
    "${IMAGE_NAME}" \
    bash -euo pipefail -c '
        rm -rf /work/workdir/build-deb/*
        mkdir -p /work/workdir/build-deb/src /work/workdir/local-apt

        # 1. Build clean-room adaptation-google-redfin + adaptation-google-redfin-configs
        cp -a /work/adaptation-google-redfin /work/workdir/build-deb/src/adaptation-google-redfin
        (
            cd /work/workdir/build-deb/src/adaptation-google-redfin
            dpkg-buildpackage -us -uc -b -d
        )
        cp -fv /work/workdir/build-deb/src/adaptation-google-redfin*.deb /work/workdir/local-apt/

        # 2. Package locally compiled Pixel 5 halium-14 kernel modules into linux-modules-google-redfin (arm64)
        MOD_STAGE=/work/workdir/build-deb/linux-modules-google-redfin
        mkdir -p "${MOD_STAGE}/DEBIAN" "${MOD_STAGE}/usr/lib/modules"
        tar -xJf /inputs/device_redfin.tar.xz -C /work/workdir/build-deb system/opt/halium-overlay/lib/modules
        KVER="$(basename "$(find /work/workdir/build-deb/system/opt/halium-overlay/lib/modules -mindepth 1 -maxdepth 1 -type d | head -n 1)")"
        echo ">>> Packaging kernel modules for ${KVER}..."
        cp -a "/work/workdir/build-deb/system/opt/halium-overlay/lib/modules/${KVER}" "${MOD_STAGE}/usr/lib/modules/${KVER}"
        # Keep symlinks clean (remove build/source symlinks pointing to host paths if present)
        rm -f "${MOD_STAGE}/usr/lib/modules/${KVER}/build" "${MOD_STAGE}/usr/lib/modules/${KVER}/source"

        cat > "${MOD_STAGE}/DEBIAN/control" <<EOF
Package: linux-modules-google-redfin
Version: ${KVER}-1
Architecture: arm64
Maintainer: Pixel 5 Droidian Port <redfin@local>
Section: kernel
Priority: optional
Description: Halium 14 Linux 4.19 kernel modules for Google Pixel 5 (redfin)
 Kernel modules compiled from android_kernel_google_redbull (branch halium-14)
 with halium_redfin_defconfig.
EOF
        cat > "${MOD_STAGE}/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
if command -v depmod >/dev/null 2>&1; then
    depmod -a ${KVER} || true
fi
EOF
        chmod 755 "${MOD_STAGE}/DEBIAN/postinst"
        dpkg-deb --build --root-owner-group "${MOD_STAGE}" "/work/workdir/local-apt/linux-modules-google-redfin_${KVER}-1_arm64.deb"

        # 3. Generate local APT repo index (Packages + Release) for debos
        cd /work/workdir/local-apt
        dpkg-scanpackages --multiversion . > Packages
        gzip -9c Packages > Packages.gz
        ls -lh /work/workdir/local-apt/
    '
