# Sourced by scripts/build-image-recovery.sh and build-image-bare.sh.
#
# publish_image <name> <src-img>
#
# Copies a freshly built boot image to its fixed artifact name
# artifacts/kern-nexus-<name>.img (name is e.g. dev, release,
# bare-dev, bare-release), overwriting any previous file there --
# previous images are NOT preserved (the old timestamped rotation
# was dropped: it ballooned artifacts/).  Re-publishing an identical
# image is a no-op.  Build products themselves stay under
# $KERN_NEXUS_BUILD; only publishing copies the final image here, and
# artifacts/ is gitignored except README.md and the TWRP template.
publish_image() {
    local name="$1" src="$2"
    local dest_dir="$ROOT/artifacts"
    local dest="$dest_dir/kern-nexus-${name}.img"

    [ -f "$src" ] || { echo "publish: no image at $src" >&2; return 1; }
    mkdir -p "$dest_dir"

    if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
        echo "publish: artifacts/kern-nexus-${name}.img already current"
        return 0
    fi

    cp -f "$src" "$dest"
    echo "publish: artifacts/kern-nexus-${name}.img"
    sha256sum "$dest"
}
