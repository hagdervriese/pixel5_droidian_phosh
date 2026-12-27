#!/usr/bin/env bash
set -euo pipefail

# Clean-room cross-build of upstream mer-hybris/nfcd-binder-plugin (v1.2.2, BSD-3-Clause)
# with AIDL android.hardware.nfc.INfc support and the Pixel 5 ST21NFC wake-cycle fix.
# Outputs: workdir/local-apt/nfcd-binder-plugin_1.2.2-1+redfin_arm64.deb

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"
CONTAINER_NAME="${CONTAINER_NAME:-}"
SRC_DIR="${ROOT_DIR}/workdir/nfcd-binder-plugin"
DEV_CACHE="${ROOT_DIR}/workdir/nfcd-dev-cache"
OUT_DIR="${ROOT_DIR}/workdir/local-apt"
PATCH_FILE="${ROOT_DIR}/patches/nfcd-binder-plugin-st21nfc-wake-race.patch"
TAG="1.2.2"
DEB_VER="1.2.2-1+redfin"

mkdir -p "${DEV_CACHE}" "${OUT_DIR}"

if [[ ! -d "${SRC_DIR}/.git" ]]; then
    echo ">>> Cloning mer-hybris/nfcd-binder-plugin (${TAG})..."
    git clone --depth 1 --branch "${TAG}" https://github.com/mer-hybris/nfcd-binder-plugin.git "${SRC_DIR}"
fi

echo ">>> Fetching arm64 build headers from official Droidian snapshots/next..."
python3 - "${DEV_CACHE}" <<'PYEOF'
import gzip, hashlib, os, re, sys, urllib.request

cache_dir = sys.argv[1]
base = "http://releases.droidian.org/snapshots/next"
wanted = [
    "libgbinder",
    "libgbinder-dev",
    "libglibutil",
    "libglibutil-dev",
    "libncicore",
    "libncicore-dev",
    "libnciplugin",
    "libnciplugin-dev",
    "libnfcd-dev",
]

url = f"{base}/dists/rolling/main/binary-arm64/Packages.gz"
req = urllib.request.Request(url, headers={"User-Agent": "droidian-redfin/1.0"})
index = gzip.decompress(urllib.request.urlopen(req, timeout=30).read()).decode("utf-8", "ignore")

for pkg in wanted:
    found = None
    for stanza in index.split("\n\n"):
        if re.search(rf"^Package: {re.escape(pkg)}$", stanza, re.M):
            fn = re.search(r"^Filename: (\S+)", stanza, re.M).group(1)
            sha = re.search(r"^SHA256: ([0-9a-f]+)", stanza, re.M).group(1)
            ver = re.search(r"^Version: (\S+)", stanza, re.M).group(1)
            found = (fn, sha, ver)
            break
    if not found:
        raise SystemExit(f"ERROR: {pkg} not found in snapshots/next")
    fn, sha, ver = found
    dest = os.path.join(cache_dir, os.path.basename(fn))
    if os.path.isfile(dest) and hashlib.sha256(open(dest, "rb").read()).hexdigest() == sha:
        print(f"    [cached] {pkg} ({ver})")
        continue
    dl_url = f"{base}/{fn}"
    print(f"    [download] {pkg} ({ver})")
    data = urllib.request.urlopen(urllib.request.Request(dl_url, headers={"User-Agent": "droidian-redfin/1.0"}), timeout=60).read()
    if hashlib.sha256(data).hexdigest() != sha:
        raise SystemExit(f"SHA256 mismatch for {pkg}")
    with open(dest, "wb") as f:
        f.write(data)
PYEOF

echo ">>> Cross-compiling nfcd-binder-plugin ${DEB_VER} (arm64) inside container..."
PODMAN_ARGS=(--rm --log-driver=none)
if [[ -n "${CONTAINER_NAME}" ]]; then
    PODMAN_ARGS+=(--name "${CONTAINER_NAME}")
