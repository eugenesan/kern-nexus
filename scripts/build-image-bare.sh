#!/usr/bin/env bash
# Build the bare-init boot image: kern (with in-process camd) as /init
# in a minimal initramfs on an experiment kernel.  No TWRP, no
# userspace at all — kern-as-PID1 mounts proc/sysfs/devtmpfs itself
# (see components/nexus5/bare_init.c and docs/design.md).
#
#   bash scripts/build-image-bare.sh [--dev|--release] [--kernel 3.4|mainline]
#                                    [--autostart] [--no-busybox] [--no-autostart]
#                                    [--no-publish] [--clean]
#
#   --kernel 3.4|mainline  kernel to build and boot (default 3.4, or
#                          KERN_KERNEL).  mainline supports --dev (shell;
#                          fastboot boot) and --release (no shell; wipe
#                          kernel; flash to recovery).  It builds
#                          ../android-nexus/linux-7.3 (falling back to
#                          ../android-nexus/linux, or
#                          KERNEL_MAINLINE_TREE) with the tracked config
#                          snapshot and publishes a distinct
#                          kern-nexus-bare-mainline-*.img.
#   --clean  wipe this variant's kernel out dir, kern build dir,
#            ramdisk work dir and the dep installs/libs (mbedTLS,
#            zlib, busybox, fsck) under $KERN_NEXUS_BUILD/$KERN_NEXUS_DEPS
#            first, then build from source.  Deps are rebuilt by the
#            dep scripts (cached tarballs in artifacts/downloads/).
#            Sibling entries below the target's artifacts/ directory
#            are preserved.
#
#   --dev      shell + busybox, no-wipe kernel (default)
#              -> artifacts/kern-nexus-bare-dev.img
#   --release  no shell, no busybox, wipe-enabled kernel
#              -> artifacts/kern-nexus-bare-release.img
#   --autostart  skip the Vol+ gate (dev default; --no-autostart re-enables)
#   --no-publish build only into $KERN_NEXUS_BUILD/boot-kern-bare-{dev,release}.img
#   -h|--help  this usage
#
# Env still honored: KERN_BARE_PERSIST, KERN_BARE_GATE_MS,
# KERN_CAM_VERBOSE (dev), SKIP_KERNEL, SKIP_KERN, JOBS.  The dev
# image is for `fastboot boot` testing; never flash it anywhere.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

usage() { awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"; }
VARIANT=dev
PUBLISH=1
CLEAN=0
KERNEL_KIND="${KERN_KERNEL:-3.4}"
while [ $# -gt 0 ]; do
    arg="$1"
    case "$arg" in
        --dev) VARIANT=dev ;;
        --release) VARIANT=release ;;
        --kernel) shift; KERNEL_KIND="${1:-}" ;;
        --kernel=*) KERNEL_KIND="${arg#*=}" ;;
        --autostart) KERN_BARE_AUTOSTART=1 ;;
        --no-autostart) KERN_BARE_AUTOSTART=0 ;;
        --no-busybox) KERN_BARE_BUSYBOX=0 ;;
        --clean) CLEAN=1 ;;
        --no-publish) PUBLISH=0 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "build-image-bare: unknown argument '$arg'" >&2; usage >&2; exit 2 ;;
    esac
    shift
done
case "$KERNEL_KIND" in
    3.4|mainline) ;;
    *) echo "build-image-bare: --kernel must be 3.4 or mainline (got '$KERNEL_KIND')" >&2; exit 2 ;;
esac
if [ "$VARIANT" = "release" ]; then
    if [ "${KERN_BARE_AUTOSTART:-0}" = "1" ]; then
        echo "build-image-bare: --autostart conflicts with --release" >&2
        usage >&2; exit 2
    fi
    export KERN_BARE_WIPE=1 KERN_BARE_SHELL=OFF KERN_CAM_VERBOSE=OFF
    export KERN_DEV_FILES=OFF
else
    export KERN_BARE_WIPE="${KERN_BARE_WIPE:-0}"
    export KERN_BARE_SHELL="${KERN_BARE_SHELL:-ON}"
    export KERN_DEV_FILES="${KERN_DEV_FILES:-ON}"
    # Dev builds autostart by default (no button press needed to boot);
    # --no-autostart or KERN_BARE_AUTOSTART=0 re-enables the gate.
    export KERN_BARE_AUTOSTART="${KERN_BARE_AUTOSTART:-1}"
