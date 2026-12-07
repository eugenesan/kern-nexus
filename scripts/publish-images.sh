#!/usr/bin/env bash
# Publish the latest built boot images to artifacts/ with rotation.
#
#   KERN_NEXUS_BUILD=/tmp/kern-nexus bash scripts/publish-images.sh [STAMP]
#
# Fresh images always live at fixed names in the checkout:
#
#   artifacts/kern-nexus-dev.img      standard audit build (KERN_SEAL=0)
#   artifacts/kern-nexus-release.img  sealed standard build
#
# (Build products themselves stay under $KERN_NEXUS_BUILD; only publishing
# copies the two final images here, and artifacts/ is gitignored except
# for README.md and the TWRP template.)
#
# When a previous pair is present it is first moved, unchanged, to
# artifacts/<STAMP>/kern-nexus-{dev,release}.img, where STAMP defaults to
# the previous dev image's build time (YYYYMMDD-HHMMSS, local time).
# Publishing the identical pair again is a no-op.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env.sh"

SRC_DEV="$KERN_NEXUS_BUILD/boot-kern-standard-release-audit.img"
SRC_REL="$KERN_NEXUS_BUILD/boot-kern-standard-release.img"
DEST_DIR="$ROOT/artifacts"
DEST_DEV="$DEST_DIR/kern-nexus-dev.img"
DEST_REL="$DEST_DIR/kern-nexus-release.img"

[ -f "$SRC_DEV" ] || { echo "no audit image at $SRC_DEV: run scripts/build-image.sh (KERN_SEAL=0)" >&2; exit 1; }
[ -f "$SRC_REL" ] || { echo "no release image at $SRC_REL: run scripts/build-image.sh" >&2; exit 1; }

if [ -f "$DEST_DEV" ] && [ -f "$DEST_REL" ] &&
   cmp -s "$SRC_DEV" "$DEST_DEV" && cmp -s "$SRC_REL" "$DEST_REL"; then
    echo "publish: artifacts/ already hold this pair, nothing to do"
    exit 0
fi

mkdir -p "$DEST_DIR"
if [ -e "$DEST_DEV" ] || [ -e "$DEST_REL" ]; then
    STAMP="${1:-}"
    if [ -z "$STAMP" ]; then
        REF="$DEST_DEV"
        [ -f "$REF" ] || REF="$DEST_REL"
        STAMP="$(date -d "@$(stat -c %Y "$REF")" +%Y%m%d-%H%M%S)"
    fi
    case "$STAMP" in
        *[!0-9-]*|'')
            echo "invalid stamp '$STAMP' (expected YYYYMMDD-HHMMSS)" >&2
            exit 2 ;;
    esac
    ROT="$DEST_DIR/$STAMP"
    n=1
    while [ -e "$ROT" ]; do
        ROT="$DEST_DIR/$STAMP-$n"
        n=$((n + 1))
    done
    mkdir -p "$ROT"
    [ -f "$DEST_DEV" ] && mv "$DEST_DEV" "$ROT/kern-nexus-dev.img"
    [ -f "$DEST_REL" ] && mv "$DEST_REL" "$ROT/kern-nexus-release.img"
    echo "publish: previous pair rotated to artifacts/$STAMP/"
fi

# -p preserves the build mtime, which the rotation stamp above derives from.
cp -fp "$SRC_DEV" "$DEST_DEV"
cp -fp "$SRC_REL" "$DEST_REL"
echo "publish: artifacts/kern-nexus-dev.img      (audit, KERN_SEAL=0)"
echo "publish: artifacts/kern-nexus-release.img  (sealed release)"
sha256sum "$DEST_DEV" "$DEST_REL"
