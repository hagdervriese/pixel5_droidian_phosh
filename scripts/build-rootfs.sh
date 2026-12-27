#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"
CONTAINER_NAME="${CONTAINER_NAME:-}"
TEMPLATES_DIR="${ROOT_DIR}/workdir/rootfs-templates"
CACHE_TAR="${ROOT_DIR}/workdir/cache/base-droidian101-api34-phosh.tar.gz"
SSH_PUB="${SSH_PUB:-${HOME}/p5Projects/shared/scripts/debug_id_ed25519.pub}"
INJECT_SSH="${INJECT_SSH:-0}"
REBUILD_BASE="${REBUILD_BASE:-0}"

mkdir -p "${ROOT_DIR}/workdir/pre-overlay" "${ROOT_DIR}/workdir/cache" "${ROOT_DIR}/out/flash"
touch "${ROOT_DIR}/workdir/pre-overlay/.dummy"

if [ ! -d "${TEMPLATES_DIR}/.git" ]; then
    echo ">>> Cloning official droidian-releng/rootfs-templates (branch droidian)..."
    git clone --depth 1 -b droidian https://github.com/droidian-releng/rootfs-templates.git "${TEMPLATES_DIR}"
fi

cp -f "${ROOT_DIR}/recipes/build-base.yaml" "${ROOT_DIR}/workdir/build-base.yaml"
cp -f "${ROOT_DIR}/recipes/build-redfin.yaml" "${ROOT_DIR}/workdir/build-redfin.yaml"

# Stage 1: Build & cache official Droidian 101 Trixie api34 Phosh base tarball (once)
if [ "${REBUILD_BASE}" = "1" ] || [ ! -f "${CACHE_TAR}" ]; then
    echo ">>> Stage 1: Building cached Droidian 101 api34 Phosh base tarball..."
    STAGE1_ARGS=(--rm --log-driver=none --device /dev/kvm -v "${ROOT_DIR}:/work" -w /work/workdir)
    if [[ -n "${CONTAINER_NAME}" ]]; then
        STAGE1_ARGS+=(--name "${CONTAINER_NAME}")
    fi
    podman run "${STAGE1_ARGS[@]}" \
        "${IMAGE_NAME}" \
        debos \
        --fakemachine-backend=kvm \
        --cpus="$(nproc)" \
        --memory=4G \
        --scratchsize=16G \
        -t architecture:arm64 \
        -t apilevel:34 \
        -t variant:phone \
        -t version:next \
        -t droidian_version:101 \
        -t use_internal_repository:yes \
        -t hostname:pixel5 \
        /work/workdir/build-base.yaml
else
    echo ">>> Stage 1: Using cached base tarball ${CACHE_TAR}"
fi

# Stage 2: Apply Pixel 5 adaptation, generate lean initrd, and build LVM sparse userdata.img
PODMAN_ARGS=(
    --rm
    --log-driver=none
    --device /dev/kvm
    -v "${ROOT_DIR}:/work"
    -w /work/workdir
)
if [[ -n "${CONTAINER_NAME}" ]]; then
    PODMAN_ARGS+=(--name "${CONTAINER_NAME}")
fi

if [ "${INJECT_SSH}" = "1" ] && [ -f "${SSH_PUB}" ]; then
    PODMAN_ARGS+=(-v "${SSH_PUB}:/inputs/debug_id_ed25519.pub:ro")
else
    INJECT_SSH="0"
fi

echo ">>> Stage 2: Building Pixel 5 (redfin) adaptation, arm64 initrd, and LVM userdata.img..."
podman run "${PODMAN_ARGS[@]}" "${IMAGE_NAME}" \
    debos \
    --fakemachine-backend=kvm \
    --cpus="$(nproc)" \
    --memory=4G \
    --scratchsize=16G \
    -t architecture:arm64 \
    -t "inject_ssh:${INJECT_SSH}" \
    /work/workdir/build-redfin.yaml

mv -fv "${ROOT_DIR}/workdir/userdata.img" "${ROOT_DIR}/out/flash/userdata.img"
ls -lh "${ROOT_DIR}/out/flash/"
