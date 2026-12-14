#!/usr/bin/env bash
# Build zlib as a static ARM library for the Linux target.
#
# Source: pinned release tarball cached in artifacts/downloads/
# (survives /tmp wipes), extracted under $KERN_NEXUS_BUILD.  (The
# kern/third_party/zlib submodule is gone upstream; ZLIB_SRC
# overrides the source tree.)
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done
if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$KERN_NEXUS_BUILD/zlib" "${ZLIB_ROOT:-$KERN_NEXUS_DEPS/zlib-armhf}"
    [ -n "${ZLIB_SRC:-}" ] || kern_clean_target "$KERN_NEXUS_BUILD/zlib-src"
fi
VER="${ZLIB_VERSION:-1.3.1}"
if [ -n "${ZLIB_SRC:-}" ]; then
    SRC="$ZLIB_SRC"
else
    CACHE_DIR="$ROOT/artifacts/downloads"
    SRCROOT="$KERN_NEXUS_BUILD/zlib-src"
    SRC_DIR="$SRCROOT/zlib-$VER"
    TARBALL="$CACHE_DIR/zlib-$VER.tar.xz"
    mkdir -p "$CACHE_DIR" "$SRCROOT"
    if [ ! -d "$SRC_DIR" ]; then
        if [ ! -f "$TARBALL" ]; then
            echo "zlib: fetching https://github.com/madler/zlib/releases/download/v$VER/zlib-$VER.tar.xz"
            curl -fL "https://github.com/madler/zlib/releases/download/v$VER/zlib-$VER.tar.xz" -o "$TARBALL"
        fi
        if [ "$VER" = "1.3.1" ]; then
            echo "38ef96b8dfe510d42707d9c781877914792541133e1870841463bfa73f883e32  $TARBALL" \
                | sha256sum -c - >/dev/null || {
                echo "zlib: tarball checksum mismatch" >&2; exit 1; }
        fi
        tar -xJf "$TARBALL" -C "$SRCROOT"
    fi
    SRC="$SRC_DIR"
fi
PREFIX="${ZLIB_ROOT:-$KERN_NEXUS_DEPS/zlib-armhf}"
BUILD="${ZLIB_BUILD:-$KERN_NEXUS_BUILD/zlib}"


[ -f "$SRC/configure" ] || { echo "no zlib source at $SRC" >&2; exit 1; }
rm -rf "$BUILD"; mkdir -p "$BUILD"
cp -a "$SRC/." "$BUILD/"
cd "$BUILD"
CC=arm-linux-gnueabihf-gcc \
AR=arm-linux-gnueabihf-ar \
RANLIB=arm-linux-gnueabihf-ranlib \
CFLAGS="-O2 -fPIC" \
  ./configure --static --prefix="$PREFIX"
make -j"${JOBS:-$(nproc)}" libz.a
make install
echo "zlib: $PREFIX"
