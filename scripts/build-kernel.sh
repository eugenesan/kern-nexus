#!/usr/bin/env bash
# Build a hammerhead kernel (3.4, 6.16 or 7.3) from the shared ../linux
# tree using its tracked minimal defconfig
# (components/nexus5/kernel-configs/, as produced by savedefconfig).
#
#   bash scripts/build-kernel.sh [--kernel 3.4|6.16|7.3] [--no-wipe|--wipe]
#                                [--config] [--save-config] [--clean]
#                                [--out DIR] [--jobs N]
#
# --kernel selects the kernel (or its branch name); default 7.3.
# --no-wipe selects the 3.4 dev config (no power-off wipe) and is only
# valid for 3.4; 6.16/7.3 always carry the early-boot wipe.
# Config selection (override with KERNEL_CONFIG):
#   7.3           components/nexus5/kernel-configs/7.3.config
#   6.16          components/nexus5/kernel-configs/6.16.config
#   3.4 --wipe    components/nexus5/kernel-configs/3.4.config
#   3.4 --no-wipe components/nexus5/kernel-configs/3.4-dev.config
# --save-config refreshes the selected tracked defconfig from
# $KERNEL_OUT/.config via `make savedefconfig` (kernel must be built/
# configured first).
# Env: KERNEL_TREE, KERNEL_OUT, KERNEL_CONFIG, JOBS, CROSS,
#      CCACHE_DISABLE, KERNEL_ALLOW_DIRTY.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

# --- kernel selection (folded from the former scripts/kernel-common.sh) ---
# Kernels are named by version (3.4|6.16|7.3) or branch name.  The single
# source tree is the shared checkout at ../linux (override: KERNEL_TREE);
# it must be a git worktree at exactly the selected branch tip with no
# tracked modifications (KERNEL_ALLOW_DIRTY=1 overrides).
kernel_kind_normalize() {
    case "${1:-}" in
        3.4|airgap-cam-wipe)
            KERNEL_KIND="3.4"
            KERNEL_BRANCH="airgap-cam-wipe"
            ;;
        6.16|qcom-msm8974-6.16.y-wipe)
            KERNEL_KIND="6.16"
            KERNEL_BRANCH="qcom-msm8974-6.16.y-wipe"
            ;;
        7.3|qcom-msm8974-7.3.y-wipe)
            KERNEL_KIND="7.3"
            KERNEL_BRANCH="qcom-msm8974-7.3.y-wipe"
            ;;
        *)
            echo "kernel: unknown kernel '${1:-}' (want 3.4, 6.16 or 7.3, or their branch names)" >&2
            return 2
            ;;
    esac
}

kernel_resolve_tree() {
    local kind="${1:-}"
    kernel_kind_normalize "$kind" || return 2

    KERNEL_TREE="${KERNEL_TREE:-$ROOT/../linux}"
    [ -f "$KERNEL_TREE/Makefile" ] || {
        echo "kernel: no kernel tree at $KERNEL_TREE (set KERNEL_TREE to the shared ../linux checkout)" >&2
        return 1
    }
    KERNEL_TREE="$(realpath -m -- "$KERNEL_TREE")"

    local top expected actual
    top="$(git -C "$KERNEL_TREE" rev-parse --show-toplevel 2>/dev/null)" || {
        echo "kernel: $KERNEL_TREE is not a git worktree" >&2
        return 1
    }
    KERNEL_TREE="$(realpath -m -- "$top")"

    expected="$(git -C "$KERNEL_TREE" rev-parse --verify "refs/heads/$KERNEL_BRANCH^{commit}" 2>/dev/null)" || {
        echo "kernel: branch $KERNEL_BRANCH not found in $KERNEL_TREE" >&2
        return 1
    }
    actual="$(git -C "$KERNEL_TREE" rev-parse HEAD^{commit})"
    if [ "$actual" != "$expected" ]; then
        echo "kernel: $KERNEL_TREE is not at $KERNEL_BRANCH tip" >&2
        echo "  wanted $KERNEL_BRANCH ($expected)" >&2
        echo "  found  HEAD ($actual)" >&2
        echo "  fix: git -C $KERNEL_TREE switch $KERNEL_BRANCH" >&2
        echo "       (or point KERNEL_TREE at a worktree on that branch)" >&2
        return 1
    fi

    if [ "${KERNEL_ALLOW_DIRTY:-0}" != "1" ] &&
       [ -n "$(git -C "$KERNEL_TREE" status --porcelain --untracked-files=no)" ]; then
        echo "kernel: $KERNEL_TREE has tracked modifications; commit/stash or set KERNEL_ALLOW_DIRTY=1" >&2
        git -C "$KERNEL_TREE" status --short
        return 1
    fi

    export KERNEL_TREE KERNEL_KIND KERNEL_BRANCH
}

# Helper for callers that only need kind normalization:
#   build-kernel.sh --normalize-kind <kind|branch>  ->  "<kind> <branch>"
if [ "${1:-}" = "--normalize-kind" ]; then
    kernel_kind_normalize "${2:-}" || exit 2
    echo "$KERNEL_KIND $KERNEL_BRANCH"
    exit 0
fi

