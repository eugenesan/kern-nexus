#!/usr/bin/env bash
# Build the hammerhead 6.16 or 7.3 kernel from the shared ../linux tree
# (branch qcom-msm8974-<kind>.y-wipe) using the tracked full-config
# snapshot in components/linux/profiles/.
#
#   bash scripts/build-kernel-modern.sh [--kernel 6.16|7.3] [save-config]
#
# --kernel selects the kernel (or pass its branch name); default is
# ${KERN_KERNEL:-7.3} — 7.3 is the main working kernel.  The kernel
# tree is ${KERNEL_TREE:-../linux} and must be checked out at the
# selected branch (scripts/kernel-common.sh validates this); switch
# it with: git -C ../linux switch qcom-msm8974-<kind>.y-wipe
#
# Env, all optional:
#   KERNEL_TREE     shared kernel source tree (default: ../linux)
#   KERNEL_OUT      O= build directory
#                   (default: $KERN_NEXUS_BUILD/ko-<kind>;
#                    build-image-bare.sh sets its own ko-bare suffix dir)
#   KERNEL_CONFIG   config snapshot override (default:
#                   components/linux/profiles/msm8974-kern-<kind>.config)
#   CROSS, JOBS
#
# The snapshots are the tracked full .configs (7.3 imported from
# ../android-nexus, 6.16 carried over from the earlier kern-nexus
# snapshot — the android-nexus 6.16 copy lacks the wipe symbols).
# As a guard the builder forces the early-boot wipe symbols on top
# of the copy in the output dir (both kernels default them off in
# Kconfig, so a snapshot edit can never silently disarm the wipe):
#   CONFIG_QCOM_RAM_WIPE=y, CONFIG_QCOM_RAM_WIPE_ON_POWEROFF=y,
#   CONFIG_SYSCON_REBOOT_MODE=y
# Both dev and release bare images therefore carry the wipe, as
# before; dev images are still only ever `fastboot boot`ed.
#
# save-config copies the output dir's .config back over the snapshot.
#
# Produces $KERNEL_OUT/arch/arm/boot/zImage-dtb = zImage + appended
# hammerhead DTB, the same kernel section layout the 3.4 builder uses.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"
source "$ROOT/scripts/kernel-common.sh"

usage() { awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"; }

KERNEL_KIND="${KERN_KERNEL:-7.3}"
SAVE_CONFIG=0
while [ $# -gt 0 ]; do
    arg="$1"
    case "$arg" in
        --kernel) shift; KERNEL_KIND="${1:-}" ;;
        --kernel=*) KERNEL_KIND="${arg#*=}" ;;
        save-config) SAVE_CONFIG=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-kernel-modern: unknown argument '$arg'" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

kernel_kind_normalize "$KERNEL_KIND" || exit 2
if [ "$KERNEL_KIND" = "3.4" ]; then
    echo "build-kernel-modern: --kernel 3.4 builds with scripts/build-kernel.sh" >&2
    exit 2
fi
kernel_resolve_tree "$KERNEL_KIND" || exit 1

OUT="${KERNEL_OUT:-$KERN_NEXUS_BUILD/ko-$KERNEL_KIND}"
CFG="${KERNEL_CONFIG:-$ROOT/components/linux/profiles/msm8974-kern-$KERNEL_KIND.config}"
CROSS="${CROSS:-arm-linux-gnueabihf-}"
export ARCH=arm CROSS_COMPILE="$CROSS"
# The kernel Makefile assigns CC/HOSTCC itself (`CC = $(CROSS_COMPILE)gcc`),
# overriding environment variables; pass the compiler (optionally wrapped
# in ccache) on the make command line instead of exporting it.
CCACHE_BIN=""
if [ "${CCACHE_DISABLE:-0}" != "1" ] && command -v ccache >/dev/null 2>&1; then
    CCACHE_BIN="ccache "
fi
CC_CMD="${CC:-${CCACHE_BIN}${CROSS}gcc}"
HOSTCC_CMD="${HOSTCC:-${CCACHE_BIN}gcc}"
JOBS="${JOBS:-$(nproc)}"

if [ "$SAVE_CONFIG" = "1" ]; then
    [ -f "$OUT/.config" ] || { echo "no $OUT/.config to save" >&2; exit 1; }
    cp "$OUT/.config" "$CFG"
    echo "saved -> $CFG"
    exit 0
fi

[ -f "$CFG" ] || { echo "no kernel config snapshot at $CFG" >&2; exit 1; }
mkdir -p "$OUT"
echo "kernel($KERNEL_KIND): tree $KERNEL_TREE (branch $KERNEL_BRANCH)"
echo "kernel($KERNEL_KIND): config $CFG -> $OUT"
cp -f "$CFG" "$OUT/.config"

# Force the early-boot wipe symbols (see header): replace an existing
# =y/=m/... or "# CONFIG_X is not set" line, else append.
set_config_symbol() {
    local sym="$1" val="$2" f="$OUT/.config"
    if grep -qE "^(# )?${sym}(=| is not set)" "$f"; then
        sed -i -E "s~^#?[[:space:]]?${sym}(=.*| is not set)?\$~${sym}=${val}~" "$f"
    else
        echo "${sym}=${val}" >> "$f"
    fi
}
for setting in CONFIG_QCOM_RAM_WIPE=y CONFIG_QCOM_RAM_WIPE_ON_POWEROFF=y CONFIG_SYSCON_REBOOT_MODE=y; do
    set_config_symbol "${setting%%=*}" "${setting#*=}"
done

MAKE_ARGS=(-C "$KERNEL_TREE" O="$OUT" ARCH=arm CROSS_COMPILE="$CROSS"
            CC="$CC_CMD" HOSTCC="$HOSTCC_CMD")
make "${MAKE_ARGS[@]}" olddefconfig > "$OUT.config.log" 2>&1
make "${MAKE_ARGS[@]}" -j"$JOBS" zImage dtbs > "$OUT.build.log" 2>&1

ZIMAGE="$OUT/arch/arm/boot/zImage"
DTB="$OUT/arch/arm/boot/dts/qcom/qcom-msm8974-lge-nexus5-hammerhead.dtb"
[ -f "$ZIMAGE" ] || { echo "missing $ZIMAGE" >&2; exit 1; }
[ -f "$DTB" ] || { echo "missing $DTB" >&2; exit 1; }
cat "$ZIMAGE" "$DTB" > "$OUT/arch/arm/boot/zImage-dtb"

grep -q '^CONFIG_DEVTMPFS=y' "$OUT/.config" || {
    echo "!! $KERNEL_KIND kernel config lacks CONFIG_DEVTMPFS=y" >&2; exit 1; }
for sym in CONFIG_VIDEO_IMX179 CONFIG_VIDEO_DW9714 CONFIG_EEPROM_AT24 CONFIG_NFC_BCM2079X \
           CONFIG_QCOM_RAM_WIPE CONFIG_QCOM_RAM_WIPE_ON_POWEROFF CONFIG_SYSCON_REBOOT_MODE; do
    grep -q "^$sym=y" "$OUT/.config" || {
        echo "!! $KERNEL_KIND kernel config lacks $sym=y" >&2; exit 1; }
done
echo "kernel($KERNEL_KIND): $OUT/arch/arm/boot/zImage-dtb"
