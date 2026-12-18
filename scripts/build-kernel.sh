#!/usr/bin/env bash
# Build the hammerhead 3.4 kernel from the shared ../linux tree
# (branch airgap-cam-wipe) using a tracked minimal defconfig
# (components/linux/configs/, produced by savedefconfig).
#
#   bash scripts/build-kernel.sh [--kernel 3.4] [--no-wipe|--wipe]
#                                [--config] [--out DIR] [--jobs N] [--clean]
#
# Config selection:
#   default / --wipe   components/linux/configs/3.4.config
#                      (bare release: power-off wipe, devtmpfs, LPASS/VENUS
#                       and QSEECOM stripped)
#   --no-wipe          components/linux/configs/3.4-dev.config
#                      (bare dev: no wipe, devtmpfs, LPASS/VENUS stripped,
#                       QSEECOM retained)
#   KERNEL_CONFIG=...  explicit override (e.g. the recovery-dev variant,
#                      components/linux/configs/3.4-recovery-dev.config)
#
# Env: KERNEL_TREE, KERNEL_OUT, KERNEL_CONFIG, JOBS, CROSS, CCACHE_DISABLE,
#      KERNEL_ALLOW_DIRTY.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"
source "$ROOT/scripts/kernel-common.sh"

usage() { awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"; }

KERNEL_KIND="${KERN_KERNEL:-3.4}"
WIPE="${KERN_WIPE:-1}"
CLEAN=0
CONFIG_ONLY=0
OUT="${KERNEL_OUT:-}"
JOBS=""
TREE_OVERRIDE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --no-wipe) WIPE=0 ;;
        --wipe) WIPE=1 ;;
        --clean) CLEAN=1 ;;
        --config) CONFIG_ONLY=1 ;;
        --out) shift; OUT="${1:-}" ;;
        --out=*) OUT="${1#*=}" ;;
        --jobs) shift; JOBS="${1:-}" ;;
        --jobs=*) JOBS="${1#*=}" ;;
        --tree) shift; TREE_OVERRIDE="${1:-}" ;;
        --tree=*) TREE_OVERRIDE="${1#*=}" ;;
        --kernel) shift; KERNEL_KIND="${1:-}" ;;
        --kernel=*) KERNEL_KIND="${1#*=}" ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-kernel: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

kernel_kind_normalize "$KERNEL_KIND" || exit 2
if [ "$KERNEL_KIND" != "3.4" ]; then
    echo "build-kernel: --kernel $KERNEL_KIND builds with scripts/build-kernel-modern.sh" >&2
    exit 2
fi
[ -n "$TREE_OVERRIDE" ] && export KERNEL_TREE="$TREE_OVERRIDE"
kernel_resolve_tree "3.4" || exit 1

OUT="${OUT:-$KERN_NEXUS_BUILD/ko}"
if [ -z "${KERNEL_CONFIG:-}" ]; then
    if [ "$WIPE" = "0" ]; then
        CFG="$ROOT/components/linux/configs/3.4-dev.config"
    else
        CFG="$ROOT/components/linux/configs/3.4.config"
    fi
else
    CFG="$KERNEL_CONFIG"
fi
[ -f "$CFG" ] || { echo "no kernel config at $CFG" >&2; exit 1; }

if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$OUT"
fi
mkdir -p "$OUT"

CROSS="${CROSS:-arm-linux-gnueabihf-}"
CCACHE_BIN=""
if [ "${CCACHE_DISABLE:-0}" != "1" ] && command -v ccache >/dev/null 2>&1; then
    CCACHE_BIN="ccache "
fi
JOBS="${JOBS:-$(nproc)}"
MAKE_ARGS=(-C "$KERNEL_TREE" O="$OUT" ARCH=arm CROSS_COMPILE="$CROSS"
           CC="${CC:-${CCACHE_BIN}${CROSS}gcc}"
           HOSTCC="${HOSTCC:-${CCACHE_BIN}gcc}")

cp -f "$CFG" "$OUT/.config"
echo "kernel(3.4): tree $KERNEL_TREE (branch $KERNEL_BRANCH)"
echo "kernel(3.4): config $CFG -> $OUT"
make "${MAKE_ARGS[@]}" olddefconfig >"$OUT.config.log" 2>&1 \
    || { tail -25 "$OUT.config.log"; exit 1; }

if [ "$CONFIG_ONLY" = "1" ]; then
    echo "kernel(3.4): config only -> $OUT/.config"
    exit 0
fi

make "${MAKE_ARGS[@]}" -j"$JOBS" all >"$OUT.build.log" 2>&1 \
    || { tail -30 "$OUT.build.log"; exit 1; }
[ -f "$OUT/arch/arm/boot/zImage-dtb" ] || {
    echo "missing $OUT/arch/arm/boot/zImage-dtb (see $OUT.build.log)" >&2
    exit 1
}
echo "kernel(3.4): $OUT/arch/arm/boot/zImage-dtb"
