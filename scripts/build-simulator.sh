#!/usr/bin/env bash
# Build the host simulator and publish artifacts/kern_simulator.
#
#   bash scripts/build-simulator.sh [--pcsc|--no-pcsc] [--no-publish] [--clean]
#
# Default is the PC/SC NFC backend ON (needs libpcsclite-dev at build
# time and a running pcscd at run time; see docs/build.md).  --no-pcsc
# builds the portable binary with clean "NFC device unavailable"
# failures.  KERN_SIM_PCSC=0|1 overrides the default.  JOBS honored.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

PCSC=${KERN_SIM_PCSC:-1}
PUBLISH=1
CLEAN=0
for arg in "$@"; do
    case "$arg" in
        --pcsc) PCSC=1 ;;
        --no-pcsc) PCSC=0 ;;
        --no-publish) PUBLISH=0 ;;
        --clean) CLEAN=1 ;;
        -h|--help)
            sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "build-simulator: unknown argument '$arg'" >&2; exit 2 ;;
    esac
done

if [ "$PCSC" = "1" ]; then PCSC_CMAKE=ON; else PCSC_CMAKE=OFF; fi
BUILD_DIR="$KERN_NEXUS_BUILD/simulator-build"
[ "$CLEAN" = "1" ] && kern_clean_target "$BUILD_DIR"
# Independent build: ensure the pinned native host mbedTLS exists.
bash "$ROOT/scripts/build-deps.sh" --only host
HOST_MBEDTLS="${MBEDTLS_HOST_ROOT:-$KERN_NEXUS_DEPS/mbedtls-host}"
echo "simulator: configuring (KERN_SIM_PCSC=$PCSC_CMAKE) in $BUILD_DIR"
cmake -S "$ROOT/kern/simulator" -B "$BUILD_DIR" \
    -DKERN_SIM_PCSC="$PCSC_CMAKE" \
    -DMBEDTLS_LIB="$HOST_MBEDTLS/lib/libmbedtls.a" \
    -DMBEDCRYPTO_LIB="$HOST_MBEDTLS/lib/libmbedcrypto.a" \
    -DMBEDX509_LIB="$HOST_MBEDTLS/lib/libmbedx509.a" \
    -DMBEDTLS_INCLUDE_DIR="$HOST_MBEDTLS/include"
cmake --build "$BUILD_DIR" -j"${JOBS:-$(nproc)}"

if [ "$PUBLISH" = "1" ]; then
    cp -f "$BUILD_DIR/kern_simulator" "$ROOT/artifacts/kern_simulator"
    sha256sum "$ROOT/artifacts/kern_simulator"
    echo "simulator: published artifacts/kern_simulator (run: bash scripts/run-simulator.sh)"
else
    echo "simulator: $BUILD_DIR/kern_simulator (not published)"
fi