fi

FW_SRC="$ROOT/components/camera/fw/cpp_firmware_v1_2_0.fw"
if [ "$KERNEL_KIND" = "mainline" ]; then
    if [ -z "${KERNEL_MAINLINE_TREE:-}" ]; then
        for c in "$ROOT/../android-nexus/linux-7.3" "$ROOT/../android-nexus/linux"; do
            if [ -f "$c/Makefile" ]; then
                KERNEL_MAINLINE_TREE="$c"
                break
            fi
        done
        KERNEL_MAINLINE_TREE="${KERNEL_MAINLINE_TREE:-$ROOT/../android-nexus/linux}"
    fi
    [ -f "$KERNEL_MAINLINE_TREE/Makefile" ] || {
        echo "build-image-bare: no mainline kernel tree at $KERNEL_MAINLINE_TREE (set KERNEL_MAINLINE_TREE)" >&2
        exit 1; }
    KERNEL_MAINLINE_TREE="$(cd "$KERNEL_MAINLINE_TREE" && pwd)"
    KERNEL_OUT_BARE="${KERNEL_OUT_BARE:-$KERN_NEXUS_BUILD/ko-mainline-bare}"
    BUILD_DIR="${BARE_BUILD_DIR:-$KERN_NEXUS_BUILD/nexus5-bare-mainline}"
    KERN_BIN_BARE="$KERN_NEXUS_BUILD/kern-nexus-bare-mainline"
    WORK="$KERN_NEXUS_BUILD/bare-rd-mainline"
    PROFDIR="$KERN_NEXUS_BUILD/bare-profile-mainline"
    OUT="$KERN_NEXUS_BUILD/boot-kern-bare-mainline-${VARIANT}.img"
else
    KERNEL_OUT_BARE="${KERNEL_OUT_BARE:-$KERN_NEXUS_BUILD/ko-bare}"
    BUILD_DIR="${BARE_BUILD_DIR:-$KERN_NEXUS_BUILD/nexus5-bare}"
    KERN_BIN_BARE="$KERN_NEXUS_BUILD/kern-nexus-bare"
    WORK="$KERN_NEXUS_BUILD/bare-rd"
    PROFDIR="$KERN_NEXUS_BUILD/bare-profile"
    OUT="$KERN_NEXUS_BUILD/boot-kern-bare-${VARIANT}.img"
fi

if [ "$CLEAN" = "1" ]; then
    if [ "${SKIP_KERNEL:-0}" = "1" ] || [ "${SKIP_KERN:-0}" = "1" ]; then
        echo "build-image-bare: --clean conflicts with SKIP_KERNEL/SKIP_KERN (unsetting both)" >&2
        SKIP_KERNEL=0; SKIP_KERN=0
    fi
    export MBEDTLS_ROOT="${MBEDTLS_ROOT:-$KERN_NEXUS_DEPS/mbedtls-armhf}"
    export ZLIB_ROOT="${ZLIB_ROOT:-$KERN_NEXUS_DEPS/zlib-armhf}"
    # Variant kernel + kern build + ramdisk scratch, then the dep
    # installs/binaries this image consumes (rebuilt below from the
    # cached tarballs).  Guarded by kern_clean_target (env.sh).
    kern_clean_target "$KERNEL_OUT_BARE" "$BUILD_DIR" "$WORK" "$PROFDIR" \
        "$MBEDTLS_ROOT" "$ZLIB_ROOT" \
        "$KERN_NEXUS_BUILD/busybox-armhf" "$KERN_NEXUS_BUILD/fsck-armhf" \
        "$KERN_NEXUS_BUILD/mbedtls" "$KERN_NEXUS_BUILD/mbedtls-src" \
        "$KERN_NEXUS_BUILD/zlib" "$KERN_NEXUS_BUILD/zlib-src" \
        "$KERN_NEXUS_BUILD/busybox-src" "$KERN_NEXUS_BUILD/e2fsprogs-src" \
        "$KERN_BIN_BARE" "$OUT"
    # Dependencies (bare image needs mbedTLS/zlib; busybox/fsck are
    # rebuilt by the ramdisk step below when missing).
    bash "$ROOT/scripts/build-mbedtls.sh"
    bash "$ROOT/scripts/build-zlib.sh"
