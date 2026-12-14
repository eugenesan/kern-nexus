#!/usr/bin/env bash
# Fetch and cross-build a static ARM e2fsck for the bare-init image.
#
#   (build root via scripts/env.sh: $KERN_NEXUS_BUILD, default
#   /tmp/kern-nexus/artifacts/build; override with KERN_NEXUS_TMP)
#   FSCK_FORCE=1   rebuild even if the binary already exists
#   --clean        wipe build tree + binary first (implies force)
#
# Source tarball and build tree live under $KERN_NEXUS_BUILD (never in
# the checkout); the result is $KERN_NEXUS_BUILD/fsck-armhf, a
# statically linked ARM e2fsck the bare image carries as
# /sbin/fsck.ext2 (release) or /bin/fsck.ext2 (dev).  Busybox cannot
# substitute: its fsck applet is a dispatcher for a fsck.ext2 helper
# that does not exist ("applet not found", exit 127 -- verified on
# device).  Check Flash (Device Settings > Security) execs this
# binary with fixed argv (-y <persist device>) from kern's UI.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done

VER="${E2FSPROGS_VERSION:-1.47.2}"
URL="https://www.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v${VER}/e2fsprogs-${VER}.tar.xz"
SRCROOT="$KERN_NEXUS_BUILD/e2fsprogs-src"
SRC_DIR="$SRCROOT/e2fsprogs-${VER}"
OUT="$KERN_NEXUS_BUILD/fsck-armhf"

if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$SRCROOT" "$OUT"
fi

if [ -x "$OUT" ] && [ "${FSCK_FORCE:-0}" != "1" ] && [ "$CLEAN" != "1" ]; then
    echo "fsck: already built at $OUT (FSCK_FORCE=1 to rebuild)"
    exit 0
fi

mkdir -p "$SRCROOT"
# Download cache lives in artifacts/downloads/ in the checkout (on
# disk, survives /tmp wipes) instead of the tmpfs build tree.
CACHE_DIR="$ROOT/artifacts/downloads"
mkdir -p "$CACHE_DIR"
TARBALL="$CACHE_DIR/e2fsprogs-${VER}.tar.xz"
if [ ! -f "$TARBALL" ] && [ -f "$SRCROOT/e2fsprogs-${VER}.tar.xz" ]; then
    cp -f "$SRCROOT/e2fsprogs-${VER}.tar.xz" "$TARBALL"
fi
if [ ! -d "$SRC_DIR" ]; then
    if [ ! -f "$TARBALL" ]; then
        echo "fsck: fetching $URL"
        curl -fL "$URL" -o "$TARBALL"
    fi
    # Pin the download (only the shipped version; an overridden
    # E2FSPROGS_VERSION is the caller's responsibility).
    if [ "$VER" = "1.47.2" ]; then
        echo "08242e64ca0e8194d9c1caad49762b19209a06318199b63ce74ae4ef2d74e63c  $TARBALL" \
            | sha256sum -c - >/dev/null || {
            echo "fsck: tarball checksum mismatch" >&2; exit 1; }
    fi
    tar -xJf "$TARBALL" -C "$SRCROOT"
fi
cd "$SRC_DIR"

export CC="${CC:-arm-linux-gnueabihf-gcc}"
# Build tools run on the host during the cross build (util/subst).
export BUILD_CC=gcc HOSTCC=gcc
export LDFLAGS="-static"
make distclean >/dev/null 2>&1 || true
./configure --host=arm-linux-gnueabihf \
    --disable-nls --disable-backtrace \
    --disable-uuidd --disable-defrag --disable-imager
# Full build (not just e2fsck/): the in-tree libraries generate
# headers e2fsck depends on.
make -j"${JOBS:-$(nproc)}"

cp -f e2fsck/e2fsck "$OUT"
chmod +x "$OUT"
arm-linux-gnueabihf-strip "$OUT" 2>/dev/null || strip "$OUT" 2>/dev/null || true
echo "fsck: built $OUT"
file "$OUT" || true
