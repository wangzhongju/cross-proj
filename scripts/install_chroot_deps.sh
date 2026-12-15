#!/usr/bin/env bash
set -euo pipefail

MODEL=${1:-P550}
WORKSPACE=${WORKSPACE:-/workspace}
APT_UBUNTU_PORTS_MIRROR=${APT_UBUNTU_PORTS_MIRROR:-http://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/sdk_common.sh"
sdk_export_selection
ROOTFS_DIR=${ROOTFS_DIR:-$SDK_OUTPUT_DIR/rootfs}
KERNEL_UAPI=$SDK_DIR/source/linux-eswin/include/uapi/linux

if ! mountpoint -q "$ROOTFS_DIR"; then
    echo "rootfs is not mounted: $ROOTFS_DIR" >&2
    echo "run: /workspace/scripts/chroot_mount.sh mount $MODEL" >&2
    exit 1
fi

if [ -d "$KERNEL_UAPI" ]; then
    sudo cp -an "$KERNEL_UAPI"/*.h "$ROOTFS_DIR/usr/include/linux/" || true
fi

packages=(
    gcc g++ build-essential cmake pkg-config libc6-dev libstdc++-14-dev
    libnuma-dev libfreetype-dev libharfbuzz-dev
    ffmpeg libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev
    libprotobuf-dev protobuf-compiler libyaml-cpp-dev libssl-dev
    es-sdk-log es-sdk-memory es-sdk-memcp es-sdk-cipher es-sdk-numa
    es-sdk-common es-sdk-video-utils es-sdk-sys es-sdk-video es-hae
    es-video-common es-mpp es-sdk-npu es-sdk-dsp es-sdk-audio
    es-sdk-audio-codec es-sdk-ak es-sdk-sample-npu-runtime
)

sudo chroot "$ROOTFS_DIR" /usr/bin/env LC_ALL=C.UTF-8 \
    APT_UBUNTU_PORTS_MIRROR="$APT_UBUNTU_PORTS_MIRROR" \
    /bin/bash -s -- "${packages[@]}" <<'CHROOT'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
# A prepared image should work offline. Check every requested package, including
# the target protoc, rather than trusting a marker left by a previous run.
if dpkg-query -W -f='${db:Status-Status}\n' "$@" 2>/dev/null |
    awk -v n="$#" '$1!="installed" {bad=1} END {exit (bad || NR!=n)}'; then
    echo "All target development packages are installed."
else
    APT_OPTS=(-o Acquire::ForceIPv4=true)
    if [ -n "${APT_UBUNTU_PORTS_MIRROR:-}" ]; then
      while IFS= read -r -d "" file; do
        sed -i \
          -e "s|http://ports.ubuntu.com/ubuntu-ports|${APT_UBUNTU_PORTS_MIRROR}|g" \
          -e "s|https://ports.ubuntu.com/ubuntu-ports|${APT_UBUNTU_PORTS_MIRROR}|g" \
          "$file"
      done < <(find /etc/apt -type f \( -name "*.list" -o -name "*.sources" \) -print0)
    fi
    while IFS= read -r -d "" file; do
      sed -i -e "s/^Suites: noble$/Suites: noble noble-updates/" "$file"
    done < <(find /etc/apt -type f -name "*.sources" -print0)
    apt-get "${APT_OPTS[@]}" update
    apt-get "${APT_OPTS[@]}" install -y "$@"
fi
apt-get check
protoc --version
cd /usr/include
ln -sfn riscv64-linux-gnu/bits bits
ln -sfn riscv64-linux-gnu/sys sys
ln -sfn riscv64-linux-gnu/gnu gnu
ln -sfn riscv64-linux-gnu/asm asm
# Do not copy /usr/lib/riscv64-linux-gnu into /usr/lib: it can fill the ext4 image.
# The cross build passes -B and -rpath-link to this multiarch directory instead.
CHROOT

echo "chroot dependencies installed in $ROOTFS_DIR"
