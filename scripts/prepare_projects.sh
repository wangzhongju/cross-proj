#!/usr/bin/env bash
# Only fetch the Git sources used by the two builds. Do not recursively pull
# model and training repositories or rely on the current tip of a branch.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
media=proj/media-agent
media_rev=6ad72183b53f921471d2e171bc7014c3f6d73c43
algorithm_rev=5f461dc563eb5c54d3ec2711eb591cc6f87079d2
patch=$root/scripts/patches/media-agent.patch

case "$(git remote get-url origin 2>/dev/null || true)" in
    git@github.com:*|ssh://git@github.com/*) base=git@github.com:wangzhongju ;;
    *) base=https://github.com/wangzhongju ;;
esac
base=${CROSS_GIT_BASE:-$base}

die() { printf 'prepare: %s\n' "$*" >&2; exit 1; }
checkout() {
    local name=$1 dir=$2 rev=$3 original=${4:-} current temp
    if [[ ! -e "$dir/.git" ]]; then
        [[ ! -e "$dir" || ( -d "$dir" && -z "$(ls -A "$dir")" ) ]] ||
            die "non-empty directory without Git metadata: $dir"
        mkdir -p "$(dirname "$dir")"
        temp=$(mktemp -d "$dir.fetch.XXXXXX")
        git -C "$temp" init -q
        git -C "$temp" remote add origin "$base/$name.git"
        if ! git -C "$temp" fetch -q --depth=1 --no-tags origin "$rev"; then
            rm -rf -- "$temp"
            die "cannot fetch $name@$rev. Check GitHub access or CROSS_GIT_BASE (README.md)."
        fi
        git -C "$temp" checkout -q --detach "$rev"
        # Git creates an empty directory for an uninitialized gitlink.
        if [[ -d "$dir" ]]; then rmdir "$dir"; fi
        mv -T "$temp" "$dir"
    fi
    current=$(git -C "$dir" rev-parse HEAD)
    if [[ "$current" != "$rev" ]]; then
        # Only upgrade a clean checkout of the old algorithm submodule.
        [[ "$current" == "$original" && -z "$(git -C "$dir" status --porcelain)" ]] ||
            die "$dir is at $current, expected $rev. Preserve local work and retry in a clean checkout."
        git -C "$dir" cat-file -e "$rev^{commit}" 2>/dev/null ||
            git -C "$dir" fetch --depth=1 --no-tags "$base/$name.git" "$rev"
        git -C "$dir" checkout -q --detach "$rev"
    fi
    echo "$dir @ $rev"
}

checkout media-agent "$media" "$media_rev"
checkout protocol "$media/third_party/protocol" "$(git -C "$media" rev-parse HEAD:third_party/protocol)"
checkout algorithm "$media/third_party/algorithm" "$algorithm_rev" "$(git -C "$media" rev-parse HEAD:third_party/algorithm)"
# Keep unpacked libraries and local build products out of algorithm commits.
(
    cd "$media/third_party/algorithm"
    exclude=$(git rev-parse --git-path info/exclude)
    mkdir -p "$(dirname "$exclude")"
    for entry in /3rdparty/riscv/ubuntu24.04/ /build-aarch64/; do
        grep -Fqx "$entry" "$exclude" 2>/dev/null || printf '\n%s\n' "$entry" >> "$exclude"
    done
)
if git -C "$media" apply --reverse --check "$patch" 2>/dev/null; then
    echo "media-agent SDK patch already applied"
else
    git -C "$media" apply --check "$patch" || die "media-agent patch conflicts with local changes"
    git -C "$media" apply "$patch"
fi
