#!/usr/bin/env bash
# Run inside the container. Only the Ubuntu SDK includes the RK3588 sysroot.
set -eo pipefail
WORKSPACE=${1:-/workspace}
MODEL=${2:-P550}
export WORKSPACE MODEL
cd "$WORKSPACE"
source scripts/sdk_common.sh
sdk_export_selection
mkdir -p "$WORKSPACE/logs"

# Vendor triples differ from the Ubuntu/Debian multiarch directory names.
check_target() {
    local name=$1 prefix=$2 sysroot=$3 multiarch=$4 qemu=$5 machine=$6
    local binary="$WORKSPACE/logs/${name,,}-hello"
    local lib="$sysroot/usr/lib/$multiarch"
    "$prefix-g++" --sysroot="$sysroot" -isystem "$sysroot/usr/include/$multiarch" \
        -B"$lib/" -L"$lib" -Wl,-rpath-link,"$lib" -x c++ - -o "$binary" <<'CPP'
#include <iostream>
int main(int argc, char **argv) {
    if (argc != 2) return 1;
    std::cout << argv[1] << " OK\n";
}
CPP
    file "$binary"
    "$prefix-readelf" -h "$binary" | grep "Machine:.*$machine"
    "$qemu" -L "$sysroot" "$binary" "$name"
}

case "$SDK_VERSION" in
    202606)
        "$WORKSPACE/rk3588-sdk/scripts/board-protoc.sh" --version
        check_target RK3588 aarch64-linux-gnu "$WORKSPACE/rk3588-sdk/sysroot" \
            aarch64-linux-gnu qemu-aarch64-static AArch64
        ;;
    20250730) ;; # Legacy P550 only.
    *) echo "Unsupported SDK: $SDK_VERSION" >&2; exit 2 ;;
esac

env_step() { "$WORKSPACE/scripts/riscv_env_setup.sh" "$WORKSPACE" "$MODEL" "$@"; }
cleanup() {
    if [[ ${KEEP_MOUNT:-0} != 1 ]]; then env_step cleanup; fi
}
trap cleanup EXIT
env_step setup
if [[ $SDK_VERSION == 202606 && ${SKIP_DEPS:-0} != 1 ]]; then env_step deps; fi
env_step exec 'set -e; audit=$(dpkg --audit); if [[ -n $audit ]]; then echo "$audit"; exit 1; fi; apt-get check'
source "$WORKSPACE/scripts/source_sdk_env.sh" "$MODEL"
check_target "$MODEL" riscv64-unknown-linux-gnu /opt/riscv/sysroot \
    riscv64-linux-gnu qemu-riscv64-static RISC-V
