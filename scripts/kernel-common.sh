# Shared kernel-tree selection for kern-nexus build scripts.
#
# Sourced (not executed) by build scripts after ROOT is set and
# scripts/env.sh has been sourced.  Kernels are named by version --
# 3.4, 6.16, 7.3 -- or by branch name.
#
#   kernel_kind_normalize 3.4|6.16|7.3|<branch>
#       -> KERNEL_KIND, KERNEL_BRANCH
#   kernel_resolve_tree <kind>
#       -> KERNEL_TREE (absolute, validated), KERNEL_KIND, KERNEL_BRANCH
#
# The single source tree is the shared checkout at ../linux
# (override: KERNEL_TREE).  The tree must be a git worktree whose
# HEAD is exactly the tip of the branch for the requested kernel;
# tracked modifications are refused (KERNEL_ALLOW_DIRTY=1 overrides).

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

    KERNEL_TREE="${KERNEL_TREE:-$ROOT/../linux}"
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