usage() { awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"; }

KERNEL_KIND="${KERN_KERNEL:-7.3}"
WIPE="${KERN_WIPE:-1}"
CLEAN=0
CONFIG_ONLY=0
SAVE_CONFIG=0
OUT="${KERNEL_OUT:-}"
JOBS=""
while [ $# -gt 0 ]; do
    case "$1" in
        --no-wipe) WIPE=0 ;;
        --wipe) WIPE=1 ;;
        --clean) CLEAN=1 ;;
        --config) CONFIG_ONLY=1 ;;
        --save-config) SAVE_CONFIG=1 ;;
        --out) shift; OUT="${1:-}" ;;
        --out=*) OUT="${1#*=}" ;;
        --jobs) shift; JOBS="${1:-}" ;;
        --jobs=*) JOBS="${1#*=}" ;;
        --tree) shift; export KERNEL_TREE="${1:-}" ;;
        --tree=*) export KERNEL_TREE="${1#*=}" ;;
        --kernel) shift; KERNEL_KIND="${1:-}" ;;
        --kernel=*) KERNEL_KIND="${1#*=}" ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-kernel: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

kernel_kind_normalize "$KERNEL_KIND" || exit 2
if [ "$KERNEL_KIND" != "3.4" ] && [ "$WIPE" = "0" ]; then
    echo "build-kernel: --no-wipe is 3.4-only (6.16/7.3 always carry the wipe)" >&2
    exit 2
fi
kernel_resolve_tree "$KERNEL_KIND" || exit 1

OUT="${OUT:-$KERN_NEXUS_BUILD/ko-$KERNEL_KIND}"
if [ "$KERNEL_KIND" = "3.4" ] && [ "$WIPE" = "0" ]; then
    OUT="${KERNEL_OUT:-$KERN_NEXUS_BUILD/ko}"
fi
if [ -n "${KERNEL_CONFIG:-}" ]; then
    CFG="$KERNEL_CONFIG"
elif [ "$KERNEL_KIND" = "3.4" ]; then
    if [ "$WIPE" = "0" ]; then CFG="$ROOT/components/nexus5/kernel-configs/3.4-dev.config"
    else CFG="$ROOT/components/nexus5/kernel-configs/3.4.config"; fi
else
    CFG="$ROOT/components/nexus5/kernel-configs/$KERNEL_KIND.config"
fi

CROSS="${CROSS:-arm-linux-gnueabihf-}"
CCACHE_BIN=""
if [ "${CCACHE_DISABLE:-0}" != "1" ] && command -v ccache >/dev/null 2>&1; then
    CCACHE_BIN="ccache "
fi
JOBS="${JOBS:-$(nproc)}"
# Kernel Makefile assigns CC/HOSTCC itself, overriding env; pass explicitly.
MAKE_ARGS=(-C "$KERNEL_TREE" O="$OUT" ARCH=arm CROSS_COMPILE="$CROSS"
           CC="${CC:-${CCACHE_BIN}${CROSS}gcc}"
           HOSTCC="${HOSTCC:-${CCACHE_BIN}gcc}")

if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$OUT"
fi
mkdir -p "$OUT"

if [ "$SAVE_CONFIG" = "1" ]; then
    [ -f "$OUT/.config" ] || { echo "no $OUT/.config to save" >&2; exit 1; }
    make "${MAKE_ARGS[@]}" savedefconfig >"$OUT.savedefconfig.log" 2>&1
    cp -f "$OUT/defconfig" "$CFG"
    echo "saved minimal defconfig -> $CFG"
    exit 0
fi

[ -f "$CFG" ] || { echo "no kernel config at $CFG" >&2; exit 1; }
cp -f "$CFG" "$OUT/.config"
echo "kernel($KERNEL_KIND): tree $KERNEL_TREE (branch $KERNEL_BRANCH)"
echo "kernel($KERNEL_KIND): config $CFG -> $OUT"
make "${MAKE_ARGS[@]}" olddefconfig >"$OUT.config.log" 2>&1 \
    || { tail -25 "$OUT.config.log"; exit 1; }
if [ "$CONFIG_ONLY" = "1" ]; then
    echo "kernel($KERNEL_KIND): config only -> $OUT/.config"
    exit 0
fi

if [ "$KERNEL_KIND" = "3.4" ]; then
    make "${MAKE_ARGS[@]}" -j"$JOBS" all >"$OUT.build.log" 2>&1 \
        || { tail -30 "$OUT.build.log"; exit 1; }
else
    make "${MAKE_ARGS[@]}" -j"$JOBS" zImage dtbs >"$OUT.build.log" 2>&1 \
        || { tail -30 "$OUT.build.log"; exit 1; }
    ZIMAGE="$OUT/arch/arm/boot/zImage"
    DTB="$OUT/arch/arm/boot/dts/qcom/qcom-msm8974-lge-nexus5-hammerhead.dtb"
    [ -f "$ZIMAGE" ] || { echo "missing $ZIMAGE (see $OUT.build.log)" >&2; exit 1; }
    [ -f "$DTB" ] || { echo "missing $DTB (see $OUT.build.log)" >&2; exit 1; }
    cat "$ZIMAGE" "$DTB" > "$OUT/arch/arm/boot/zImage-dtb"
fi
[ -f "$OUT/arch/arm/boot/zImage-dtb" ] || {
    echo "missing $OUT/arch/arm/boot/zImage-dtb (see $OUT.build.log)" >&2
    exit 1
}
echo "kernel($KERNEL_KIND): $OUT/arch/arm/boot/zImage-dtb"
