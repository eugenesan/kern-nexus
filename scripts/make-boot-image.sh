#!/bin/bash
# make-boot-image.sh -- pack the stub boot image: the kernel plus the
# stub ramdisk, in the format the stock bootloader expects.
#
# This is the image the runtime design boots: the device starts TWRP
# (so the mounts, the USB gadget and adb come up as they always did),
# but the `recovery` service is our init stub, which hands the display
# and the touch screen to the firmware.
#
# The header (the load addresses, the page size, the command line) is
# NOT invented here: it is taken from an existing, working boot image
# with bootimg.py unpack.  The stock bootloader loads the kernel and
# the ramdisk at exactly the addresses in the header, so getting them
# wrong produces a device that boots to nothing at all, with no error
# message.  That is why the template is a real image and not a set of
# constants.
#
# Usage:
#   ./make-boot-image.sh [TEMPLATE.img] [KERNEL] [OUT.img]
#
# RAMDISK=path selects a different ramdisk, for example the one built
# with build-recovery-ramdisk.sh --bundle (/tmp/kern-nexus/artifacts/build/ramdisk-kern-bundled).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
source "$ROOT/scripts/env.sh"
TEMPLATE=${1:-$ROOT/artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img}
# The kernel the shipped boot-stub.img pairs with.  It is NOT the same
# one the current kernel build produces: this is the kernel that was
# flashed and verified with the stub, so it is kept next to the image
# rather than rebuilt.
KERNEL=${2:-$KERN_NEXUS_BUILD/ko/arch/arm/boot/zImage-dtb}
OUT=${3:-$KERN_NEXUS_BUILD/boot-kern.img}
RAMDISK=${RAMDISK:-$KERN_NEXUS_BUILD/ramdisk-kern}
EXTRA_CMDLINE=${EXTRA_CMDLINE:-}
BOOT_CMDLINE=${BOOT_CMDLINE:-}
WORK=${WORK:-$KERN_NEXUS_BUILD/kern-boot}

[ -f "$TEMPLATE" ] || { echo "no template boot image at $TEMPLATE" >&2; exit 1; }
# Pin the template: only its header fields (addresses, page size,
# cmdline, id) survive into our images, but they are load-bearing, and
# the recovery ramdisk is derived from this image.  Refuse a different
# file silently substituting different values.
TEMPLATE_SHA256="2155608b80db716de9722a607de61c2acf192c23d5e5092f42134da8af2f8a46"
if [ "${SKIP_TEMPLATE_CHECK:-0}" != "1" ]; then
    actual=$(sha256sum "$TEMPLATE" | cut -d' ' -f1)
    [ "$actual" = "$TEMPLATE_SHA256" ] || {
        echo "!! template $TEMPLATE sha256 $actual != pinned $TEMPLATE_SHA256" >&2
        echo "   (SKIP_TEMPLATE_CHECK=1 to override deliberately)" >&2; exit 1; }
fi
[ -f "$KERNEL" ]    || { echo "no kernel at $KERNEL" >&2; exit 1; }
[ -f "$RAMDISK" ]   || { echo "no stub ramdisk at $RAMDISK (run build-recovery-ramdisk.sh)" >&2; exit 1; }

rm -rf "$WORK"; mkdir -p "$WORK"
python3 "$HERE/bootimg.py" unpack "$TEMPLATE" "$WORK" >/dev/null
cp "$KERNEL" "$WORK/kernel"
PACK_ARGS=()
[ -n "$BOOT_CMDLINE" ] && PACK_ARGS+=(--cmdline "$BOOT_CMDLINE")
[ -n "$EXTRA_CMDLINE" ] && PACK_ARGS+=(--extra-cmdline "$EXTRA_CMDLINE")
python3 "$HERE/bootimg.py" pack "$WORK" "$RAMDISK" "$OUT" \
	"${PACK_ARGS[@]}" >/dev/null
size=$(stat -c %s "$OUT")
echo "  -> $OUT ($size bytes)"
# hammerhead's boot partition is 0x1600000 bytes.  A bundled ramdisk is
# close to that limit; fail here rather than producing an image that
# cannot be flashed.
MAX_SIZE=${MAX_SIZE:-23068672}
if [ "$size" -gt "$MAX_SIZE" ]; then
	echo "  !! boot image is larger than the boot partition ($MAX_SIZE bytes)" >&2
	exit 1
fi
# Build-time fingerprint: file/layout/logical SHA-256 + 4 BIP39 words
# matching Analyze Device (no manifest is packaged).
python3 "$HERE/image-fingerprint.py" "$OUT"
