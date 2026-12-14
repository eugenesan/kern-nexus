#!/usr/bin/env bash
# Build a static ARM mbedTLS for the Linux 3.4 target.
#
#   MBEDTLS_SRC=/path/to/mbedtls-3.x bash scripts/build-mbedtls.sh
#
# Source: pinned release tarball cached in artifacts/downloads/
# (survives /tmp wipes), extracted under $KERN_NEXUS_BUILD.  (The
# kern/third_party/mbedtls submodule is gone upstream; MBEDTLS_SRC
# overrides the source tree.)
#
# Output: $KERN_NEXUS_DEPS/mbedtls-armhf/{include,lib} (default /tmp)
# --clean wipes this script's build tree, source extract and install first.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done
if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$KERN_NEXUS_BUILD/mbedtls" "${MBEDTLS_ROOT:-$KERN_NEXUS_DEPS/mbedtls-armhf}"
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
            echo "mbedtls: fetching https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$VER/mbedtls-$VER.tar.bz2"
            curl -fL "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$VER/mbedtls-$VER.tar.bz2" -o "$TARBALL"
        fi
        if [ "$VER" = "3.6.7" ]; then
            echo "a7e8bcbec0e6f761b4af24f25677626b35f762f68eef79c08677a363212d11f6  $TARBALL" \
                | sha256sum -c - >/dev/null || {
                echo "mbedtls: tarball checksum mismatch" >&2; exit 1; }
        fi
        tar -xjf "$TARBALL" -C "$SRCROOT"
    fi
    SRC="$SRC_DIR"
fi
BUILD="${MBEDTLS_BUILD:-$KERN_NEXUS_BUILD/mbedtls}"
PREFIX="${MBEDTLS_ROOT:-$KERN_NEXUS_DEPS/mbedtls-armhf}"


[ -f "$SRC/CMakeLists.txt" ] || {
    echo "no mbedTLS source at $SRC (set MBEDTLS_SRC)" >&2
    exit 1
}
[ -d "$SRC/include" ] || { echo "mbedTLS source looks incomplete: $SRC" >&2; exit 1; }

# A stale build cache from a previous source tree (e.g. the removed
# kern/third_party/mbedtls submodule) makes cmake refuse the new -S.
if [ -f "$BUILD/CMakeCache.txt" ]; then
    cached_src="$(grep '^CMAKE_HOME_DIRECTORY:' "$BUILD/CMakeCache.txt" \
        | cut -d= -f2-)"
    if [ "$cached_src" != "$SRC" ]; then
        echo "mbedtls: stale build cache ($cached_src), wiping $BUILD"
        rm -rf "$BUILD"
    fi
fi

cmake -S "$SRC" -B "$BUILD" \
    -DCMAKE_TOOLCHAIN_FILE="$ROOT/components/nexus5/toolchain-armhf.cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DENABLE_TESTING=OFF \
    -DENABLE_PROGRAMS=OFF \
    -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
    -DUSE_STATIC_MBEDTLS_LIBRARY=ON
cmake --build "$BUILD" -j"${JOBS:-$(nproc)}"
cmake --install "$BUILD"
echo "mbedTLS: $PREFIX"
