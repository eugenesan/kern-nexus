#!/usr/bin/env bash
# Build a kern-nexus recovery boot image (TWRP ramdisk + kern payload).
#
#   bash scripts/build-image-recovery.sh [--dev|--release] [--no-publish]
#
#   --release  sealed standard image (default) -> artifacts/kern-nexus-recovery-release.img
#   --dev      dev standard image (adb on)     -> artifacts/kern-nexus-recovery-dev.img
#   --devmode  kern-by-default dev image -> $KERN_NEXUS_BUILD/boot-kern-recovery-devmode.img
#              (not published; TWRP on volume-up, /data/kern over adb)
#   --no-publish  build only into $KERN_NEXUS_BUILD, skip artifacts/
#   -h|--help  this usage
#
# Standard mode publishes the fresh image to artifacts/ (the previous
# file rotates to artifacts/<build stamp>/; see scripts/publish-lib.sh).
# Legacy compat: positional [standard|dev] still accepted (dev = the
# devmode image), KERN_SEAL overrides the variant seal default, and
# KERN_PUBLISH_IMAGES=0 is equivalent to --no-publish.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; }
MODE=standard
VARIANT=release
PUBLISH=1
[ "${KERN_PUBLISH_IMAGES:-1}" = "0" ] && PUBLISH=0
for arg in "$@"; do
    case "$arg" in
        --dev) VARIANT=dev ;;
        --release) VARIANT=release ;;
        --devmode) MODE=dev ;;
        --no-publish) PUBLISH=0 ;;
        standard) MODE=standard ;;
        dev) MODE=dev ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-image-recovery: unknown argument '$arg'" >&2; usage >&2; exit 2 ;;
    esac
done
KERNEL_IMG="${KERNEL_IMG:-$KERN_NEXUS_BUILD/ko/arch/arm/boot/zImage-dtb}"
KERN_BIN="${KERN_BIN:-$KERN_NEXUS_BUILD/kern-nexus}"
[ -f "$KERNEL_IMG" ] || { echo "no kernel: run scripts/build-kernel.sh" >&2; exit 1; }
[ -x "$KERN_BIN" ] || { echo "no kern binary: run scripts/build-kern.sh" >&2; exit 1; }
CAMD_BIN="${CAMD_BIN:-$KERN_NEXUS_BUILD/camd}"
if [ ! -x "$CAMD_BIN" ]; then
  bash scripts/build-camd.sh
fi
export CAMD_BIN

export KERN_RELEASE=1
if [ -z "${KERN_SEAL:-}" ]; then
    if [ "$VARIANT" = "dev" ]; then KERN_SEAL=0; else KERN_SEAL=1; fi
fi
export KERN_SEAL
export KERN_BIN

case "$MODE" in
  standard)
    name=recovery
    [ "$KERN_SEAL" = "1" ] && name=recovery-release || name=recovery-dev
    OUT="$KERN_NEXUS_BUILD/ramdisk-kern-bundled" \
      bash components/init-stub/build-stub-ramdisk.sh --standard --bundle --force
    RAMDISK="$KERN_NEXUS_BUILD/ramdisk-kern-bundled"
    OUT="$KERN_NEXUS_BUILD/boot-kern-${name}.img"
    ;;
  dev)
    name=recovery-devmode
    OUT="$KERN_NEXUS_BUILD/ramdisk-kern" \
      bash components/init-stub/build-stub-ramdisk.sh --force
    RAMDISK="$KERN_NEXUS_BUILD/ramdisk-kern"
    OUT="$KERN_NEXUS_BUILD/boot-kern-${name}.img"
    ;;
  *)
    echo "usage: $0 [standard|dev]" >&2
    exit 2
    ;;
esac

RAMDISK="$RAMDISK" bash components/init-stub/make-boot-image.sh \
    "$ROOT/artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img" \
    "$KERNEL_IMG" "$OUT"

if [ "$MODE" = "standard" ]; then
    python3 scripts/check-airgap.py \
        --config "${KERNEL_CFG:-$KERN_NEXUS_BUILD/ko/.config}" \
        --ramdisk "$RAMDISK"
fi
bash scripts/security-check.sh "$OUT"
echo "image: $OUT"

if [ "$MODE" = "standard" ] && [ "$PUBLISH" = "1" ]; then
    source "$ROOT/scripts/publish-lib.sh"
    publish_image "recovery-$VARIANT" "$OUT"
fi
