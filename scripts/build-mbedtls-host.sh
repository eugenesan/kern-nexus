#!/usr/bin/env bash
# Build the pinned mbedTLS (3.6.7) as a native static library so kern's
# host test suites (bip138, main/core) can run against the same version
# as the firmware instead of an older system libmbedcrypto.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done

# Source: pinned release tarball cached in artifacts/downloads/
# (same as build-mbedtls.sh; MBEDTLS_SRC overrides).
if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$KERN_NEXUS_BUILD/mbedtls-host" "${MBEDTLS_HOST_ROOT:-$KERN_NEXUS_DEPS/mbedtls-host}"
    [ -n "${MBEDTLS_SRC:-}" ] || kern_clean_target "$KERN_NEXUS_BUILD/mbedtls-src"
fi
VER="${MBEDTLS_VERSION:-3.6.7}"
if [ -n "${MBEDTLS_SRC:-}" ]; then
    SRC="$MBEDTLS_SRC"
else
    CACHE_DIR="$ROOT/artifacts/downloads"
    SRCROOT="$KERN_NEXUS_BUILD/mbedtls-src"
    SRC_DIR="$SRCROOT/mbedtls-$VER"
    TARBALL="$CACHE_DIR/mbedtls-$VER.tar.bz2"
    mkdir -p "$CACHE_DIR" "$SRCROOT"
    if [ ! -d "$SRC_DIR" ]; then
        if [ ! -f "$TARBALL" ]; then
            echo "mbedtls-host: fetching https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$VER/mbedtls-$VER.tar.bz2"
            curl -fL "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$VER/mbedtls-$VER.tar.bz2" -o "$TARBALL"
        fi
        if [ "$VER" = "3.6.7" ]; then
            echo "a7e8bcbec0e6f761b4af24f25677626b35f762f68eef79c08677a363212d11f6  $TARBALL" \
                | sha256sum -c - >/dev/null || {
                echo "mbedtls-host: tarball checksum mismatch" >&2; exit 1; }
        fi
        tar -xjf "$TARBALL" -C "$SRCROOT"
    fi
    SRC="$SRC_DIR"
fi
BUILD="${MBEDTLS_HOST_BUILD:-$KERN_NEXUS_BUILD/mbedtls-host}"
PREFIX="${MBEDTLS_HOST_ROOT:-$KERN_NEXUS_DEPS/mbedtls-host}"


[ -f "$SRC/CMakeLists.txt" ] || {
    echo "no mbedTLS source at $SRC (set MBEDTLS_SRC)" >&2
    exit 1
}

# Wipe a stale build cache from a previous source tree (see
# build-mbedtls.sh).
if [ -f "$BUILD/CMakeCache.txt" ]; then
    cached_src="$(grep '^CMAKE_HOME_DIRECTORY:' "$BUILD/CMakeCache.txt" \
        | cut -d= -f2-)"
    if [ "$cached_src" != "$SRC" ]; then
        echo "mbedtls-host: stale build cache ($cached_src), wiping $BUILD"
        rm -rf "$BUILD"
    fi
fi

cmake -S "$SRC" -B "$BUILD" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DENABLE_TESTING=OFF \
    -DENABLE_PROGRAMS=OFF \
    -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
    -DUSE_STATIC_MBEDTLS_LIBRARY=ON
cmake --build "$BUILD" -j"${JOBS:-$(nproc)}"
cmake --install "$BUILD"

grep -q 'MBEDTLS_VERSION_STRING         "3.6.7"' \
    "$PREFIX/include/mbedtls/build_info.h" || {
    echo "unexpected mbedTLS version in $PREFIX" >&2
    exit 1
}
echo "host mbedTLS: $PREFIX"
