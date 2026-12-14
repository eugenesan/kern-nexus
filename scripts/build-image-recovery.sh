#!/usr/bin/env bash
# Build a kern-nexus recovery boot image (TWRP ramdisk + kern payload).
#
#   bash scripts/build-image-recovery.sh [--dev|--release] [--no-publish] [--clean]
#
#   --clean  remove only this variant's generated kernel output and
#            ramdisk/image outputs below artifacts/build, then rebuild
#            what this script builds.  Sibling artifacts are preserved.
#
#   --dev      dev standard image (adb on, default) -> artifacts/kern-nexus-recovery-dev.img
#              no-wipe kernel ($KERN_NEXUS_BUILD/ko-dev), so reboot-heavy
#              test loops cannot take the wipe power-off path
#   --release  NOT SUPPORTED: the recovery variant is dev-only (TWRP UI +
#              Android userdata can never be part of a release signer;
#              use the bare release image).  Kept as an explicit error.
#   --devmode  kern-by-default dev image -> $KERN_NEXUS_BUILD/boot-kern-recovery-devmode.img
#              (not published; TWRP on volume-up, /data/kern over adb; no-wipe kernel)
#   --no-publish  build only into $KERN_NEXUS_BUILD, skip artifacts/
#   -h|--help  this usage
#
# Env: SKIP_KERNEL=1 skips the kernel build (the image script builds the
# variant kernel itself when it is missing or its wipe config does not
# match the variant); KERNEL_IMG/KERNEL_CFG override the kernel paths
# (wipe config is still verified).  KERN_BIN overrides the kern binary.
#
# Standard mode publishes the fresh image to artifacts/, overwriting
# the previous file (see scripts/publish-lib.sh).
# Legacy compat: positional [standard|dev] still accepted (dev = the
# devmode image), KERN_SEAL overrides the variant seal default, and
# KERN_PUBLISH_IMAGES=0 is equivalent to --no-publish.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

usage() { awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"; }
MODE=standard
VARIANT=dev
PUBLISH=1
CLEAN=0
[ "${KERN_PUBLISH_IMAGES:-1}" = "0" ] && PUBLISH=0
for arg in "$@"; do
    case "$arg" in
        --dev) VARIANT=dev ;;
        --release)
            echo "build-image-recovery: the recovery variant is dev-only;" >&2
            echo "  a release signer is the bare variant (scripts/build-image-bare.sh --release)" >&2
            exit 2 ;;
        --devmode) MODE=dev ;;
        --clean) CLEAN=1 ;;
        --no-publish) PUBLISH=0 ;;
        standard) MODE=standard ;;
        dev) MODE=dev ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-image-recovery: unknown argument '$arg'" >&2; usage >&2; exit 2 ;;
    esac
done
# Kernel per variant: release = wipe-enabled shipped kernel (ko/),
# dev = no-wipe kernel (ko-dev/).  Build it here when missing or when
# its wipe config does not match the variant, and verify either way --
# a dev image must never silently ship the wipe-enabled kernel.
if [ "$VARIANT" = "dev" ]; then
    KERNEL_OUT_VARIANT="${KERNEL_OUT_DEV:-$KERN_NEXUS_BUILD/ko-dev}"
    WIPE_ARG="--no-wipe"
else
    KERNEL_OUT_VARIANT="${KERNEL_OUT:-$KERN_NEXUS_BUILD/ko}"
    WIPE_ARG="--wipe"
fi
KERNEL_IMG_SET="${KERNEL_IMG:+1}"
KERNEL_IMG="${KERNEL_IMG:-$KERNEL_OUT_VARIANT/arch/arm/boot/zImage-dtb}"
KERNEL_CFG="${KERNEL_CFG:-$KERNEL_OUT_VARIANT/.config}"
if [ "$CLEAN" = "1" ]; then
    if [ "${SKIP_KERNEL:-0}" = "1" ] || [ -n "$KERNEL_IMG_SET" ]; then
        echo "build-image-recovery: --clean conflicts with SKIP_KERNEL/KERNEL_IMG (unsetting both)" >&2
        SKIP_KERNEL=0
        KERNEL_IMG_SET=""
        KERNEL_IMG="$KERNEL_OUT_VARIANT/arch/arm/boot/zImage-dtb"
        KERNEL_CFG="$KERNEL_OUT_VARIANT/.config"
    fi
    kern_clean_target "$KERNEL_OUT_VARIANT"
    if [ "$MODE" = "standard" ]; then
        kern_clean_target "$KERN_NEXUS_BUILD/ramdisk-kern-bundled"             "$KERN_NEXUS_BUILD/boot-kern-recovery-dev.img"
    else
        kern_clean_target "$KERN_NEXUS_BUILD/ramdisk-kern"             "$KERN_NEXUS_BUILD/boot-kern-recovery-devmode.img"
    fi
