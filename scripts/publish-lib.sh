# Sourced by scripts/build-image-recovery.sh and build-image-bare.sh.
#
# publish_image <name> <src-img>
#
# Copies a freshly built boot image to its fixed artifact name
# artifacts/kern-nexus-<name>.img (name is e.g. dev, release,
# bare-dev, bare-release), rotating the previous file unchanged into
# artifacts/<YYYYMMDD-HHMMSS>/ named by its build time.  Re-publishing
# an identical image is a no-op.  Build products themselves stay under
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

    if [ -f "$dest" ]; then
        local stamp dir n=1
        stamp="$(date -d "@$(stat -c %Y "$dest")" +%Y%m%d-%H%M%S)"
        dir="$dest_dir/$stamp"
        while [ -e "$dir/kern-nexus-${name}.img" ]; do
            dir="$dest_dir/$stamp-$n"
            n=$((n + 1))
        done
        mkdir -p "$dir"
        mv "$dest" "$dir/kern-nexus-${name}.img"
        echo "publish: previous kern-nexus-${name}.img -> artifacts/$(basename "$dir")/"
    fi

    # -p preserves the build mtime, which the rotation stamp derives from.
    cp -fp "$src" "$dest"
    echo "publish: artifacts/kern-nexus-${name}.img"
    sha256sum "$dest"
}
