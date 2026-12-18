#!/usr/bin/env bash
# Everything from source: dependencies, kern, camd, host tests, the bare
# dev+release images and the simulator.  This is the reproducibility
# check; build products go under $KERN_NEXUS_BUILD and the finished
# images/binary publish to artifacts/.
#
#   bash scripts/build-all.sh [--kernel 3.4|6.16|7.3] [--recovery] [--clean]
#
#   --kernel 7.3 (default; or KERN_KERNEL)  build the 7.3 bare dev and
#                      release images (release is the recovery-installed
#                      wipe image) with the V4L2 camera backend.  7.3 is
#                      the main working kernel and publishes the
#                      canonical artifacts/kern-nexus-bare-{dev,release}.img.
#   --kernel 6.16    same, publishing kern-nexus-bare-6.16-*.img.
#   --kernel 3.4     build the standalone kern/camd first, then the 3.4
#                      bare pair (publishing kern-nexus-bare-3.4-*.img);
#                      --recovery additionally builds the deprecated
#                      TWRP-context dev image (3.4-only).
#   --clean  remove only artifacts/{build,deps,tests} below the
#            selected KERN_NEXUS_TMP target first, then recreate them.
#            Every sibling below <target>/artifacts (downloads/,
#            devtools/, published images, README.md, ...) is preserved.
#            Generated output is otherwise localized under those roots.
#
# Bare images are the default (shipping) form.  The recovery
# (TWRP-context) dev image is deprecated and builds only with
# --recovery.  The bare kernel(s) are built by build-image-bare.sh
# itself (3.4: no-wipe for --dev, wipe for --release; 6.16/7.3: wipe
# in both variants), config verified either way.  All kernels build
# from the shared ../linux tree (KERNEL_TREE) checked out on the
# selected kernel's branch.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"
source "$ROOT/scripts/kernel-common.sh"

RECOVERY=0
CLEAN=0
KERNEL_KIND="${KERN_KERNEL:-7.3}"
while [ $# -gt 0 ]; do
    arg="$1"
    case "$arg" in
        --recovery) RECOVERY=1 ;;
        --clean) CLEAN=1 ;;
        --kernel) shift; KERNEL_KIND="${1:-}" ;;
        --kernel=*) KERNEL_KIND="${arg#*=}" ;;
        -h|--help)
            awk 'NR==1 {next} /^#/ {sub(/^#[ ]?/,""); print; next} {exit}' "$0"
            exit 0 ;;
        *) echo "build-all: unknown argument '$arg'" >&2; exit 2 ;;
    esac
    shift
done
kernel_kind_normalize "$KERNEL_KIND" || exit 2
if [ "$RECOVERY" = "1" ] && [ "$KERNEL_KIND" != "3.4" ]; then
    echo "build-all: --recovery is 3.4-only (the recovery variant runs on the 3.4 kernel); got --kernel $KERNEL_KIND" >&2
    exit 2
fi

if [ "$CLEAN" = "1" ]; then
    kern_clean_generated_roots
    echo "clean: removed and recreated $KERN_NEXUS_BUILD, $KERN_NEXUS_DEPS and $KERN_NEXUS_TESTS"
fi

bash scripts/build-mbedtls.sh
bash scripts/build-mbedtls-host.sh   # pinned 3.6.7 for host core/bip138 tests
bash scripts/build-zlib.sh
if [ "$KERNEL_KIND" = "3.4" ]; then
    bash scripts/build-kern.sh
    bash scripts/build-camd.sh
fi

# Host suites.  The bip138/core suites need host mbedTLS; they are
# skipped on a machine without it, with a message.
bash scripts/test.sh

# Bare images (shipping form): dev (shell) and release (sealed).
# Each builds/verifies its own ko-bare<kind> kernel.
bash scripts/build-image-bare.sh --dev --kernel "$KERNEL_KIND"
bash scripts/build-image-bare.sh --release --kernel "$KERNEL_KIND"
if [ "$KERNEL_KIND" = "3.4" ] && [ "$RECOVERY" = "1" ]; then
    # Deprecated TWRP-context dev image, on request only.
    bash scripts/build-image-recovery.sh --dev
fi

bash scripts/build-simulator.sh

echo "done:"
if [ "$KERNEL_KIND" = "7.3" ]; then
    echo "  artifacts/kern-nexus-bare-dev.img (published, 7.3)"
    echo "  artifacts/kern-nexus-bare-release.img (published, 7.3)"
else
    echo "  artifacts/kern-nexus-bare-$KERNEL_KIND-dev.img (published)"
    echo "  artifacts/kern-nexus-bare-$KERNEL_KIND-release.img (published)"
fi
echo "  artifacts/kern_simulator (published)"
if [ "$KERNEL_KIND" = "3.4" ] && [ "$RECOVERY" = "1" ]; then
    echo "  artifacts/kern-nexus-recovery-dev.img (published)"
fi