fi

[ -f "$FW_SRC" ] || { echo "no CPP firmware at $FW_SRC" >&2; exit 1; }

if [ "${SKIP_KERNEL:-0}" != "1" ]; then
    if [ "$KERNEL_KIND" = "mainline" ]; then
        export KERNEL_OUT="$KERNEL_OUT_BARE"
        export KERNEL_MAINLINE_TREE
        bash scripts/build-kernel-mainline.sh
    else
        # Experiment kernel: devtmpfs compiled in (PID 1 mounts it; there is
        # no ueventd).  The power-off wipe follows KERN_BARE_WIPE: default
        # OFF (--no-wipe, reboot-heavy test loops must not take the wipe
        # power-off path); KERN_BARE_WIPE=1 builds the release kernel with
        # the wipe enabled, for flashed-recovery testing.
        #
        # The tracked keep-list deliberately forces CONFIG_DEVTMPFS=n (TWRP's
        # ueventd provides nodes in the shipped image), and the profile
        # stripper rejects a symbol that is both forced off and forced on.
        # Follow the documented diagnostic pattern: pass a generated copy of
        # the keep-list with the DEVTMPFS line flipped on (the air-gap
        # *removal* profile does not mention DEVTMPFS, so it stays untouched
        # and the tracked keep-list stays =n for shipped kernels).
        mkdir -p "$PROFDIR"
        sed 's/^CONFIG_DEVTMPFS=n/CONFIG_DEVTMPFS=y/' \
            "$ROOT/components/linux/profiles/hammerhead-keep.list" \
            > "$PROFDIR/keep-bare.list"
        # Bare kern has no audio or video-codec client, so the LPASS and
        # Venus PIL drivers are dead weight in this variant.  Force them
        # off here (bare-only; the tracked keep-list/profile remain the
        # general ROM-oriented defaults).  Device-tested 2026-12-14:
        # camera and NFC work with both off.
        cat >> "$PROFDIR/keep-bare.list" <<'EOF'
CONFIG_MSM_PIL_LPASS_QDSP6V5=n
CONFIG_MSM_PIL_VENUS=n
EOF
        # Release-only: also strip QSEECOM (TEE communicator surface with
        # no bare-kern client).  Dev retains it (=y) so TEE experiments
        # stay possible on the bench; see docs/design.md §10.
        if [ "$VARIANT" = "release" ]; then
            echo "CONFIG_QSEECOM=n" >> "$PROFDIR/keep-bare.list"
        fi
        export KERNEL_OUT="$KERNEL_OUT_BARE"
        export KEEPLISTS="$PROFDIR/keep-bare.list"
        # Dev/release kernel deltas: the wipe, plus QSEECOM (release
        # only, above).  Clock debugfs stays compiled in (CONFIG_DEBUG_FS) in both;
        # release simply never mounts debugfs (see bare_init.c), so the
        # hierarchy is unreachable there.
        if [ "${KERN_BARE_WIPE:-0}" = "1" ]; then
            bash scripts/build-kernel.sh
        else
            bash scripts/build-kernel.sh --no-wipe
        fi
    fi
fi
KERNEL_IMG="$KERNEL_OUT_BARE/arch/arm/boot/zImage-dtb"
[ -f "$KERNEL_IMG" ] || { echo "no bare kernel at $KERNEL_IMG (unset SKIP_KERNEL)" >&2; exit 1; }
grep -q '^CONFIG_DEVTMPFS=y' "$KERNEL_OUT_BARE/.config" || {
    echo "!! bare kernel lacks CONFIG_DEVTMPFS=y" >&2; exit 1; }
if [ "$KERNEL_KIND" = "mainline" ]; then
    for sym in CONFIG_VIDEO_IMX179 CONFIG_VIDEO_DW9714 CONFIG_EEPROM_AT24 CONFIG_NFC_BCM2079X; do
        grep -q "^$sym=y" "$KERNEL_OUT_BARE/.config" || {
            echo "!! mainline bare kernel lacks $sym=y" >&2; exit 1; }
    done
    if [ "$VARIANT" = "release" ]; then
        for sym in CONFIG_QCOM_RAM_WIPE CONFIG_QCOM_RAM_WIPE_ON_POWEROFF CONFIG_SYSCON_REBOOT_MODE; do
            grep -q "^$sym=y" "$KERNEL_OUT_BARE/.config" || {
                echo "!! mainline release kernel lacks $sym=y" >&2; exit 1; }
        done
    fi
    if [ "$VARIANT" = "release" ]; then
        echo "bare kernel: mainline (release; early-boot wipe enabled)"
    else
        echo "bare kernel: mainline (dev; early-boot wipe enabled)"
    fi
