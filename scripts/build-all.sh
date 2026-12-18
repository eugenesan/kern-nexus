#!/usr/bin/env bash
# Everything from source: dependencies, kern, camd, host tests, the bare
# dev+release images and the simulator.  This is the reproducibility
# check; build products go under $KERN_NEXUS_BUILD and the finished
# images/binary publish to artifacts/.
#
#   bash scripts/build-all.sh [--kernel 3.4|mainline] [--recovery] [--clean]
#
#   --kernel mainline  build the mainline bare dev and release images
#                      (release is the recovery-installed wipe image) with
#                      the mainline camera backend; default 3.4 builds
#                      both dev and release as before.
#   --clean  remove only artifacts/{build,deps,tests} below the
#            selected KERN_NEXUS_TMP target first, then recreate them.
#            Every sibling below <target>/artifacts (downloads/,
#            devtools/, published images, README.md, ...) is preserved.
#            Generated output is otherwise localized under those roots.
#
# Bare images are the default (shipping) form.  The recovery
# (TWRP-context) dev image is deprecated and builds only with
# --recovery.  The bare kernel(s) are built by build-image-bare.sh
# itself (no-wipe for --dev, wipe for --release, config verified).
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

RECOVERY=0
CLEAN=0
KERNEL_KIND="${KERN_KERNEL:-3.4}"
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
case "$KERNEL_KIND" in
    3.4|mainline) ;;
    *) echo "build-all: --kernel must be 3.4 or mainline (got '$KERNEL_KIND')" >&2; exit 2 ;;
esac

if [ "$CLEAN" = "1" ]; then
    kern_clean_generated_roots
    echo "clean: removed and recreated $KERN_NEXUS_BUILD, $KERN_NEXUS_DEPS and $KERN_NEXUS_TESTS"
fi

bash scripts/build-mbedtls.sh
bash scripts/build-mbedtls-host.sh   # pinned 3.6.7 for host core/bip138 tests
bash scripts/build-zlib.sh
if [ "$KERNEL_KIND" = "mainline" ]; then
    if [ "$RECOVERY" = "1" ]; then
        echo "build-all: --recovery is 3.4-only; ignoring for mainline" >&2
    fi
    bash scripts/build-image-bare.sh --dev --kernel mainline
    bash scripts/build-image-bare.sh --release --kernel mainline
else
    bash scripts/build-kern.sh
    bash scripts/build-camd.sh
fi

# Host suites.  The bip138/core suites need host mbedTLS; they are
# skipped on a machine without it, with a message.
bash scripts/test.sh

if [ "$KERNEL_KIND" != "mainline" ]; then
    # Bare images (shipping form): dev (no-wipe kernel, shell) and release
    # (wipe kernel, sealed).  Each builds/verifies its ko-bare kernel.
    bash scripts/build-image-bare.sh --dev
    bash scripts/build-image-bare.sh --release
    if [ "$RECOVERY" = "1" ]; then
        # Deprecated TWRP-context dev image, on request only.
        bash scripts/build-image-recovery.sh --dev
    fi
fi

bash scripts/build-simulator.sh

echo "done:"
if [ "$KERNEL_KIND" = "mainline" ]; then
    echo "  artifacts/kern-nexus-bare-mainline-dev.img (published)"
    echo "  artifacts/kern-nexus-bare-mainline-release.img (published)"
else
    echo "  artifacts/kern-nexus-bare-dev.img (published)"
    echo "  artifacts/kern-nexus-bare-release.img (published)"
fi
echo "  artifacts/kern_simulator (published)"
if [ "$KERNEL_KIND" != "mainline" ] && [ "$RECOVERY" = "1" ]; then
    echo "  artifacts/kern-nexus-recovery-dev.img (published)"
fi
