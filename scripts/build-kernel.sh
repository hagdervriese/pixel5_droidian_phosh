#!/usr/bin/env bash
set -euo pipefail

# Standalone Halium 14 Linux 4.19 kernel build for Google Pixel 5 (redfin).
# Compiles android_kernel_google_redbull (default branch: halium-14) inside the
# droidian-redfin-builder:trixie container using pinned AOSP Clang/LLVM tools
# and outputs boot.img, vendor_boot.img, vbmeta.img, and device_redfin.tar.xz
# into workdir/kernel-out/ with zero dependency on ubuntu-touch-redfin.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-droidian-redfin-builder:trixie}"
KERNEL_REPO="${KERNEL_REPO:-https://github.com/hagdervriese/android_kernel_google_redbull.git}"
KERNEL_BRANCH="${KERNEL_BRANCH:-halium-14}"
KERNEL_DEFCONFIG="${KERNEL_DEFCONFIG:-halium_redfin_defconfig}"
KERNEL_LTO_MODE="${KERNEL_LTO_MODE:-auto}" # auto (<20 GiB RAM -> thin), thin, or full
CLANG_BRANCH="${CLANG_BRANCH:-android12L-gsi}"
CLANG_REVISION="${CLANG_REVISION:-r416183b}"
BUILD_TOOLS_BRANCH="${BUILD_TOOLS_BRANCH:-main-kernel-build-2023}"
CONTAINER_NAME="${CONTAINER_NAME:-}"

TOOLS_DIR="${ROOT_DIR}/workdir/kernel-tools"
KERNEL_SRC="${ROOT_DIR}/workdir/kernel-src"
KERNEL_OBJ="${ROOT_DIR}/workdir/kernel-obj"
KERNEL_OUT="${ROOT_DIR}/workdir/kernel-out"
META_FILE="${KERNEL_OUT}/.kernel-source-meta"

mkdir -p "${TOOLS_DIR}" "${KERNEL_OBJ}" "${KERNEL_OUT}"

clone_tool_if_missing() {
    local url="$1"
    local branch="$2"
    local dest="$3"
    if [[ ! -d "${dest}" ]]; then
        echo ">>> Cloning ${url} (${branch}) -> ${dest}..."
        git clone --depth 1 -b "${branch}" "${url}" "${dest}"
    fi
}

# 1. Fetch pinned AOSP Clang + kernel build tools + avbtool (cached in workdir/kernel-tools)
CLANG_DIR="${TOOLS_DIR}/clang-${CLANG_REVISION}"
if [[ ! -x "${CLANG_DIR}/bin/clang" ]]; then
    echo ">>> Fetching AOSP Clang ${CLANG_REVISION} (${CLANG_BRANCH}) — one-time ~2.5 GB download, cached in workdir/kernel-tools/..."
    rm -rf "${TOOLS_DIR}/clang-tmp" "${CLANG_DIR}"
    git clone --depth 1 -b "${CLANG_BRANCH}" \
        https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 \
        "${TOOLS_DIR}/clang-tmp"
    mv "${TOOLS_DIR}/clang-tmp/clang-${CLANG_REVISION}" "${CLANG_DIR}"
    rm -rf "${TOOLS_DIR}/clang-tmp"
    # Replace legacy python wrapper with direct binary symlink if present
    if [[ -f "${CLANG_DIR}/bin/clang" ]] && head -n 1 "${CLANG_DIR}/bin/clang" 2>/dev/null | grep -q "python"; then
        if [[ -x "${CLANG_DIR}/bin/clang.real" ]]; then
            ln -sf clang.real "${CLANG_DIR}/bin/clang"
        elif [[ -x "${CLANG_DIR}/bin/real-clang" ]]; then
            ln -sf real-clang "${CLANG_DIR}/bin/clang"
        fi
    fi
fi

clone_tool_if_missing \
    "https://android.googlesource.com/platform/prebuilts/build-tools" \
    "${BUILD_TOOLS_BRANCH}" \
    "${TOOLS_DIR}/build-tools"