else
    # Bare-only PIL strip (see keep-bare.list generation above).  Guard
    # against SKIP_KERNEL=1 reusing a kernel built before this strip.
    grep -q '^# CONFIG_MSM_PIL_LPASS_QDSP6V5 is not set' "$KERNEL_OUT_BARE/.config" &&
    grep -q '^# CONFIG_MSM_PIL_VENUS is not set' "$KERNEL_OUT_BARE/.config" || {
        echo "!! bare kernel does not have LPASS/VENUS stripped (rebuild without SKIP_KERNEL=1)" >&2; exit 1; }
    if [ "${KERN_BARE_WIPE:-0}" = "1" ]; then
        grep -q '^CONFIG_MEMORY_WIPE=y' "$KERNEL_OUT_BARE/.config" &&
        grep -q '^CONFIG_MEMORY_WIPE_ON_POWEROFF=y' "$KERNEL_OUT_BARE/.config" || {
            echo "!! KERN_BARE_WIPE=1 but the power-off wipe is not enabled" >&2; exit 1; }
        echo "bare kernel: power-off wipe ENABLED (release)"
        # Release-only QSEECOM strip must be present in .config (guard
        # against SKIP_KERNEL=1 reusing a dev/other kernel).
        grep -q '^# CONFIG_QSEECOM is not set' "$KERNEL_OUT_BARE/.config" || {
            echo "!! release bare kernel does not have QSEECOM stripped (rebuild without SKIP_KERNEL=1)" >&2; exit 1; }
    else
        if grep -q '^CONFIG_MEMORY_WIPE=y' "$KERNEL_OUT_BARE/.config"; then
            echo "!! bare kernel unexpectedly has CONFIG_MEMORY_WIPE=y (dev build expected; set KERN_BARE_WIPE=1 for release)" >&2; exit 1
        fi
    fi
fi

if [ "${SKIP_KERN:-0}" != "1" ]; then
    export MBEDTLS_ROOT="${MBEDTLS_ROOT:-$KERN_NEXUS_DEPS/mbedtls-armhf}"
    export ZLIB_ROOT="${ZLIB_ROOT:-$KERN_NEXUS_DEPS/zlib-armhf}"
    BARE_CMAKE_ARGS=(
        -S components/nexus5 -B "$BUILD_DIR"
        -DCMAKE_TOOLCHAIN_FILE="$ROOT/components/nexus5/toolchain-armhf.cmake"
        -DCMAKE_BUILD_TYPE=Release
        -DMBEDTLS_ROOT="$MBEDTLS_ROOT"
        -DZLIB_ROOT="$ZLIB_ROOT"
        -DKERN_CAMERA_IN_PROCESS=ON
        -DKERN_BARE_INIT=ON
        -DKERN_BARE_SHELL="${KERN_BARE_SHELL:-ON}"
        -DKERN_DEV_FILES="${KERN_DEV_FILES:-ON}"
        -DKERN_CAM_VERBOSE="${KERN_CAM_VERBOSE:-OFF}"
    )
    [ "$KERNEL_KIND" = "mainline" ] && BARE_CMAKE_ARGS+=(-DKERN_CAM_MAINLINE=ON)
    cmake "${BARE_CMAKE_ARGS[@]}"
    cmake --build "$BUILD_DIR" -j"${JOBS:-$(nproc)}"
    cp -f "$BUILD_DIR/kern-nexus" "$KERN_BIN_BARE"
    cp -f "$BUILD_DIR/reboot-bootloader" "$KERN_NEXUS_BUILD/reboot-bootloader" 2>/dev/null || true
fi
[ -x "$KERN_BIN_BARE" ] || { echo "no bare kern binary at $KERN_BIN_BARE (unset SKIP_KERN)" >&2; exit 1; }