fi
podman run "${PODMAN_ARGS[@]}" \
    -v "${ROOT_DIR}:/work" \
    -e "DEB_VER=${DEB_VER}" \
    "${IMAGE_NAME}" \
    bash -euo pipefail -c '
        SYSROOT=/tmp/nfc-sysroot
        BUILD=/tmp/nfc-build
        PKG=/tmp/nfc-pkg
        rm -rf "${SYSROOT}" "${BUILD}" "${PKG}"
        mkdir -p "${SYSROOT}" "${BUILD}" "${PKG}/DEBIAN" "${PKG}/usr/lib/nfcd/plugins" "${PKG}/usr/share/doc/nfcd-binder-plugin"

        for deb in /work/workdir/nfcd-dev-cache/*.deb; do
            dpkg-deb -x "${deb}" "${SYSROOT}"
        done

        # Rewrite pkg-config paths inside sysroot so cross pkg-config resolves cleanly
        for pc in $(find "${SYSROOT}" -name "*.pc"); do
            sed -i \
                -e "s|^prefix=/usr|prefix=${SYSROOT}/usr|g" \
                -e "s|^includedir=/usr/include|includedir=${SYSROOT}/usr/include|g" \
                -e "s|^libdir=/usr/lib|libdir=${SYSROOT}/usr/lib|g" \
                -e "s|-I/usr/include|-I${SYSROOT}/usr/include|g" \
                -e "s|-L/usr/lib|-L${SYSROOT}/usr/lib|g" \
                "${pc}"
        done

        cp -a /work/workdir/nfcd-binder-plugin/. "${BUILD}/"
        cd "${BUILD}"
        if [[ -f /work/patches/nfcd-binder-plugin-st21nfc-wake-race.patch ]]; then
            patch -p1 < /work/patches/nfcd-binder-plugin-st21nfc-wake-race.patch
        fi

        export PKG_CONFIG_PATH="${SYSROOT}/usr/lib/aarch64-linux-gnu/pkgconfig:${SYSROOT}/usr/lib/pkgconfig:/usr/lib/aarch64-linux-gnu/pkgconfig"
        export PKG_CONFIG_LIBDIR="${PKG_CONFIG_PATH}"

        make clean >/dev/null 2>&1 || true
        make release \
            CROSS_COMPILE=aarch64-linux-gnu- \
            CFLAGS="-I${SYSROOT}/usr/include -Wno-unused-function" \
            LDFLAGS="-L${SYSROOT}/usr/lib/aarch64-linux-gnu -L${SYSROOT}/usr/lib"

        aarch64-linux-gnu-strip --strip-unneeded build/release/binder.so
        install -m 0644 build/release/binder.so "${PKG}/usr/lib/nfcd/plugins/binder.so"
        install -m 0644 LICENSE "${PKG}/usr/share/doc/nfcd-binder-plugin/copyright"

        cat > "${PKG}/DEBIAN/control" <<EOF
Package: nfcd-binder-plugin
Version: ${DEB_VER}
Section: comm
Priority: optional
Architecture: arm64
Maintainer: Droidian Pixel 5 Port <redfin@local>
Depends: libgbinder (>= 1.1.45), libglibutil (>= 1.0.52), libncicore, libnciplugin, libglib2.0-0t64, libc6
Description: Binder (HIDL + AIDL) plugin for nfcd (Pixel 5 ST21NFC build)
 Built cleanly from upstream mer-hybris/nfcd-binder-plugin 1.2.2 with AIDL
 android.hardware.nfc.INfc support and the ST21NFC wake-cycle race fix.
EOF

        OUT_DEB="/work/workdir/local-apt/nfcd-binder-plugin_${DEB_VER}_arm64.deb"
        dpkg-deb --build --root-owner-group "${PKG}" "${OUT_DEB}"
        ls -lh "${OUT_DEB}"
        file "${PKG}/usr/lib/nfcd/plugins/binder.so" 2>/dev/null || readelf -h "${PKG}/usr/lib/nfcd/plugins/binder.so" | grep -E "Class|Machine"
    '