fi
wipe_matches_variant() {
    [ -f "$1" ] || return 1
    if [ "$VARIANT" = "dev" ]; then
        ! grep -q '^CONFIG_MEMORY_WIPE=' "$1" &&
        ! grep -q '^CONFIG_MEMORY_WIPE_ON_POWEROFF=' "$1"
    else
        grep -q '^CONFIG_MEMORY_WIPE=y' "$1" &&
        grep -q '^CONFIG_MEMORY_WIPE_ON_POWEROFF=y' "$1"
    fi
}
if [ "${SKIP_KERNEL:-0}" != "1" ] && [ -z "$KERNEL_IMG_SET" ]; then
    if [ ! -f "$KERNEL_IMG" ] || ! wipe_matches_variant "$KERNEL_CFG"; then
        echo "kernel: building $VARIANT kernel ($WIPE_ARG) in $KERNEL_OUT_VARIANT"
        KERNEL_OUT="$KERNEL_OUT_VARIANT" bash scripts/build-kernel.sh "$WIPE_ARG"
    fi
fi
[ -f "$KERNEL_IMG" ] || { echo "no kernel at $KERNEL_IMG (unset SKIP_KERNEL/KERNEL_IMG, or run scripts/build-kernel.sh $WIPE_ARG)" >&2; exit 1; }
wipe_matches_variant "$KERNEL_CFG" || {
    echo "!! $VARIANT recovery kernel does not match the variant's wipe config ($KERNEL_CFG)" >&2
    echo "   dev images require the no-wipe kernel; release requires wipe enabled." >&2
    echo "   Rebuild with: KERNEL_OUT=$KERNEL_OUT_VARIANT bash scripts/build-kernel.sh $WIPE_ARG" >&2
    exit 1; }
echo "kernel: $VARIANT wipe config verified ($KERNEL_CFG)"
KERN_BIN="${KERN_BIN:-$KERN_NEXUS_BUILD/kern-nexus}"
[ -x "$KERN_BIN" ] || { echo "no kern binary: run scripts/build-kern.sh" >&2; exit 1; }
CAMD_BIN="${CAMD_BIN:-$KERN_NEXUS_BUILD/camd}"
if [ ! -x "$CAMD_BIN" ]; then
  bash scripts/build-camd.sh
fi
export CAMD_BIN

export KERN_RELEASE=1
# Dev-only variant: unsealed by default (KERN_SEAL env still honored for
# stub experimentation, but the published name stays recovery-dev).
if [ -z "${KERN_SEAL:-}" ]; then KERN_SEAL=0; fi
export KERN_SEAL
export KERN_BIN

case "$MODE" in
  standard)
    name=recovery-dev
    KERNEL_IMG="$KERNEL_IMG" OUT="$KERN_NEXUS_BUILD/ramdisk-kern-bundled" \
      bash components/init-stub/build-recovery-ramdisk.sh --standard --bundle --force
    RAMDISK="$KERN_NEXUS_BUILD/ramdisk-kern-bundled"
    OUT="$KERN_NEXUS_BUILD/boot-kern-${name}.img"
    ;;
  dev)
    name=recovery-devmode
    KERNEL_IMG="$KERNEL_IMG" OUT="$KERN_NEXUS_BUILD/ramdisk-kern" \
      bash components/init-stub/build-recovery-ramdisk.sh --force
    RAMDISK="$KERN_NEXUS_BUILD/ramdisk-kern"
    OUT="$KERN_NEXUS_BUILD/boot-kern-${name}.img"
    ;;
  *)
    echo "usage: $0 [standard|dev]" >&2
    exit 2
    ;;
esac

RAMDISK="$RAMDISK" bash scripts/make-boot-image.sh \
    "$ROOT/artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img" \
    "$KERNEL_IMG" "$OUT"

if [ "$MODE" = "standard" ]; then
    python3 scripts/check-airgap.py \
        --config "$KERNEL_CFG" \
        --ramdisk "$RAMDISK"
fi
bash scripts/security-check.sh "$OUT"
echo "image: $OUT"

if [ "$MODE" = "standard" ] && [ "$PUBLISH" = "1" ]; then
    source "$ROOT/scripts/publish-lib.sh"
    publish_image "recovery-$VARIANT" "$OUT"
fi