# Minimal initramfs: kern as /init, the CPP firmware where the kernel's
# firmware loader looks (/lib/firmware in the rootfs), empty mountpoints,
# and the few static nodes the kernel/console needs before PID 1 mounts
# devtmpfs.  cpio is written with the kernel's own gen_init_cpio so the
# device-node entries need no root privileges on the host.
mkdir -p "$WORK"
if [ ! -x "$WORK/gen_init_cpio" ]; then
    GEN_TREE="${KERNEL_MAINLINE_TREE:-$ROOT/linux}"
    [ -f "$GEN_TREE/usr/gen_init_cpio.c" ] || GEN_TREE="$ROOT/linux"
    gcc -O2 -o "$WORK/gen_init_cpio" "$GEN_TREE/usr/gen_init_cpio.c"
fi
LIST="$WORK/initramfs.list"
cat > "$LIST" <<EOF
dir /proc 755 0 0
dir /sys 755 0 0
dir /dev 755 0 0
nod /dev/console 600 0 0 c 5 1
nod /dev/null 666 0 0 c 1 3
nod /dev/zero 666 0 0 c 1 5
nod /dev/urandom 666 0 0 c 1 9
nod /dev/kmsg 666 0 0 c 1 11
dir /data 755 0 0
dir /data/kern 700 0 0
dir /data/local 755 0 0
dir /data/local/tmp 755 0 0
dir /tmp 755 0 0
dir /tmp/kern 700 0 0
dir /lib 755 0 0
dir /lib/firmware 755 0 0
file /init $KERN_BIN_BARE 755 0 0
file /lib/firmware/cpp_firmware_v1_2_0.fw $FW_SRC 644 0 0
EOF
# Static busybox (scripts/build-busybox.sh) as /bin/sh for the native
# shell's `sh` command (dev/shell builds).  Release (KERN_BARE_SHELL=OFF)
# ships no shell and no /bin applets -- only /sbin/busybox with the
# mkfs.ext2 symlink plus the static e2fsck as fsck.ext2, invoked with
# fixed argv by PID1 (BCB --wipe_data reformat) and by kern's Check
# Flash flow (user tap in Device Settings > Security; no shell, no
# user-supplied arguments).  Busybox has no ext2 fsck applet.
BUSYBOX_BIN="$KERN_NEXUS_BUILD/busybox-armhf"
FSCK_BIN="$KERN_NEXUS_BUILD/fsck-armhf"
if [ "${KERN_BARE_BUSYBOX:-1}" = "1" ] && [ ! -x "$FSCK_BIN" ]; then
    bash "$ROOT/scripts/build-fsck.sh"
fi
if [ "${KERN_BARE_BUSYBOX:-1}" = "1" ]; then
    [ -x "$BUSYBOX_BIN" ] || bash scripts/build-busybox.sh
    if [ -x "$BUSYBOX_BIN" ]; then
        if [ "${KERN_BARE_SHELL:-ON}" != "OFF" ]; then
            {
                echo "dir /bin 755 0 0"
                echo "dir /root 700 0 0"
                echo "file /bin/busybox $BUSYBOX_BIN 755 0 0"
                echo "slink /bin/sh busybox 777 0 0"
                if [ -x "$KERN_NEXUS_BUILD/reboot-bootloader" ]; then
                    echo "file /bin/reboot-bootloader $KERN_NEXUS_BUILD/reboot-bootloader 755 0 0"
                fi
                for app in ls cat echo mount umount mkdir rm cp mv ln touch chmod \
                           dmesg ps free sync kill killall pidof id uname sleep \
                           hexdump md5sum sha256sum base64 hostname reboot poweroff halt \
                           grep dd head tail od sed awk xargs find stat du df wc \
                           timeout truncate uptime sysctl top vi tar gunzip unzip \
                           cpio hexedit i2cget i2cset devmem setsid seq yes mkfs.ext2 \
                           gzip zcat bzip2 bunzip2 bzcat xz unxz lzma unlzma xzcat lzcat \
                           hd strings stty tty clear reset less more tee cmp diff env \
                           printenv whoami which readlink realpath basename dirname expr \
                           sort split tac uniq cut paste comm sha1sum sha512sum cksum \
                           chown chgrp mknod mkfifo mktemp rmdir unlink usleep date \
                           flock watchdog pgrep pkill mountpoint getopt lsusb blkid \
                           fallocate fstrim test true false printf rx; do
                    echo "slink /bin/$app busybox 777 0 0"
                done
                if [ -x "$FSCK_BIN" ]; then
                    echo "file /bin/fsck.ext2 $FSCK_BIN 755 0 0"
                fi
            } >> "$LIST"
            echo "bare image: busybox included ($BUSYBOX_BIN)"
        else
            {
                echo "dir /sbin 755 0 0"
                echo "file /sbin/busybox $BUSYBOX_BIN 755 0 0"
                echo "slink /sbin/mkfs.ext2 busybox 777 0 0"
                if [ -x "$FSCK_BIN" ]; then
                    echo "file /sbin/fsck.ext2 $FSCK_BIN 755 0 0"
                fi
            } >> "$LIST"
            echo "bare image: busybox mkfs/fsck-only included (BCB wipe reformat, Check Flash)"
        fi
    fi
