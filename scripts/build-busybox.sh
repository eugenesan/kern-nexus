#!/usr/bin/env bash
# Fetch and cross-build a static ARM busybox for the bare-init image.
#
#   (build root via scripts/env.sh: $KERN_NEXUS_BUILD, default
#   /tmp/kern-nexus/artifacts/build; override with KERN_NEXUS_TMP)
#   BUSYBOX_FORCE=1   rebuild even if the binary already exists
#   --clean           wipe build tree + binary first (implies force)
#
# Source tarball and build tree live under $KERN_NEXUS_BUILD (never in
# the checkout); the result is $KERN_NEXUS_BUILD/busybox-armhf, a
# statically linked ARM binary the bare image carries as /bin/busybox
# (the native kern shell forks it via its `sh` command; see
# components/nexus5/bare_init.c).  The TWRP ramdisk's own toybox is
# Bionic-dynamic (/sbin/linker, Android 28), which a bare kernel cannot
# run without also embedding the linker and libc — a static build from
# source is cleaner for both busybox and toybox.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"
CLEAN=0
for arg in "$@"; do case "$arg" in --clean) CLEAN=1 ;; esac; done

VER="${BUSYBOX_VERSION:-1.36.1}"
URL="https://busybox.net/downloads/busybox-${VER}.tar.bz2"
SRCROOT="$KERN_NEXUS_BUILD/busybox-src"
SRC_DIR="$SRCROOT/busybox-${VER}"
OUT="$KERN_NEXUS_BUILD/busybox-armhf"

if [ "$CLEAN" = "1" ]; then
    kern_clean_target "$SRCROOT" "$OUT"
fi

if [ -x "$OUT" ] && [ "${BUSYBOX_FORCE:-0}" != "1" ] && [ "$CLEAN" != "1" ]; then
    echo "busybox: already built at $OUT (BUSYBOX_FORCE=1 to rebuild)"
    exit 0
fi

mkdir -p "$SRCROOT"
# Download cache lives in artifacts/downloads/ in the checkout (on
# disk, survives /tmp wipes) instead of the tmpfs build tree.
CACHE_DIR="$ROOT/artifacts/downloads"
mkdir -p "$CACHE_DIR"
TARBALL="$CACHE_DIR/busybox-${VER}.tar.bz2"
if [ ! -f "$TARBALL" ] && [ -f "$SRCROOT/busybox-${VER}.tar.bz2" ]; then
    cp -f "$SRCROOT/busybox-${VER}.tar.bz2" "$TARBALL"
fi
if [ ! -d "$SRC_DIR" ]; then
    if [ ! -f "$TARBALL" ]; then
        echo "busybox: fetching $URL"
        curl -fL "$URL" -o "$TARBALL"
    fi
    # Pin the download (only the shipped version; an overridden
    # BUSYBOX_VERSION is the caller's responsibility).
    if [ "$VER" = "1.36.1" ]; then
        echo "b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314  $TARBALL" \
            | sha256sum -c - >/dev/null || {
            echo "busybox: tarball checksum mismatch" >&2; exit 1; }
    fi
    tar -xjf "$TARBALL" -C "$SRCROOT"
fi
cd "$SRC_DIR"

export HOSTCC=gcc
# No ccache here: busybox's probes mangle a multi-word CC, and a PATH
# wrapper named arm-linux-gnueabihf-gcc makes ccache recursively invoke
# itself (observed spinning in the -std=gnu99 probe).  The uncached
# busybox build takes ~1-2 min; kern/kernel builds keep their ccache.
MAKE_ARGS="CROSS_COMPILE=arm-linux-gnueabihf- HOSTCC=gcc"

# NB: busybox's kconfig prompts for NEW symbols in oldconfig mode and
# silentoldconfig refuses redirected stdin, but `make defconfig` with
# a seeded KBUILD_DEFCONFIG file resolves everything in batch mode
# (conf -D auto-answers defaults, no tty needed).  Seed that file from
# the shipped android_defconfig with the applets we need forced on.
# Static binary, ash /bin/sh (choice symbol CONFIG_SH_IS_ASH in 1.36).
cp configs/android_defconfig configs/defconfig
for sym in STATIC SH_IS_ASH ASH_JOB_CONTROL MOUNT UMOUNT KILL HOSTNAME ID REBOOT POWEROFF \
           SED AWK XARGS FIND STAT DU DF WC SHA256SUM LN TIMEOUT TRUNCATE \
           UPTIME BB_SYSCTL TOP KILLALL PIDOF VI TAR GUNZIP UNZIP CPIO \
           HEXEDIT I2CGET I2CSET DEVMEM SETSID SEQ YES RX SX; do
    if grep -q "^# CONFIG_${sym} is not set" configs/defconfig; then
        sed -i "s/^# CONFIG_${sym} is not set/CONFIG_${sym}=y/" configs/defconfig
    elif ! grep -q "^CONFIG_${sym}=" configs/defconfig; then
        echo "CONFIG_${sym}=y" >> configs/defconfig
    fi
done
make $MAKE_ARGS defconfig </dev/null
# conf -D in this fork drops some seeded bools (stale line-buffer quirk),
# so force the critical ones on the resolved config (which is complete,
# hence the build's silentoldconfig needs no tty): static linking on,
# and TC/SELINUX off (tc's CBQ enums are gone from modern kernel
# headers; neither is wanted in a bare image anyway).
sed -i \
    -e 's/^# CONFIG_STATIC is not set$/CONFIG_STATIC=y/' \
    -e 's/^CONFIG_TC=y$/# CONFIG_TC is not set/' \
    -e 's/^CONFIG_SELINUX=y$/# CONFIG_SELINUX is not set/' \
    .config
# Same stale-line quirk can drop other seeded enables; force the debug
# applet set on the resolved config too (complete config → the build's
# silentoldconfig needs no tty).
for sym in SED AWK XARGS FIND STAT DU DF WC SHA256SUM LN TIMEOUT TRUNCATE \
           UPTIME BB_SYSCTL TOP KILLALL PIDOF VI TAR GUNZIP UNZIP CPIO \
           HEXEDIT I2CGET I2CSET DEVMEM SETSID SEQ YES RX SX; do
    if grep -q "^# CONFIG_${sym} is not set" .config; then
        sed -i "s/^# CONFIG_${sym} is not set/CONFIG_${sym}=y/" .config
    elif ! grep -q "^CONFIG_${sym}=" .config; then
        echo "CONFIG_${sym}=y" >> .config
    fi
done
grep -q '^CONFIG_STATIC=y' .config || { echo "!! CONFIG_STATIC not enabled" >&2; exit 1; }
grep -q '^CONFIG_ASH=y' .config || { echo "!! CONFIG_ASH (sh) not enabled" >&2; exit 1; }

make $MAKE_ARGS -j"${JOBS:-$(nproc)}"
cp -f busybox "$OUT"
file "$OUT" | grep -q 'statically linked' || {
    echo "!! $OUT is not statically linked:" >&2; file "$OUT" >&2; exit 1; }
echo "busybox: $OUT ($(stat -c %s "$OUT") bytes)"
file "$OUT"
