#!/usr/bin/env bash
# Run inside the build container. Use KEEP_MOUNT=1 for further interactive work.
set -eo pipefail
WORKSPACE=${1:-/workspace}
MODEL=${2:-P550}
export WORKSPACE MODEL
cd "$WORKSPACE"
source scripts/sdk_common.sh
sdk_export_selection
jobs=${JOBS:-8}

env_step() { "$WORKSPACE/scripts/riscv_env_setup.sh" "$WORKSPACE" "$MODEL" "$@"; }
cleanup() {
    if [[ ${KEEP_MOUNT:-0} != 1 ]]; then env_step cleanup; fi
}
trap cleanup EXIT
env_step setup
env_step status
if [[ $SDK_VERSION == 202606 && ${SKIP_DEPS:-0} != 1 ]]; then env_step deps; fi
env_step exec 'set -e; audit=$(dpkg --audit); if [[ -n $audit ]]; then echo "$audit"; exit 1; fi; apt-get check'
source "$WORKSPACE/scripts/source_sdk_env.sh" "$MODEL"

case "$SDK_VERSION" in
    202606)
        cd "$WORKSPACE/proj/media-agent"
        ./scripts/build.sh --target riscv64 --jobs "$jobs" --install
        binary=build-riscv64/install/media_agent
        ;;
    20250730)
        # This legacy rootfs is Debian, not the Ubuntu 24.04 media-agent target.
        mkdir -p "$WORKSPACE/logs"
        binary="$WORKSPACE/logs/p550-hello"
        printf '%s\n' '#include <stdio.h>' 'int main(void) { puts("P550 OK"); return 0; }' |
            riscv64-unknown-linux-gnu-gcc --sysroot=/opt/riscv/sysroot \
                -isystem /opt/riscv/sysroot/usr/include/riscv64-linux-gnu \
                -B/opt/riscv/sysroot/usr/lib/riscv64-linux-gnu/ \
                -L/opt/riscv/sysroot/usr/lib/riscv64-linux-gnu -x c - -o "$binary"
        qemu-riscv64-static -L /opt/riscv/sysroot "$binary"
        ;;
    *) echo "Unsupported SDK: $SDK_VERSION" >&2; exit 2 ;;
esac
test -x "$binary"
file "$binary"
riscv64-unknown-linux-gnu-readelf -h "$binary" | grep 'Machine:.*RISC-V'
