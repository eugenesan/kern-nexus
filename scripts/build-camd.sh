#!/usr/bin/env bash
# Build the single camd daemon as a static ARM binary (camd.c, plus
# camd_v4l2.c when building the 6.16/7.3 V4L2 backend).  Both kernel
# families use the same camd binary/name.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done
OUT="${CAMD_BIN:-$KERN_NEXUS_BUILD/camd}"
V4L2_SRCS=""
V4L2="${CAMD_V4L2:-${KERN_CAM_V4L2:-0}}"
[ "$V4L2" = "1" ] && DEFS="-DCAMD_V4L2"
[ "$V4L2" = "1" ] && V4L2_SRCS="$ROOT/components/camera/camd_v4l2.c"
[ "$CLEAN" = "1" ] && kern_clean_target "$OUT"
CC=${CC:-arm-linux-gnueabihf-gcc}
DEFS="${DEFS:-}"
[ "${KERN_RELEASE:-1}" = "1" ] && DEFS="$DEFS -DKRUX_RELEASE"
$CC -O2 -static -s -pthread $DEFS \
    -I"$ROOT/components/camera" \
    -o "$OUT" "$ROOT/components/camera/camd.c" $V4L2_SRCS \
    -lpthread -lrt -lm
[ "$V4L2" = "1" ] && echo "camd: 6.16/7.3 V4L2 backend (verbose unless KERN_RELEASE=1)"
file "$OUT"
echo "camd: $OUT"
