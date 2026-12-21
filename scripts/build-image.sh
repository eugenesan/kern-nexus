#!/usr/bin/env bash
# Build a bare-init boot image: kern (with in-process camd) as /init in a
# minimal initramfs on the selected kernel.  No TWRP, no userspace at all
# — kern-as-PID1 mounts proc/sysfs/devtmpfs itself (see
# components/nexus5/bare_init.c and docs/design.md).  Packed directly by
# scripts/bootimg.py with the measured hammerhead header defaults.
#
#   bash scripts/build-image.sh [--dev|--release] [--kernel 3.4|6.16|7.3]
#                                    [--autostart] [--no-busybox] [--no-autostart]
#                                    [--no-publish] [--clean]
#
#   --kernel 3.4|6.16|7.3 (or branch name)  kernel to build and boot
#                          (default 7.3, or KERN_KERNEL; 7.3 is the main
#                          working kernel).  All kernels live in the
#                          shared ../linux tree (KERNEL_TREE) on their
#                          branch (airgap-cam-wipe /
#                          qcom-msm8974-6.16.y-wipe /
#                          qcom-msm8974-7.3.y-wipe).  6.16/7.3 build
#                          with scripts/build-kernel.sh (V4L2 camera
#                          backend, components/nexus5/kernel-configs/);
#                          3.4 uses the same builder (CPP firmware included).
#                          Every kernel publishes
#                          kern-nexus-bare-<kind>-{dev,release}.img plus a
#                          sidecar .manifest (sha256, fingerprint, pack args).
#   --clean  wipe this variant's kernel out dir, kern build dir,
#            ramdisk work dir and the dep installs/libs (mbedTLS,
#            zlib, busybox, fsck) under $KERN_NEXUS_BUILD/$KERN_NEXUS_DEPS
#            first, then build from source.  Deps are rebuilt by the
#            dep scripts (cached tarballs in artifacts/downloads/).
#            Sibling entries below the target's artifacts/ directory
#            are preserved.
#
#   --dev      shell + busybox, 3.4 no-wipe / 6.16+7.3 early-wipe kernel
#              (default) -> artifacts/kern-nexus-bare-<kind>-dev.img(+.manifest)
#   --release  no shell, no busybox, wipe-enabled kernel
#              -> artifacts/kern-nexus-bare-<kind>-release.img(+.manifest)
#   --autostart  skip the Vol+ gate (dev default; --no-autostart re-enables)
#   --no-publish build only into $KERN_NEXUS_BUILD/boot-kern-bare-<kind>-{dev,release}.img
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
KERNEL_KIND="${KERN_KERNEL:-7.3}"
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
        *) echo "build-image: unknown argument '$arg'" >&2; usage >&2; exit 2 ;;
    esac
    shift
done
# Shared normalization from scripts/env.sh; build-kernel.sh validates the
# shared tree branch/cleanliness when SKIP_KERNEL is unset.
kernel_kind_normalize "$KERNEL_KIND" || exit 2
export KERNEL_BRANCH
if [ "$VARIANT" = "release" ]; then
    if [ "${KERN_BARE_AUTOSTART:-0}" = "1" ]; then
        echo "build-image: --autostart conflicts with --release" >&2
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
# Every kernel uses the same -<kind> suffix everywhere so build trees
# never reuse each other's kernel/kern binary or image by accident.
KSUFFIX="-$KERNEL_KIND"
PUBLISH_NAME="bare-$KERNEL_KIND-$VARIANT"
KERNEL_OUT_BARE="${KERNEL_OUT_BARE:-$KERN_NEXUS_BUILD/ko-bare$KSUFFIX}"
BUILD_DIR="${BARE_BUILD_DIR:-$KERN_NEXUS_BUILD/nexus5-bare$KSUFFIX}"
KERN_BIN_BARE="$KERN_NEXUS_BUILD/kern-nexus-bare$KSUFFIX"
WORK="$KERN_NEXUS_BUILD/bare-rd$KSUFFIX"
OUT="$KERN_NEXUS_BUILD/boot-kern-bare$KSUFFIX-${VARIANT}.img"
MANIFEST="$OUT.manifest"

