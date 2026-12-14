# Shared build locations for kern-nexus.
#
# KERN_NEXUS_TMP is the caller-selected target root (system /tmp by
# default, or a project-local directory).  All generated output is
# localized below it in exactly three roots:
#
#   $KERN_NEXUS_TMP/artifacts/build
#   $KERN_NEXUS_TMP/artifacts/deps
#   $KERN_NEXUS_TMP/artifacts/tests
#
# Other entries below $KERN_NEXUS_TMP/artifacts (downloads/, devtools/,
# published images, README.md, ...) belong to that target directory's
# artifact store and are preserved by --clean.
#
# A caller may override an individual generated root with
# KERN_NEXUS_BUILD, KERN_NEXUS_DEPS or KERN_NEXUS_TESTS.  Such overrides
# become the cleanable roots; kern_clean_target still refuses paths
# outside them.  Example project-local use:
#   KERN_NEXUS_TMP="$PWD/.kn-build" bash scripts/build-all.sh --clean

KERN_NEXUS_TMP="${KERN_NEXUS_TMP:-${TMPDIR:-/tmp}/kern-nexus}"
KERN_NEXUS_ARTIFACTS="${KERN_NEXUS_ARTIFACTS:-$KERN_NEXUS_TMP/artifacts}"
KERN_NEXUS_BUILD="${KERN_NEXUS_BUILD:-$KERN_NEXUS_ARTIFACTS/build}"
KERN_NEXUS_DEPS="${KERN_NEXUS_DEPS:-$KERN_NEXUS_ARTIFACTS/deps}"
KERN_NEXUS_TESTS="${KERN_NEXUS_TESTS:-$KERN_NEXUS_ARTIFACTS/tests}"

export KERN_NEXUS_TMP KERN_NEXUS_ARTIFACTS KERN_NEXUS_BUILD KERN_NEXUS_DEPS KERN_NEXUS_TESTS

mkdir -p "$KERN_NEXUS_BUILD" "$KERN_NEXUS_DEPS" "$KERN_NEXUS_TESTS"

# kern_clean_target <path>... — remove build trees for --clean flags.
# Refuses anything that is not strictly inside the three generated
# roots.  Full clean operations use kern_clean_generated_roots, which
# removes and recreates exactly those roots and preserves siblings.
kern_clean_target() {
    local p
    for p in "$@"; do
        case "$p" in
            "$KERN_NEXUS_BUILD"/* | "$KERN_NEXUS_DEPS"/* | "$KERN_NEXUS_TESTS"/*)
                echo "clean: removing $p"
                rm -rf -- "$p"
                ;;
            *)
                echo "clean: refusing to remove outside generated roots: $p" >&2
                return 1
                ;;
        esac
    done
}

# Remove and recreate exactly the generated build/deps/tests roots.
# Nothing else below the selected target's artifacts/ directory is
# touched.  The roots themselves are handled only through this helper;
# kern_clean_target intentionally rejects the roots themselves.
kern_clean_generated_roots() {
    local root
    for root in "$KERN_NEXUS_BUILD" "$KERN_NEXUS_DEPS" "$KERN_NEXUS_TESTS"; do
        echo "clean: removing $root"
        rm -rf -- "$root"
    done
    mkdir -p "$KERN_NEXUS_BUILD" "$KERN_NEXUS_DEPS" "$KERN_NEXUS_TESTS"
}
