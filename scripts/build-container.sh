#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"

echo ">>> Building container image ${IMAGE_NAME}..."
podman build -t "${IMAGE_NAME}" -f "${ROOT_DIR}/container/Containerfile" "${ROOT_DIR}/container"
echo ">>> Built ${IMAGE_NAME}."
