#!/usr/bin/env bash
# Everything from source: dependencies, kern, camd, host tests, the bare
# dev+release images and the simulator.  This is the reproducibility
# check; build products go under $KERN_NEXUS_BUILD and the finished
# images/binary publish to artifacts/.
#
#   bash scripts/build-all.sh [--recovery] [--clean]
#
#   --clean  wipe $KERN_NEXUS_BUILD and $KERN_NEXUS_DEPS first (the
#            roots from scripts/env.sh; default under /tmp/kern-nexus),
#            for a from-source rebuild without manual rm.  Published
#            images in artifacts/ and tarballs in artifacts/downloads/
#            are NOT removed.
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
for arg in "$@"; do
    case "$arg" in
        --recovery) RECOVERY=1 ;;
        --clean) CLEAN=1 ;;
        -h|--help)
            sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "build-all: unknown argument '$arg'" >&2; exit 2 ;;
    esac
done

if [ "$CLEAN" = "1" ]; then
    # Whole build+deps roots (guarded to stay under $KERN_NEXUS_TMP,
    # which env.sh derives; artifacts/ in the checkout is untouched).
    case "$KERN_NEXUS_BUILD" in
        "$KERN_NEXUS_TMP"/*) rm -rf -- "$KERN_NEXUS_BUILD" "$KERN_NEXUS_DEPS" ;;
        *) echo "build-all: refusing --clean outside KERN_NEXUS_TMP: $KERN_NEXUS_BUILD" >&2; exit 2 ;;
    esac
    mkdir -p "$KERN_NEXUS_BUILD" "$KERN_NEXUS_DEPS"
    echo "clean: wiped $KERN_NEXUS_BUILD and $KERN_NEXUS_DEPS"
fi

bash scripts/build-mbedtls.sh
bash scripts/build-mbedtls-host.sh   # pinned 3.6.7 for host core/bip138 tests
bash scripts/build-zlib.sh
bash scripts/build-kern.sh
bash scripts/build-camd.sh

# Host suites.  The bip138/core suites need host mbedTLS; they are
# skipped on a machine without it, with a message.
bash scripts/test.sh

# Bare images (shipping form): dev (no-wipe kernel, shell) and release
# (wipe kernel, sealed).  Each builds/verifies its ko-bare kernel.
bash scripts/build-image-bare.sh --dev
bash scripts/build-image-bare.sh --release

if [ "$RECOVERY" = "1" ]; then
    # Deprecated TWRP-context dev image, on request only.
    bash scripts/build-image-recovery.sh --dev
fi

bash scripts/build-simulator.sh

echo "done:"
echo "  artifacts/kern-nexus-bare-dev.img (published)"
echo "  artifacts/kern-nexus-bare-release.img (published)"
echo "  artifacts/kern_simulator (published)"
if [ "$RECOVERY" = "1" ]; then
    echo "  artifacts/kern-nexus-recovery-dev.img (published)"
fi