clone_tool_if_missing \
    "https://android.googlesource.com/kernel/prebuilts/build-tools" \
    "${BUILD_TOOLS_BRANCH}" \
    "${TOOLS_DIR}/kernel-build-tools"

clone_tool_if_missing \
    "https://android.googlesource.com/platform/external/avb" \
    "android13-gsi" \
    "${TOOLS_DIR}/avb"

# 2. Resolve LTO mode & job concurrency based on host RAM (Full LTO needs ~12-16 GiB RAM at link-vmlinux)
MEM_TOTAL_KB="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
MEM_TOTAL_GIB=$(( MEM_TOTAL_KB / 1024 / 1024 ))
if [[ "${KERNEL_LTO_MODE}" == "auto" ]]; then
    if (( MEM_TOTAL_GIB < 20 )); then
        RESOLVED_LTO_MODE="thin"
    else
        RESOLVED_LTO_MODE="full"
    fi
else
    RESOLVED_LTO_MODE="${KERNEL_LTO_MODE}"
fi

NCPU="$(nproc --all)"
BUILD_JOBS="${NCPU}"
if (( MEM_TOTAL_GIB > 0 && MEM_TOTAL_GIB < 12 )); then
    SAFE_JOBS=$(( MEM_TOTAL_GIB / 2 ))
    (( SAFE_JOBS < 2 )) && SAFE_JOBS=2
    (( SAFE_JOBS < BUILD_JOBS )) && BUILD_JOBS="${SAFE_JOBS}"
fi
echo ">>> Host RAM: ~${MEM_TOTAL_GIB} GiB | LTO mode: ${RESOLVED_LTO_MODE} | Build jobs: ${BUILD_JOBS}/${NCPU}"

# 3. Fetch or update kernel source (supports git URL + branch, or local git/source dir)
WANTED_META="${KERNEL_REPO}|${KERNEL_BRANCH}|${KERNEL_DEFCONFIG}|${RESOLVED_LTO_MODE}"
PREV_META="$(cat "${META_FILE}" 2>/dev/null || true)"
if [[ "${PREV_META}" != "${WANTED_META}" ]]; then
    echo ">>> Kernel source/config/LTO mode changed; cleaning ${KERNEL_OBJ}..."
    rm -rf "${KERNEL_OBJ}"
    mkdir -p "${KERNEL_OBJ}"
fi

if [[ -d "${KERNEL_REPO}" ]]; then
    echo ">>> Using local kernel source directory: ${KERNEL_REPO}"
    KERNEL_SRC_MOUNT="$(realpath "${KERNEL_REPO}")"
else
    if [[ -d "${KERNEL_SRC}/.git" ]]; then
        CUR_URL="$(git -C "${KERNEL_SRC}" remote get-url origin 2>/dev/null || true)"
        if [[ "${CUR_URL}" != "${KERNEL_REPO}" ]]; then
            echo ">>> Switching kernel repo from ${CUR_URL} to ${KERNEL_REPO}..."
            rm -rf "${KERNEL_SRC}"
        fi
    fi
    if [[ ! -d "${KERNEL_SRC}/.git" ]]; then
        echo ">>> Cloning kernel ${KERNEL_REPO} (${KERNEL_BRANCH})..."
        git clone --depth 1 -b "${KERNEL_BRANCH}" "${KERNEL_REPO}" "${KERNEL_SRC}"
    else
        echo ">>> Updating kernel ${KERNEL_REPO} (${KERNEL_BRANCH})..."
        git -C "${KERNEL_SRC}" fetch --depth 1 origin "${KERNEL_BRANCH}"
        git -C "${KERNEL_SRC}" checkout -f FETCH_HEAD
    fi
    KERNEL_SRC_MOUNT="${KERNEL_SRC}"
fi

