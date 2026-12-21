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

# Enforce the air-gap kernel-config banlist on the resolved config.
BANLIST="$ROOT/components/nexus5/kernel-configs/all.banlist"
[ -f "$BANLIST" ] || { echo "build-kernel: missing $BANLIST" >&2; exit 1; }
banned="$(awk -F= '/^CONFIG_[A-Za-z0-9_]+=[ym]$/ {print $1}' "$OUT/.config" \
    | grep -E -f <(grep -Ev '^[[:space:]]*(#|$)' "$BANLIST") || true)"
if [ -n "$banned" ]; then
    echo "build-kernel: forbidden kernel config symbol(s) enabled (all.banlist):" >&2
    while IFS= read -r sym; do
        [ -n "$sym" ] || continue
        grep -E "^${sym}=" "$OUT/.config" >&2 || true
    done <<< "$banned"
    exit 1
fi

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