fi

# /kern_manifest for Settings > Security > Analyze Device: kernel
# section, kern binary, and camera firmware hashes, in that order
# (device_verify.c read_manifest).  Without it the running-source
# check can never match.  The kernel hash is over the zImage-dtb file
# bytes, which bootimg.py stores verbatim as the kernel section.
{
    sha256sum "$KERNEL_IMG" | cut -d' ' -f1
    sha256sum "$KERN_BIN_BARE" | cut -d' ' -f1
    sha256sum "$FW_SRC" | cut -d' ' -f1
} > "$WORK/kern_manifest"
echo "file /kern_manifest $WORK/kern_manifest 444 0 0" >> "$LIST"

"$WORK/gen_init_cpio" "$LIST" | gzip -9 > "$WORK/ramdisk.cpio.gz"

# Pack with the template's header verbatim (load addresses, page size,
# and its cmdline — which already carries console=ttyHSL0,115200,n8).
# Experiment knobs ride along appended to that cmdline:
#   KERN_BARE_AUTOSTART=1     skip the Vol+ gate (dev fastboot cycles)
#   KERN_BARE_PERSIST=cache|userdata|ramfs   /data backing (default cache)
#   KERN_BARE_GATE_MS=<n>     Vol+ window override (default 8000)
BARE_EXTRA_CMDLINE="kern_bare.persist=${KERN_BARE_PERSIST:-cache}"
[ "${KERN_BARE_AUTOSTART:-0}" = "1" ] && BARE_EXTRA_CMDLINE="$BARE_EXTRA_CMDLINE kern_bare.autostart=1"
[ -n "${KERN_BARE_GATE_MS:-}" ] && BARE_EXTRA_CMDLINE="$BARE_EXTRA_CMDLINE kern_bare.gate_ms=$KERN_BARE_GATE_MS"
echo "bare cmdline extra: $BARE_EXTRA_CMDLINE"
if [ "$KERNEL_KIND" = "mainline" ]; then
    # The TWRP template cmdline is the 3.4 one (ttyHSL0, maxcpus=2); the
    # mainline port uses ttyMSM0 with earlycon and all four CPUs.
    export BOOT_CMDLINE="console=ttyMSM0,115200n8 earlycon androidboot.hardware=hammerhead loop.max_part=7 loglevel=7"
else
    unset BOOT_CMDLINE || true
fi
EXTRA_CMDLINE="$BARE_EXTRA_CMDLINE" \
RAMDISK="$WORK/ramdisk.cpio.gz" \
    bash scripts/make-boot-image.sh \
    "$ROOT/artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img" \
    "$KERNEL_IMG" "$OUT"

if [ "$PUBLISH" = "1" ]; then
    source "$ROOT/scripts/publish-lib.sh"
    if [ "$KERNEL_KIND" = "mainline" ]; then
        publish_image "bare-mainline-$VARIANT" "$OUT"
    else
        publish_image "bare-$VARIANT" "$OUT"
    fi
else
    sha256sum "$OUT"
    echo "bare image: $OUT"
fi
if [ "$VARIANT" = "release" ]; then
    echo "install with: fastboot flash recovery $OUT   (or fastboot boot to test)"
else
    echo "boot with:  fastboot boot $OUT   (never flash)"
fi