export MBEDTLS_ROOT="${MBEDTLS_ROOT:-$KERN_NEXUS_DEPS/mbedtls-armhf}"
export ZLIB_ROOT="${ZLIB_ROOT:-$KERN_NEXUS_DEPS/zlib-armhf}"
DEPS_ARGS=(--only arm)
if [ "$CLEAN" = "1" ]; then
    if [ "${SKIP_KERNEL:-0}" = "1" ] || [ "${SKIP_KERN:-0}" = "1" ]; then
        echo "build-image: --clean conflicts with SKIP_KERNEL/SKIP_KERN (unsetting both)" >&2
        SKIP_KERNEL=0; SKIP_KERN=0
    fi
    # Variant kernel + kern build + ramdisk scratch and busybox/fsck
    # sources; ARM mbedTLS/zlib are cleaned by build-deps --clean below.
    kern_clean_target "$KERNEL_OUT_BARE" "$BUILD_DIR" "$WORK" \
        "$KERN_NEXUS_BUILD/busybox-armhf" "$KERN_NEXUS_BUILD/fsck-armhf" \
        "$KERN_NEXUS_BUILD/busybox-src" "$KERN_NEXUS_BUILD/e2fsprogs-src" \
        "$KERN_BIN_BARE" "$OUT"
    DEPS_ARGS+=(--clean)
fi
# Independent build: ensure the ARM mbedTLS/zlib installs this image
# consumes exist (incremental; --clean rebuilds them).
bash "$ROOT/scripts/build-deps.sh" "${DEPS_ARGS[@]}"

if [ "$KERNEL_KIND" = "3.4" ]; then
    [ -f "$FW_SRC" ] || { echo "no CPP firmware at $FW_SRC" >&2; exit 1; }
fi

if [ "${SKIP_KERNEL:-0}" != "1" ]; then
    export KERNEL_OUT="$KERNEL_OUT_BARE"
    export KERNEL_TREE
    if [ "$KERNEL_KIND" = "3.4" ]; then
        if [ "${KERN_BARE_WIPE:-0}" = "1" ]; then
            bash scripts/build-kernel.sh --kernel 3.4 --wipe
        else
            bash scripts/build-kernel.sh --kernel 3.4 --no-wipe
        fi
    else
        bash scripts/build-kernel.sh --kernel "$KERNEL_KIND"
    fi
fi
KERNEL_IMG="$KERNEL_OUT_BARE/arch/arm/boot/zImage-dtb"
[ -f "$KERNEL_IMG" ] || { echo "no bare kernel at $KERNEL_IMG (unset SKIP_KERNEL)" >&2; exit 1; }
echo "bare kernel: $KERNEL_KIND ($VARIANT)"

if [ "${SKIP_KERN:-0}" != "1" ]; then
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
    [ "$KERNEL_KIND" != "3.4" ] && BARE_CMAKE_ARGS+=(-DKERN_CAM_V4L2=ON)
    cmake "${BARE_CMAKE_ARGS[@]}"
    cmake --build "$BUILD_DIR" -j"${JOBS:-$(nproc)}"
    cp -f "$BUILD_DIR/kern-nexus" "$KERN_BIN_BARE"
    cp -f "$BUILD_DIR/reboot-bootloader" "$KERN_NEXUS_BUILD/reboot-bootloader" 2>/dev/null || true
fi
[ -x "$KERN_BIN_BARE" ] || { echo "no bare kern binary at $KERN_BIN_BARE (unset SKIP_KERN)" >&2; exit 1; }

# Minimal initramfs: kern as /init, (3.4 only) the CPP firmware where the
# kernel's firmware loader looks (/lib/firmware in the rootfs), empty
# mountpoints, and the few static nodes the kernel/console needs before
# PID 1 mounts devtmpfs.  cpio is written with the kernel's own
# gen_init_cpio so the device-node entries need no root privileges on the
# host.
mkdir -p "$WORK"
if [ ! -x "$WORK/gen_init_cpio" ]; then
    GEN_TREE="${KERNEL_TREE:-$ROOT/../linux}"
    [ -f "$GEN_TREE/usr/gen_init_cpio.c" ] || {
        echo "no gen_init_cpio.c in $GEN_TREE (set KERNEL_TREE to the shared ../linux checkout)" >&2; exit 1; }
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
EOF
if [ "$KERNEL_KIND" != "3.4" ]; then
    # 6.16/7.3 camera is raw CAMSS/camd: no downstream CPP firmware.
    echo "bare firmware: none ($KERNEL_KIND CAMSS raw path, no CPP firmware)"
else
    echo "file /lib/firmware/cpp_firmware_v1_2_0.fw $FW_SRC 644 0 0" >> "$LIST"
    echo "bare firmware: CPP firmware included ($FW_SRC)"
fi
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
                           cpio hexedit i2cget i2cset devmem setsid seq yes rx sx mkfs.ext2 \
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

"$WORK/gen_init_cpio" "$LIST" | gzip -9 > "$WORK/ramdisk.cpio.gz"

