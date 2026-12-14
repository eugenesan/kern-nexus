#!/usr/bin/env bash
# Build the camera daemon from components/camera/camd.c as a static ARM
# binary.  This is the interim bridge until the camera is a kern thread.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done
OUT="${CAMD_BIN:-$KERN_NEXUS_BUILD/camd}"
[ "$CLEAN" = "1" ] && kern_clean_target "$OUT"
CC=${CC:-arm-linux-gnueabihf-gcc}
DEFS=""
[ "${KERN_RELEASE:-1}" = "1" ] && DEFS="-DKRUX_RELEASE"
$CC -O2 -static -s -pthread $DEFS \
    -I"$ROOT/components/camera" \
    -o "$OUT" "$ROOT/components/camera/camd.c" \
    -lpthread -lrt -lm
file "$OUT"
echo "camd: $OUT"