# 3. Compile kernel, modules, vendor_ramdisk.img, vbmeta.img, and device_redfin.tar.xz inside container
PODMAN_ARGS=(--rm --log-driver=none)
if [[ -n "${CONTAINER_NAME}" ]]; then
    PODMAN_ARGS+=(--name "${CONTAINER_NAME}")
fi
PODMAN_ARGS+=(
    -v "${ROOT_DIR}:/work"
    -v "${KERNEL_SRC_MOUNT}:/kernel-src:ro"
    -e "KERNEL_DEFCONFIG=${KERNEL_DEFCONFIG}"
    -e "CLANG_REVISION=${CLANG_REVISION}"
    -e "RESOLVED_LTO_MODE=${RESOLVED_LTO_MODE}"
    -e "BUILD_JOBS=${BUILD_JOBS}"
)

echo ">>> Compiling Pixel 5 kernel (${KERNEL_DEFCONFIG}) inside ${IMAGE_NAME}..."
podman run "${PODMAN_ARGS[@]}" "${IMAGE_NAME}" bash -euo pipefail -c '
    TOOLS="/work/workdir/kernel-tools"
    CLANG_BIN="${TOOLS}/clang-${CLANG_REVISION}/bin"
    BUILD_TOOLS_BIN="${TOOLS}/build-tools/linux-x86/bin"
    BUILD_TOOLS_PATH="${TOOLS}/build-tools/path/linux-x86"
    KERNEL_BUILD_TOOLS_BIN="${TOOLS}/kernel-build-tools/linux-x86/bin"
    KERNEL_OBJ="/work/workdir/kernel-obj"
    KERNEL_OUT="/work/workdir/kernel-out"

    # Build isolated host-tools shim matching Halium LLVM kernel build expectations
    HOST_TOOLS="/tmp/host-tools"
    EXTRA_PATH="/tmp/extra-toybox"
    rm -rf "${HOST_TOOLS}" "${EXTRA_PATH}" /tmp/mod-install /tmp/vendor-rd /tmp/dev-tar-stage /tmp/empty-rd
    mkdir -p "${HOST_TOOLS}" "${EXTRA_PATH}" /tmp/mod-install /tmp/vendor-rd /tmp/dev-tar-stage /tmp/empty-rd

    git config --global --add safe.directory "*"

    for tool in bash git perl sh sync tar yes; do
        ln -sf "$(command -v "${tool}")" "${HOST_TOOLS}/${tool}"
    done
    if [[ ! -x "${BUILD_TOOLS_BIN}/make" ]] && command -v make >/dev/null 2>&1; then
        ln -sf "$(command -v make)" "${HOST_TOOLS}/make"
    fi
    if [[ ! -x "${KERNEL_BUILD_TOOLS_BIN}/depmod" ]] && command -v depmod >/dev/null 2>&1; then
        ln -sf "$(command -v depmod)" "${HOST_TOOLS}/depmod"
    fi
    for tool in dd expr nproc tr; do
        ln -sf "${BUILD_TOOLS_BIN}/toybox" "${EXTRA_PATH}/${tool}"
    done

    export ARCH="arm64"
    export CROSS_COMPILE="aarch64-linux-gnu-"
    export CROSS_COMPILE_ARM32="arm-linux-androideabi-"
    export LLVM=1
    export LLVM_IAS=1
    export LD="ld.lld"
    export HOSTLDFLAGS="-fuse-ld=lld --rtlib=compiler-rt"
    export DTC_EXT="${KERNEL_BUILD_TOOLS_BIN}/dtc"

    KBUILD_PATH="${CLANG_BIN}:${BUILD_TOOLS_BIN}:${BUILD_TOOLS_PATH}:${EXTRA_PATH}:${KERNEL_BUILD_TOOLS_BIN}:${HOST_TOOLS}"
    MAKE_OPTS=(
        "O=${KERNEL_OBJ}"
        "ARCH=arm64"
        "LLVM=1"
        "LLVM_IAS=1"
        "LD=ld.lld"
        "DTC_EXT=${DTC_EXT}"
    )

    echo ">>> [1/4] Configuring & compiling kernel (${KERNEL_DEFCONFIG}, LTO=${RESOLVED_LTO_MODE}, -j${BUILD_JOBS})..."
    PATH="${KBUILD_PATH}" make -C /kernel-src "${MAKE_OPTS[@]}" "${KERNEL_DEFCONFIG}"
    if [[ "${RESOLVED_LTO_MODE}" == "thin" ]]; then
        echo ">>> Enabling CONFIG_THINLTO=y to prevent OOM during link-vmlinux on <20 GiB RAM hosts..."
        /kernel-src/scripts/config --file "${KERNEL_OBJ}/.config" --enable THINLTO
        PATH="${KBUILD_PATH}" make -C /kernel-src "${MAKE_OPTS[@]}" olddefconfig
    fi
    PATH="${KBUILD_PATH}" make -C /kernel-src "${MAKE_OPTS[@]}" -j"${BUILD_JOBS}"
    PATH="${KBUILD_PATH}" make -C /kernel-src "${MAKE_OPTS[@]}" \
        INSTALL_MOD_STRIP=1 INSTALL_MOD_PATH="/tmp/mod-install" modules_install

    IMAGE_LZ4="${KERNEL_OBJ}/arch/arm64/boot/Image.lz4"
    if [[ ! -f "${IMAGE_LZ4}" ]]; then
        lz4 -l -9 "${KERNEL_OBJ}/arch/arm64/boot/Image" "${IMAGE_LZ4}"
    fi

    echo ">>> [2/4] Concatenating Pixel 5 (lito) DTBs..."
    DTB_IMG="${KERNEL_OUT}/dtb.img"
    cat \
        "${KERNEL_OBJ}/arch/arm64/boot/dts/google/qcom-base/lito.dtb" \
        "${KERNEL_OBJ}/arch/arm64/boot/dts/google/qcom-base/lito-v2.dtb" \
        > "${DTB_IMG}"

    echo ">>> [3/4] Packing first-stage vendor_ramdisk.img and device_redfin.tar.xz..."
    MOD_ROOT="$(find /tmp/mod-install/lib/modules -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    KVER="$(basename "${MOD_ROOT}")"
    if [[ ! -f "${MOD_ROOT}/modules.dep" ]]; then
        depmod -b /tmp/mod-install "${KVER}"
    fi
    MOD_DEP="${MOD_ROOT}/modules.dep"
    echo "    Kernel version: ${KVER}"

    # Resolve vendor-modules.load + transitive dependencies into /lib/modules/*.ko
    mkdir -p /tmp/vendor-rd/lib/modules
    python3 - "${MOD_ROOT}" "/work/ramdisk-overlay/vendor-modules.load" "/tmp/vendor-rd/lib/modules" <<'\''PYEOF'\''