# Pack via bootimg.py's measured hammerhead header defaults (load addresses,
# page size, 3.4 cmdline) or an explicit 6.16/7.3 cmdline.
# Experiment knobs ride along appended to that cmdline:
#   KERN_BARE_AUTOSTART=1     skip the Vol+ gate (dev fastboot cycles)
#   KERN_BARE_PERSIST=cache|userdata|ramfs   /data backing (default cache)
#   KERN_BARE_GATE_MS=<n>     Vol+ window override (default 8000)
BARE_EXTRA_CMDLINE="kern_bare.persist=${KERN_BARE_PERSIST:-cache}"
[ "${KERN_BARE_AUTOSTART:-0}" = "1" ] && BARE_EXTRA_CMDLINE="$BARE_EXTRA_CMDLINE kern_bare.autostart=1"
[ -n "${KERN_BARE_GATE_MS:-}" ] && BARE_EXTRA_CMDLINE="$BARE_EXTRA_CMDLINE kern_bare.gate_ms=$KERN_BARE_GATE_MS"
echo "bare cmdline extra: $BARE_EXTRA_CMDLINE"
PACK_ARGS=(--extra-cmdline "$BARE_EXTRA_CMDLINE")
if [ "$KERNEL_KIND" != "3.4" ]; then
    # The 3.4 default cmdline in bootimg.py is ttyHSL0/maxcpus=2; the
    # 6.16/7.3 kernels use ttyMSM0 with earlycon and all four CPUs.
    PACK_ARGS+=(--cmdline "console=ttyMSM0,115200n8 earlycon androidboot.hardware=hammerhead loop.max_part=7 loglevel=7")
fi
python3 "$ROOT/scripts/bootimg.py" pack \
    "$KERNEL_IMG" "$WORK/ramdisk.cpio.gz" "$OUT" "${PACK_ARGS[@]}"

# hammerhead's boot partition is 0x1600000 bytes.  A bundled ramdisk is
# close to that limit; fail here rather than producing an image that
# cannot be flashed.
image_size=$(stat -c %s "$OUT")
MAX_SIZE=${MAX_SIZE:-23068672}
if [ "$image_size" -gt "$MAX_SIZE" ]; then
    echo "!! boot image is larger than the boot partition ($MAX_SIZE bytes)" >&2
    exit 1
fi
# Sidecar manifest: image hash, build fingerprint and pack arguments.
# The image fingerprint block (file/layout/logical SHA-256 + 4 BIP39
# words) matches Analyze Device.
{
    echo "image: $(basename "$OUT")"
    echo "kernel: $KERNEL_KIND"
    echo "variant: $VARIANT"
    echo "sha256: $(sha256sum "$OUT" | cut -d" " -f1)"
    printf "pack_args:"
    for _arg in "${PACK_ARGS[@]}"; do
        printf " '%s'" "$_arg"
    done
    printf "\n"
    python3 "$ROOT/scripts/image-fingerprint.py" "$OUT"
} > "$MANIFEST"
python3 "$ROOT/scripts/image-fingerprint.py" "$OUT"

# publish_image <name> <src-img>: copy the fresh image (and its sidecar
# .manifest) to fixed artifact names artifacts/kern-nexus-<name>.img*,
# overwriting previous files (no rotation/archiving; identical
# re-publish is a no-op).  Build products stay under
# $KERN_NEXUS_BUILD; only this final copy lands in the checkout's
# gitignored artifacts/.
publish_image() {
    local name="$1" src="$2"
    local dest_dir="$ROOT/artifacts"
    local dest="$dest_dir/kern-nexus-${name}.img"
    local src_manifest="${src}.manifest"
    local dest_manifest="${dest}.manifest"
    [ -f "$src" ] || { echo "publish: no image at $src" >&2; return 1; }
    mkdir -p "$dest_dir"
    if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
        echo "publish: artifacts/kern-nexus-${name}.img already current"
    else
        cp -f "$src" "$dest"
        echo "publish: artifacts/kern-nexus-${name}.img"
        sha256sum "$dest"
    fi
    if [ -f "$src_manifest" ]; then
        if [ -f "$dest_manifest" ] && cmp -s "$src_manifest" "$dest_manifest"; then
            echo "publish: artifacts/kern-nexus-${name}.img.manifest already current"
        else
            cp -f "$src_manifest" "$dest_manifest"
            echo "publish: artifacts/kern-nexus-${name}.img.manifest"
        fi
    fi
}

if [ "$PUBLISH" = "1" ]; then
    publish_image "$PUBLISH_NAME" "$OUT"
else
    sha256sum "$OUT"
    echo "bare image: $OUT"
    echo "manifest:   $MANIFEST"
fi
if [ "$VARIANT" = "release" ]; then
    echo "install with: fastboot flash recovery $OUT   (or fastboot boot to test)"
else
    echo "boot with:  fastboot boot $OUT   (never flash)"
fi
