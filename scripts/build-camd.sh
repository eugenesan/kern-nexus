#!/usr/bin/env bash
# Build the camera daemon from components/camera/camd.c as a static ARM
# binary.  This is the interim bridge until the camera is a kern thread.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done
OUT="${CAMD_BIN:-$KERN_NEXUS_BUILD/camd}"
ML_SRCS=""
MAINLINE="${CAMD_MAINLINE:-${KERN_CAM_MAINLINE:-0}}"
[ "$MAINLINE" = "1" ] && DEFS="-DCAMD_MAINLINE"
[ "$MAINLINE" = "1" ] && ML_SRCS="$ROOT/components/camera/camd_ml.c"
[ "$MAINLINE" = "1" ] && [ -z "${CAMD_BIN:-}" ] && OUT="$KERN_NEXUS_BUILD/camd-ml"
[ "$CLEAN" = "1" ] && kern_clean_target "$OUT"
CC=${CC:-arm-linux-gnueabihf-gcc}
DEFS="${DEFS:-}"
[ "${KERN_RELEASE:-1}" = "1" ] && DEFS="$DEFS -DKRUX_RELEASE"
$CC -O2 -static -s -pthread $DEFS \
    -I"$ROOT/components/camera" \
    -o "$OUT" "$ROOT/components/camera/camd.c" $ML_SRCS \
    -lpthread -lrt -lm
[ "$MAINLINE" = "1" ] && echo "camd-ml: mainline V4L2 backend (verbose unless KERN_RELEASE=1)"
file "$OUT"
echo "camd: $OUT"
