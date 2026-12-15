#!/usr/bin/env bash
# Run on the Linux host before Docker. Only extract trusted, pinned inputs.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() {
    echo "Usage: $0 [default|legacy|sources-202606|sources-202507] [--list]" >&2
    exit 2
}
(( $# <= 2 )) || usage
[[ -z "${2:-}" || $2 == --list ]] || usage
mode=${1:-default}
tool=riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz
arm=rk3588-gcc-10.3.tar.zst
board=eic7700-hifive-premier-p550
sdk=eswin-sdk-202606-ubuntu
files=("$tool" "$arm")
case "$mode" in
    default|sources-202606)
        files+=(rk3588-ubuntu22.04.tar.zst riscv-ubuntu24.04.tar.zst)
        if [[ $mode == default ]]; then files+=(p550-202606.tar.zst); fi ;;
    legacy|sources-202507)
        sdk=eswin-sdk-20250730
        board=P550
        if [[ $mode == legacy ]]; then files+=(p550-20250730.tar.zst); fi ;;
    *) usage ;;
esac
if [[ $mode == sources-* ]]; then files+=("$sdk-sources.tar.zst"); fi

if [[ ${2:-} == --list ]]; then printf '%s\n' "${files[@]}"; exit 0; fi
die() { echo "prepare: $*" >&2; exit 1; }
for cmd in git tar zstd sha256sum; do
    command -v "$cmd" >/dev/null || die "install $cmd on the host"
done
missing=0
for f in "${files[@]}"; do
    if [[ ! -s packages/$f ]]; then echo "Missing packages/$f" >&2; missing=1; fi
done
(( missing == 0 )) || die "see README.md for required packages"
(
    cd packages
    for f in "${files[@]}"; do
        hash=$(awk -v name="$f" '$2 == name {print $1}' SHA256SUMS)
        [[ $hash =~ ^[0-9a-f]{64}$ ]] || die "missing or duplicate SHA256: $f"
        printf '%s  %s\n' "$hash" "$f" | sha256sum --check -
    done
)

# Extract into a temporary directory, so a failed tar does not leave a partial
# sysroot. Never merge into an existing source tree or replace a writable image.
mkdir -p tmp
stage=$(mktemp -d "$PWD/tmp/cross-prepare.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
unpack() {
    local archive=$1 dest existing=0
    shift
    for dest in "$@"; do
        if [[ -e $dest || -L $dest ]]; then existing=$((existing + 1)); fi
    done
    if (( existing == $# )); then echo "Keep existing: $*"; return; fi
    (( existing == 0 )) || die "incomplete installation of $archive ($*). Check the existing paths."
    echo "Extract $archive"
    tar --zstd --no-same-owner -xf "packages/$archive" -C "$stage"
    for dest in "$@"; do
        [[ -e $stage/$dest ]] || die "$archive lacks $dest"
        mkdir -p "$(dirname "$dest")"
        mv -T -- "$stage/$dest" "$dest"
    done
}

if [[ -f docker/$tool ]]; then
    cmp -s "packages/$tool" "docker/$tool" || die "docker/$tool differs from the verified package"
else
    cp "packages/$tool" "$stage/$tool"
    mv "$stage/$tool" docker/
fi
gcc=rk3588-sdk/prebuilts/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu
unpack "$arm" "$gcc"
[[ -x $gcc/bin/aarch64-none-linux-gnu-g++ ]] || die "incomplete GCC at $gcc"

if [[ $sdk == eswin-sdk-202606-ubuntu ]]; then
    ./scripts/prepare_projects.sh
    unpack rk3588-ubuntu22.04.tar.zst rk3588-sdk/{sysroot,algorithm-thirdparty}
    riscv=proj/media-agent/third_party/algorithm/3rdparty/riscv/ubuntu24.04
    unpack riscv-ubuntu24.04.tar.zst "$riscv"
    [[ -x rk3588-sdk/sysroot/usr/bin/protoc && -f rk3588-sdk/sysroot/usr/lib/aarch64-linux-gnu/libprotobuf.so &&
       -f rk3588-sdk/algorithm-thirdparty/arm/ubuntu22.04/rk3588/rknpu2/Linux/aarch64/librknnrt.so &&
       -f $riscv/yaml-cpp/lib/libyaml-cpp.so ]] || die "incomplete target libraries, check README.md"
fi
out=$sdk/$board/output
case "$mode" in
    default) unpack p550-202606.tar.zst "$out/$board-ubuntu-24.04-preinstalled-server-riscv64-20260715-174215.img" ;;
    legacy) unpack p550-20250730.tar.zst "$out"/{root,boot}-P550-20260707-180927.ext4 ;;
    sources-*)
        unpack "$sdk-sources.tar.zst" "$sdk"/source/{linux,uboot,opensbi}-eswin
        for tree in "$sdk"/source/{linux,uboot,opensbi}-eswin; do
            [[ -f "$tree/Makefile" ]] || die "incomplete source tree: $tree"
        done
        ;;
esac
echo "Ready: $mode ($sdk). Continue with run.md."
