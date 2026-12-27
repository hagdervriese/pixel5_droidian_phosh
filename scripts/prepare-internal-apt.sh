#!/usr/bin/env bash
set -euo pipefail

# Populates workdir/apt/ (used by rootfs-templates' built-in use_internal_repository=yes)
# with:
#   1. Our clean-room Pixel 5 packages from workdir/local-apt/
#   2. The official Halium 14 (api34) .deb packages from Droidian's official
#      snapshots/next archive (SHA256-verified) so we can build on the rock-solid
#      frozen Droidian 101 (Debian 13 Trixie) base without Forky/Sid breakage.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"
CONTAINER_NAME="${CONTAINER_NAME:-}"
APT_DIR="${ROOT_DIR}/workdir/apt"
CACHE_DIR="${ROOT_DIR}/workdir/api34-cache"

mkdir -p "${APT_DIR}" "${CACHE_DIR}"

python3 - "${CACHE_DIR}" <<'PYEOF'
import gzip, hashlib, os, re, sys, urllib.request

cache_dir = sys.argv[1]
base = "http://releases.droidian.org/snapshots/next"
wanted = [
    ("binary-arm64", "adaptation-hybris-common"),
    ("binary-arm64", "adaptation-hybris-phone"),
    ("binary-arm64", "adaptation-hybris-api34"),
    ("binary-arm64", "adaptation-hybris-api34-phone"),
    ("binary-arm64", "adaptation-hybris-devtools"),
    ("binary-all",   "droidian-quirks-api34"),
    ("binary-arm64", "android-system-gsi-34"),
    ("binary-all",   "lxc-android"),
    ("binary-arm64", "droidian-apex-manager"),
    ("binary-arm64", "libgbinder"),
    ("binary-arm64", "libgbinder-tools"),
]

indexes = {}
for arch in ("binary-arm64", "binary-all"):
    url = f"{base}/dists/rolling/main/{arch}/Packages.gz"
    print(f">>> Fetching {url}...", flush=True)
    req = urllib.request.Request(url, headers={"User-Agent": "droidian-redfin/1.0"})
    indexes[arch] = gzip.decompress(urllib.request.urlopen(req, timeout=30).read()).decode("utf-8", "ignore")

def find_stanza(text, pkg):
    for stanza in text.split("\n\n"):
        if re.search(rf"^Package: {re.escape(pkg)}$", stanza, re.M):
            fn = re.search(r"^Filename: (\S+)", stanza, re.M).group(1)
            sha = re.search(r"^SHA256: ([0-9a-f]+)", stanza, re.M).group(1)
            ver = re.search(r"^Version: (\S+)", stanza, re.M).group(1)
            deps = re.search(r"^Depends: (.+)", stanza, re.M)
            return fn, sha, ver, (deps.group(1) if deps else "")
    return None

for arch, pkg in wanted:
    info = find_stanza(indexes[arch], pkg)
    if not info:
        other = "binary-all" if arch == "binary-arm64" else "binary-arm64"
        info = find_stanza(indexes[other], pkg)
    if not info:
        raise SystemExit(f"ERROR: Package {pkg} not found in snapshots/next!")
    fn, sha, ver, deps = info
    dest = os.path.join(cache_dir, os.path.basename(fn))
    need_dl = True
    if os.path.isfile(dest):
        got = hashlib.sha256(open(dest, "rb").read()).hexdigest()
        if got == sha:
            print(f"    [cached] {pkg} ({ver})")
            need_dl = False
    if need_dl:
        dl_url = f"{base}/{fn}"
        print(f"    [download] {pkg} ({ver}) <- {dl_url}", flush=True)
        req = urllib.request.Request(dl_url, headers={"User-Agent": "droidian-redfin/1.0"})
        data = urllib.request.urlopen(req, timeout=120).read()
        got = hashlib.sha256(data).hexdigest()
        if got != sha:
            raise SystemExit(f"SHA256 mismatch for {pkg}: expected {sha}, got {got}")
        with open(dest, "wb") as f:
            f.write(data)
    if deps:
        print(f"      Depends: {deps}")

# Also fetch official Droidian Qt6 droidian-camera 17 from production/trixie
cam_url = "http://production.repo.droidian.org/pool/main/d/droidian-camera/droidian-camera_17+git20250622031445.a00e75c.next.production_arm64.deb"
cam_sha = "6867bbb651fcbc3605e4b6b3fcf702eb4847d142ca0fff2b6c9f53b9feb4d109"
cam_dest = os.path.join(cache_dir, os.path.basename(cam_url))
if os.path.isfile(cam_dest) and hashlib.sha256(open(cam_dest, "rb").read()).hexdigest() == cam_sha:
    print("    [cached] droidian-camera (17+git20250622031445.a00e75c.next.production)")
else:
    print(f"    [download] droidian-camera (17) <- {cam_url}", flush=True)
    req = urllib.request.Request(cam_url, headers={"User-Agent": "droidian-redfin/1.0"})
    data = urllib.request.urlopen(req, timeout=120).read()
    got = hashlib.sha256(data).hexdigest()
    if got != cam_sha:
        raise SystemExit(f"SHA256 mismatch for droidian-camera 17: expected {cam_sha}, got {got}")
    with open(cam_dest, "wb") as f:
        f.write(data)
PYEOF

rm -f "${APT_DIR}"/*.deb "${APT_DIR}/Packages" "${APT_DIR}/Packages.gz" "${APT_DIR}/Release"
cp -f "${CACHE_DIR}"/*.deb "${APT_DIR}/"
cp -f "${ROOT_DIR}"/workdir/local-apt/*.deb "${APT_DIR}/"

echo ">>> Indexing internal APT repository with Origin: Droidian..."
PODMAN_ARGS=(--rm --log-driver=none)
if [[ -n "${CONTAINER_NAME}" ]]; then
    PODMAN_ARGS+=(--name "${CONTAINER_NAME}")
fi
podman run "${PODMAN_ARGS[@]}" \
    -v "${ROOT_DIR}:/work" \
    "${IMAGE_NAME}" \
    bash -euo pipefail -c '
        cd /work/workdir/apt
        dpkg-scanpackages --multiversion . > Packages
        gzip -9c Packages > Packages.gz
        apt-ftparchive -o APT::FTPArchive::Release::Origin=Droidian release . > Release
        ls -lh /work/workdir/apt/
    '
