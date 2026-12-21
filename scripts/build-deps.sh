#!/usr/bin/env bash
# Build pinned dependencies from cached tarballs under artifacts/downloads/.
#
#   bash scripts/build-deps.sh [--clean] [--only arm|host]
#
# Default builds both variants needed by the tree:
#   arm   mbedTLS 3.6.7 + zlib 1.3.1 static ARMv7 hard-float libraries
#         for the Nexus firmware
#         -> $KERN_NEXUS_DEPS/mbedtls-armhf, $KERN_NEXUS_DEPS/zlib-armhf
#   host  mbedTLS 3.6.7 native static libraries for host tests/simulator
#         -> $KERN_NEXUS_DEPS/mbedtls-host
# --only arm or --only host builds just that variant.
#
# Source tarballs are cached in artifacts/downloads/ (survive /tmp
# wipes) and extracted under $KERN_NEXUS_BUILD.  Overrides:
# MBEDTLS_VERSION/MBEDTLS_SRC, ZLIB_VERSION/ZLIB_SRC,
# MBEDTLS_BUILD/MBEDTLS_ROOT, MBEDTLS_HOST_BUILD/MBEDTLS_HOST_ROOT,
# ZLIB_BUILD/ZLIB_ROOT, ZLIB_FORCE=1.  --clean wipes the selected build
# tree(s), install prefix(es) and source extract first.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

CLEAN=0
BUILD_ARM=1
BUILD_HOST=1
while [ $# -gt 0 ]; do
    case "$1" in
        --clean) CLEAN=1 ;;
        --only)
            shift
            case "${1:-}" in
                arm) BUILD_ARM=1; BUILD_HOST=0 ;;
                host) BUILD_ARM=0; BUILD_HOST=1 ;;
                *) echo "build-deps: --only wants 'arm' or 'host'" >&2; exit 2 ;;
            esac ;;
        -h|--help)
            awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"
            exit 0 ;;
        *) echo "build-deps: unknown argument '$1'" >&2; exit 2 ;;
    esac
    shift
done

MBEDTLS_VER="${MBEDTLS_VERSION:-3.6.7}"
ARM_MBEDTLS_BUILD="${MBEDTLS_BUILD:-$KERN_NEXUS_BUILD/mbedtls}"
ARM_MBEDTLS_PREFIX="${MBEDTLS_ROOT:-$KERN_NEXUS_DEPS/mbedtls-armhf}"
HOST_MBEDTLS_BUILD="${MBEDTLS_HOST_BUILD:-$KERN_NEXUS_BUILD/mbedtls-host}"
HOST_MBEDTLS_PREFIX="${MBEDTLS_HOST_ROOT:-$KERN_NEXUS_DEPS/mbedtls-host}"
ZLIB_BUILD="${ZLIB_BUILD:-$KERN_NEXUS_BUILD/zlib}"
ZLIB_PREFIX="${ZLIB_ROOT:-$KERN_NEXUS_DEPS/zlib-armhf}"
ZLIB_VER="${ZLIB_VERSION:-1.3.1}"

if [ "$CLEAN" = "1" ]; then
    targets=()
    add_target() {
        local t="$1" existing
        [ -n "$t" ] || return 0
        for existing in "${targets[@]}"; do
            [ "$existing" = "$t" ] && return 0
        done
        targets+=("$t")
    }
    if [ "$BUILD_ARM" = "1" ]; then
        add_target "$ARM_MBEDTLS_BUILD"
        add_target "$ARM_MBEDTLS_PREFIX"
        add_target "$ZLIB_BUILD"
        add_target "$ZLIB_PREFIX"
        [ -n "${MBEDTLS_SRC:-}" ] || add_target "$KERN_NEXUS_BUILD/mbedtls-src"
        [ -n "${ZLIB_SRC:-}" ] || add_target "$KERN_NEXUS_BUILD/zlib-src"
    fi
    if [ "$BUILD_HOST" = "1" ]; then
        add_target "$HOST_MBEDTLS_BUILD"
        add_target "$HOST_MBEDTLS_PREFIX"
        [ -n "${MBEDTLS_SRC:-}" ] || add_target "$KERN_NEXUS_BUILD/mbedtls-src"
    fi
    kern_clean_target "${targets[@]}"
fi

# --- mbedTLS source -------------------------------------------------------
if [ "$BUILD_ARM" = "1" ] || [ "$BUILD_HOST" = "1" ]; then
    if [ -n "${MBEDTLS_SRC:-}" ]; then
        MBEDTLS_SRC_DIR="$MBEDTLS_SRC"
    else
        CACHE_DIR="$ROOT/artifacts/downloads"
        SRCROOT="$KERN_NEXUS_BUILD/mbedtls-src"
        MBEDTLS_SRC_DIR="$SRCROOT/mbedtls-$MBEDTLS_VER"
        TARBALL="$CACHE_DIR/mbedtls-$MBEDTLS_VER.tar.bz2"
        mkdir -p "$CACHE_DIR" "$SRCROOT"
        if [ ! -d "$MBEDTLS_SRC_DIR" ]; then
            if [ ! -f "$TARBALL" ]; then
                echo "deps: fetching https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS_VER/mbedtls-$MBEDTLS_VER.tar.bz2"
                curl -fL "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS_VER/mbedtls-$MBEDTLS_VER.tar.bz2" -o "$TARBALL"
            fi
            if [ "$MBEDTLS_VER" = "3.6.7" ]; then
                echo "a7e8bcbec0e6f761b4af24f25677626b35f762f68eef79c08677a363212d11f6  $TARBALL" \
                    | sha256sum -c - >/dev/null || {
                    echo "deps: mbedtls tarball checksum mismatch" >&2; exit 1; }
            fi
            tar -xjf "$TARBALL" -C "$SRCROOT"
        fi
    fi
    [ -f "$MBEDTLS_SRC_DIR/CMakeLists.txt" ] || {
        echo "no mbedTLS source at $MBEDTLS_SRC_DIR (set MBEDTLS_SRC)" >&2
        exit 1
    }
    [ -d "$MBEDTLS_SRC_DIR/include" ] || {
        echo "mbedTLS source looks incomplete: $MBEDTLS_SRC_DIR" >&2
        exit 1
    }
