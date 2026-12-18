#!/usr/bin/env bash
# Build the hammerhead mainline kernel from the mainline tree (default
# ../android-nexus/linux-7.3, branch hammerhead/7.3; falls back to
# ../android-nexus/linux, branch hammerhead/6.16) using the tracked
# full-config snapshot in components/linux/profiles/ (currently the 7.3
# config; the 6.16 snapshot is kept as hammerhead-mainline-6.16.config).
#
#   scripts/build-kernel-mainline.sh [save-config]
#
# Env, all optional:
#   KERNEL_MAINLINE_TREE  mainline kernel source tree
#                         (default: ../android-nexus/linux-7.3 if present,
#                          else ../android-nexus/linux)
#   KERNEL_OUT            O= build directory
#                         (default: $KERN_NEXUS_BUILD/ko-mainline;
#                          build-image-bare.sh sets its own ko-mainline-bare)
#   KERNEL_MAINLINE_CONFIG  config snapshot (default:
#                         components/linux/profiles/hammerhead-mainline.config)
#   CROSS, JOBS
#
# Produces $KERNEL_OUT/arch/arm/boot/zImage-dtb = zImage + appended
# hammerhead DTB, the same kernel section layout the other builders use.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

TREE="${KERNEL_MAINLINE_TREE:-}"
if [ -z "$TREE" ]; then
    for c in "$ROOT/../android-nexus/linux-7.3" "$ROOT/../android-nexus/linux" "$ROOT/linux-mainline" "$ROOT/linux"; do
        if [ -f "$c/Makefile" ] && grep -Eq '^VERSION = (6|7)$' "$c/Makefile"; then
            TREE="$c"
            break
        fi
    done
fi
[ -n "$TREE" ] || {
    echo "build-kernel-mainline: no mainline tree found; set KERNEL_MAINLINE_TREE" >&2
    exit 1; }
TREE="$(cd "$TREE" && pwd)"

OUT="${KERNEL_OUT:-$KERN_NEXUS_BUILD/ko-mainline}"
CFG="${KERNEL_MAINLINE_CONFIG:-$ROOT/components/linux/profiles/hammerhead-mainline.config}"
CROSS="${CROSS:-arm-linux-gnueabihf-}"
export ARCH=arm CROSS_COMPILE="$CROSS"
export CC="${CC:-ccache ${CROSS}gcc}"
export HOSTCC="${HOSTCC:-ccache gcc}"
JOBS="${JOBS:-$(nproc)}"

if [ "$1" = "save-config" ]; then
    [ -f "$OUT/.config" ] || { echo "no $OUT/.config to save" >&2; exit 1; }
    cp "$OUT/.config" "$CFG"
    echo "saved -> $CFG"
    exit 0
fi

[ -f "$CFG" ] || { echo "no mainline config snapshot at $CFG" >&2; exit 1; }
mkdir -p "$OUT"
echo "kernel(mainline): tree $TREE"
echo "kernel(mainline): config $CFG -> $OUT"
cp -f "$CFG" "$OUT/.config"
make -C "$TREE" O="$OUT" olddefconfig > "$OUT.config.log" 2>&1
make -C "$TREE" O="$OUT" -j"$JOBS" zImage dtbs > "$OUT.build.log" 2>&1

ZIMAGE="$OUT/arch/arm/boot/zImage"
DTB="$OUT/arch/arm/boot/dts/qcom/qcom-msm8974-lge-nexus5-hammerhead.dtb"
[ -f "$ZIMAGE" ] || { echo "missing $ZIMAGE" >&2; exit 1; }
[ -f "$DTB" ] || { echo "missing $DTB" >&2; exit 1; }
cat "$ZIMAGE" "$DTB" > "$OUT/arch/arm/boot/zImage-dtb"

grep -q '^CONFIG_DEVTMPFS=y' "$OUT/.config" || {
    echo "!! mainline kernel config lacks CONFIG_DEVTMPFS=y" >&2; exit 1; }
for sym in CONFIG_VIDEO_IMX179 CONFIG_VIDEO_DW9714 CONFIG_EEPROM_AT24 CONFIG_NFC_BCM2079X; do
    grep -q "^$sym=y" "$OUT/.config" || {
        echo "!! mainline kernel config lacks $sym=y" >&2; exit 1; }
done
echo "kernel(mainline): $OUT/arch/arm/boot/zImage-dtb"