import os, shutil, sys

mod_root, load_file, out_dir = sys.argv[1:4]
dep_map = {}
with open(os.path.join(mod_root, "modules.dep"), "r", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or ":" not in line:
            continue
        left, right = line.split(":", 1)
        dep_map[left.strip()] = [x for x in right.strip().split() if x]

by_basename = {}
for rel in dep_map:
    by_basename[os.path.basename(rel)] = rel

wanted = []
seen = set()
def add_with_deps(rel):
    if rel in seen:
        return
    seen.add(rel)
    for dep in dep_map.get(rel, []):
        add_with_deps(dep)
    wanted.append(rel)

with open(load_file, "r", encoding="utf-8") as f:
    for raw in f:
        name = raw.strip()
        if not name or name.startswith("#"):
            continue
        rel = by_basename.get(name)
        if not rel:
            print(f"    WARNING: module {name} listed in vendor-modules.load not found in {mod_root}", file=sys.stderr)
            continue
        add_with_deps(rel)

for rel in wanted:
    shutil.copy2(os.path.join(mod_root, rel), os.path.join(out_dir, os.path.basename(rel)))

for meta in ("modules.alias", "modules.softdep"):
    src = os.path.join(mod_root, meta)
    if os.path.isfile(src):
        shutil.copy2(src, os.path.join(out_dir, meta))

shutil.copy2(load_file, os.path.join(out_dir, "modules.load"))

# Rewrite modules.dep for flat /lib/modules/*.ko layout in vendor_boot ramdisk
with open(os.path.join(mod_root, "modules.dep"), "r", encoding="utf-8") as src, \
     open(os.path.join(out_dir, "modules.dep"), "w", encoding="utf-8") as dst:
    for line in src:
        line = line.strip()
        if not line or ":" not in line:
            continue
        left, right = line.split(":", 1)
        deps = " ".join(f"/lib/modules/{os.path.basename(d)}" for d in right.strip().split() if d)
        dst.write(f"/lib/modules/{os.path.basename(left.strip())}:")
        if deps:
            dst.write(f" {deps}")
        dst.write("\n")

print(f"    Included {len(wanted)} first-stage modules in vendor_ramdisk")
PYEOF

    VENDOR_RD="${KERNEL_OUT}/vendor_ramdisk.img"
    (cd /tmp/vendor-rd && find . | sort | cpio -o -H newc -R 0:0 2>/dev/null | gzip -9 > "${VENDOR_RD}")

    # Package full kernel modules tarball in the exact layout expected by scripts/build-deb.sh
    TAR_MOD_DIR="/tmp/dev-tar-stage/system/opt/halium-overlay/lib/modules/${KVER}"
    mkdir -p "$(dirname "${TAR_MOD_DIR}")"
    cp -a "${MOD_ROOT}" "${TAR_MOD_DIR}"
    rm -f "${TAR_MOD_DIR}/build" "${TAR_MOD_DIR}/source"
    tar -C /tmp/dev-tar-stage -cJf "${KERNEL_OUT}/device_redfin.tar.xz" system

    echo ">>> [4/4] Assembling Header v3 boot.img, vendor_boot.img, and blank AVB0 vbmeta.img..."
    (cd /tmp/empty-rd && find . | sort | cpio -o -H newc -R 0:0 2>/dev/null | gzip -9 > /tmp/empty-rd.img)
    mkbootimg \
        --header_version 3 \
        --os_version 14.0.0 \
        --os_patch_level 2023-11 \
        --kernel "${IMAGE_LZ4}" \
        --ramdisk /tmp/empty-rd.img \
        --cmdline "" \
        --output "${KERNEL_OUT}/boot.img" \
        --vendor_cmdline "droidian.lvm.prefer" \
        --vendor_ramdisk "${VENDOR_RD}" \
        --dtb "${DTB_IMG}" \
        --pagesize 4096 \
        --base 0x00000000 \
        --kernel_offset 0x00008000 \
        --ramdisk_offset 0x01000000 \
        --tags_offset 0x00000100 \
        --dtb_offset 0x01f00000 \
        --vendor_boot "${KERNEL_OUT}/vendor_boot.img"

    AVBTOOL="${TOOLS}/avb/avbtool.py"
    if [[ ! -f "${AVBTOOL}" ]]; then
        AVBTOOL="${TOOLS}/avb/avbtool"
    fi
    python3 "${AVBTOOL}" make_vbmeta_image \
        --output "${KERNEL_OUT}/vbmeta.img" \
        --padding_size 4096

    cp -f "${IMAGE_LZ4}" "${KERNEL_OUT}/Image.lz4"
    ls -lh "${KERNEL_OUT}/boot.img" "${KERNEL_OUT}/vendor_boot.img" "${KERNEL_OUT}/vbmeta.img" "${KERNEL_OUT}/device_redfin.tar.xz"
'

printf '%s\n' "${WANTED_META}" > "${META_FILE}"
echo ">>> Standalone kernel build complete -> ${KERNEL_OUT}/"