fi

clean_stale_mbedtls_cache() {
    local build="$1"
    if [ -f "$build/CMakeCache.txt" ]; then
        local cached_src
        cached_src="$(grep '^CMAKE_HOME_DIRECTORY:' "$build/CMakeCache.txt" \
            | cut -d= -f2-)"
        if [ "$cached_src" != "$MBEDTLS_SRC_DIR" ]; then
            echo "deps: stale mbedTLS build cache ($cached_src), wiping $build"
            rm -rf "$build"
        fi
    fi
}

build_mbedtls_variant() {
    local build="$1" prefix="$2"
    shift 2
    clean_stale_mbedtls_cache "$build"
    cmake -S "$MBEDTLS_SRC_DIR" -B "$build" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$prefix" \
        -DENABLE_TESTING=OFF \
        -DENABLE_PROGRAMS=OFF \
        -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
        -DUSE_STATIC_MBEDTLS_LIBRARY=ON \
        "$@"
    cmake --build "$build" -j"${JOBS:-$(nproc)}"
    cmake --install "$build"
}

if [ "$BUILD_ARM" = "1" ]; then
    build_mbedtls_variant "$ARM_MBEDTLS_BUILD" "$ARM_MBEDTLS_PREFIX" \
        -DCMAKE_TOOLCHAIN_FILE="$ROOT/components/nexus5/toolchain-armhf.cmake"
    echo "mbedTLS (arm): $ARM_MBEDTLS_PREFIX"

    # --- zlib (ARM only) --------------------------------------------------
    if [ -n "${ZLIB_SRC:-}" ]; then
        ZLIB_SRC_DIR="$ZLIB_SRC"
    else
        CACHE_DIR="$ROOT/artifacts/downloads"
        SRCROOT="$KERN_NEXUS_BUILD/zlib-src"
        ZLIB_SRC_DIR="$SRCROOT/zlib-$ZLIB_VER"
        TARBALL="$CACHE_DIR/zlib-$ZLIB_VER.tar.xz"
        mkdir -p "$CACHE_DIR" "$SRCROOT"
        if [ ! -d "$ZLIB_SRC_DIR" ]; then
            if [ ! -f "$TARBALL" ]; then
                echo "deps: fetching https://github.com/madler/zlib/releases/download/v$ZLIB_VER/zlib-$ZLIB_VER.tar.xz"
                curl -fL "https://github.com/madler/zlib/releases/download/v$ZLIB_VER/zlib-$ZLIB_VER.tar.xz" -o "$TARBALL"
            fi
            if [ "$ZLIB_VER" = "1.3.1" ]; then
                echo "38ef96b8dfe510d42707d9c781877914792541133e1870841463bfa73f883e32  $TARBALL" \
                    | sha256sum -c - >/dev/null || {
                    echo "deps: zlib tarball checksum mismatch" >&2; exit 1; }
            fi
            tar -xJf "$TARBALL" -C "$SRCROOT"
        fi
    fi
    [ -f "$ZLIB_SRC_DIR/configure" ] || {
        echo "no zlib source at $ZLIB_SRC_DIR (set ZLIB_SRC)" >&2
        exit 1
    }
    if [ -f "$ZLIB_PREFIX/lib/libz.a" ] && [ "${ZLIB_FORCE:-0}" != "1" ] && [ "$CLEAN" != "1" ]; then
        echo "zlib (arm): $ZLIB_PREFIX (already built)"
    else
        rm -rf "$ZLIB_BUILD"; mkdir -p "$ZLIB_BUILD"
        cp -a "$ZLIB_SRC_DIR/." "$ZLIB_BUILD/"
        (
            cd "$ZLIB_BUILD"
            CC=arm-linux-gnueabihf-gcc \
            AR=arm-linux-gnueabihf-ar \
            RANLIB=arm-linux-gnueabihf-ranlib \
            CFLAGS="-O2 -fPIC" \
                ./configure --static --prefix="$ZLIB_PREFIX"
            make -j"${JOBS:-$(nproc)}" libz.a
            make install
        )
        echo "zlib (arm): $ZLIB_PREFIX"
    fi
fi

if [ "$BUILD_HOST" = "1" ]; then
    build_mbedtls_variant "$HOST_MBEDTLS_BUILD" "$HOST_MBEDTLS_PREFIX"
    grep -q "MBEDTLS_VERSION_STRING \\+\"$MBEDTLS_VER\"" \
        "$HOST_MBEDTLS_PREFIX/include/mbedtls/build_info.h" || {
        echo "unexpected mbedTLS version in $HOST_MBEDTLS_PREFIX" >&2
        exit 1
    }
    echo "mbedTLS (host): $HOST_MBEDTLS_PREFIX"
fi
