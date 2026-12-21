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
# Canonicalize the selected target, including ".", before deriving
# child paths.  Several build scripts change directory and would
# otherwise resolve a relative target in the wrong directory.
# (-m permits a not-yet-created target and resolves symlinks in the
# existing prefix.)
KERN_NEXUS_TMP="$(realpath -m -- "$KERN_NEXUS_TMP")"
# Individual root overrides are used as-is; canonicalize them too so
# kern_clean_target's prefix checks compare like with like.
case "${KERN_NEXUS_ARTIFACTS:-}" in
    "") ;;
    *) KERN_NEXUS_ARTIFACTS="$(realpath -m -- "$KERN_NEXUS_ARTIFACTS")" ;;
esac
KERN_NEXUS_ARTIFACTS="${KERN_NEXUS_ARTIFACTS:-$KERN_NEXUS_TMP/artifacts}"
KERN_NEXUS_BUILD="${KERN_NEXUS_BUILD:-$KERN_NEXUS_ARTIFACTS/build}"
KERN_NEXUS_DEPS="${KERN_NEXUS_DEPS:-$KERN_NEXUS_ARTIFACTS/deps}"
KERN_NEXUS_TESTS="${KERN_NEXUS_TESTS:-$KERN_NEXUS_ARTIFACTS/tests}"
case "${KERN_NEXUS_BUILD:-}" in
    "") ;;
    *) KERN_NEXUS_BUILD="$(realpath -m -- "$KERN_NEXUS_BUILD")" ;;
esac
case "${KERN_NEXUS_DEPS:-}" in
    "") ;;
    *) KERN_NEXUS_DEPS="$(realpath -m -- "$KERN_NEXUS_DEPS")" ;;
esac
case "${KERN_NEXUS_TESTS:-}" in
    "") ;;
    *) KERN_NEXUS_TESTS="$(realpath -m -- "$KERN_NEXUS_TESTS")" ;;
esac

export KERN_NEXUS_TMP KERN_NEXUS_ARTIFACTS KERN_NEXUS_BUILD KERN_NEXUS_DEPS KERN_NEXUS_TESTS

mkdir -p "$KERN_NEXUS_BUILD" "$KERN_NEXUS_DEPS" "$KERN_NEXUS_TESTS"

# Kernel selection (shared by build-kernel.sh, build-image.sh, build-all.sh).
# Kernels are named by version (3.4|6.16|7.3) or branch name.  The single
# source tree is the shared checkout at ../linux (override: KERNEL_TREE);
# kernel_resolve_tree validates that it is a git worktree at exactly the
# selected branch tip with no tracked modifications (KERNEL_ALLOW_DIRTY=1
# overrides).
kernel_kind_normalize() {
    case "${1:-}" in
        3.4|airgap-cam-wipe)
            KERNEL_KIND="3.4"
            KERNEL_BRANCH="airgap-cam-wipe"
            ;;
        6.16|qcom-msm8974-6.16.y-wipe)
            KERNEL_KIND="6.16"
            KERNEL_BRANCH="qcom-msm8974-6.16.y-wipe"
            ;;
        7.3|qcom-msm8974-7.3.y-wipe)
            KERNEL_KIND="7.3"
            KERNEL_BRANCH="qcom-msm8974-7.3.y-wipe"
            ;;
        *)
            echo "kernel: unknown kernel '${1:-}' (want 3.4, 6.16 or 7.3, or their branch names)" >&2
            return 2
            ;;
    esac
}

kernel_resolve_tree() {
    local kind="${1:-}"
    kernel_kind_normalize "$kind" || return 2

    local root="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
    KERNEL_TREE="${KERNEL_TREE:-$root/../linux}"
    [ -f "$KERNEL_TREE/Makefile" ] || {
        echo "kernel: no kernel tree at $KERNEL_TREE (set KERNEL_TREE to the shared ../linux checkout)" >&2
        return 1
    }
    KERNEL_TREE="$(realpath -m -- "$KERNEL_TREE")"

    local top expected actual
    top="$(git -C "$KERNEL_TREE" rev-parse --show-toplevel 2>/dev/null)" || {
        echo "kernel: $KERNEL_TREE is not a git worktree" >&2
        return 1
    }
    KERNEL_TREE="$(realpath -m -- "$top")"

    expected="$(git -C "$KERNEL_TREE" rev-parse --verify "refs/heads/$KERNEL_BRANCH^{commit}" 2>/dev/null)" || {
        echo "kernel: branch $KERNEL_BRANCH not found in $KERNEL_TREE" >&2
        return 1
    }
    actual="$(git -C "$KERNEL_TREE" rev-parse HEAD^{commit})"
    if [ "$actual" != "$expected" ]; then
        echo "kernel: $KERNEL_TREE is not at $KERNEL_BRANCH tip" >&2
        echo "  wanted $KERNEL_BRANCH ($expected)" >&2
        echo "  found  HEAD ($actual)" >&2
        echo "  fix: git -C $KERNEL_TREE switch $KERNEL_BRANCH" >&2
        echo "       (or point KERNEL_TREE at a worktree on that branch)" >&2
        return 1
    fi

    if [ "${KERNEL_ALLOW_DIRTY:-0}" != "1" ] &&
       [ -n "$(git -C "$KERNEL_TREE" status --porcelain --untracked-files=no)" ]; then
        echo "kernel: $KERNEL_TREE has tracked modifications; commit/stash or set KERNEL_ALLOW_DIRTY=1" >&2
        git -C "$KERNEL_TREE" status --short
        return 1
    fi

    export KERNEL_TREE KERNEL_KIND KERNEL_BRANCH
}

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
