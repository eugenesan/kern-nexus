#!/usr/bin/env bash
# Build the hammerhead 6.16 or 7.3 kernel from the shared ../linux tree
# (branch qcom-msm8974-<kind>.y-wipe) using its tracked minimal defconfig
# (components/linux/configs/<kind>.config, as produced by savedefconfig).
#
#   bash scripts/build-kernel-modern.sh [--kernel 6.16|7.3] [save-config]
#
# Env (optional):
#   KERNEL_TREE    shared kernel source tree (default: ../linux)
#   KERNEL_OUT     build directory (default: $KERN_NEXUS_BUILD/ko-<kind>)
#   KERNEL_CONFIG  defconfig path override
#   CROSS, JOBS, CCACHE_DISABLE, KERNEL_ALLOW_DIRTY
#
# save-config updates the tracked minimal defconfig from $KERNEL_OUT/.config
# via `make savedefconfig`.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"
source "$ROOT/scripts/kernel-common.sh"

usage() { awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"; }

KERNEL_KIND="${KERN_KERNEL:-7.3}"
SAVE_CONFIG=0
while [ $# -gt 0 ]; do
    case "$1" in
        --kernel) shift; KERNEL_KIND="${1:-}" ;;
        --kernel=*) KERNEL_KIND="${1#*=}" ;;
        save-config) SAVE_CONFIG=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-kernel-modern: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

kernel_kind_normalize "$KERNEL_KIND" || exit 2
if [ "$KERNEL_KIND" = "3.4" ]; then
    echo "build-kernel-modern: --kernel 3.4 uses scripts/build-kernel.sh" >&2
    exit 2
fi
kernel_resolve_tree "$KERNEL_KIND" || exit 1

OUT="${KERNEL_OUT:-$KERN_NEXUS_BUILD/ko-$KERNEL_KIND}"
CFG="${KERNEL_CONFIG:-$ROOT/components/linux/configs/$KERNEL_KIND.config}"
CROSS="${CROSS:-arm-linux-gnueabihf-}"
CCACHE_BIN=""
if [ "${CCACHE_DISABLE:-0}" != "1" ] && command -v ccache >/dev/null 2>&1; then
    CCACHE_BIN="ccache "
fi
JOBS="${JOBS:-$(nproc)}"
MAKE_ARGS=(-C "$KERNEL_TREE" O="$OUT" ARCH=arm CROSS_COMPILE="$CROSS"
           CC="${CC:-${CCACHE_BIN}${CROSS}gcc}"
           HOSTCC="${HOSTCC:-${CCACHE_BIN}gcc}")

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
make "${MAKE_ARGS[@]}" -j"$JOBS" zImage dtbs >"$OUT.build.log" 2>&1 \
    || { tail -30 "$OUT.build.log"; exit 1; }

ZIMAGE="$OUT/arch/arm/boot/zImage"
DTB="$OUT/arch/arm/boot/dts/qcom/qcom-msm8974-lge-nexus5-hammerhead.dtb"
[ -f "$ZIMAGE" ] || { echo "missing $ZIMAGE (see $OUT.build.log)" >&2; exit 1; }
[ -f "$DTB" ] || { echo "missing $DTB (see $OUT.build.log)" >&2; exit 1; }
cat "$ZIMAGE" "$DTB" > "$OUT/arch/arm/boot/zImage-dtb"
echo "kernel($KERNEL_KIND): $OUT/arch/arm/boot/zImage-dtb"
