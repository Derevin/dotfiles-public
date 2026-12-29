#!/usr/bin/env bash
# Park idle host worktrees + the main checkout onto the latest base branch: the
# remote's, or the local one where the remote has none. "Parked" = clean tree with
# no commits beyond the base tip; those fast-forward to latest. Dirty or ahead
# worktrees are left untouched and reported. Neither the main checkout nor a dirty
# worktree affects the exit code — active claude work lives in these trees. An
# AHEAD worktree or a failed fast-forward exits 1, which would hold a dispatch
# pane open.
set -uo pipefail

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] || [ -z "${1:-}" ]; then
    echo "Park idle host worktrees + main checkout onto the latest base branch."
    echo "Usage: park-host-worktrees.sh <repo-root> [base-branch=main]"
    exit 0
fi

ROOT="$1"
BASE="${2:-main}"

cd "$ROOT" || { echo "park: cannot cd $ROOT" >&2; exit 2; }

# Listed before anything moves, so a failure leaves everything in place.
worktrees=$(git worktree list --porcelain) || { echo "park: cannot list worktrees" >&2; exit 2; }

echo "park: fetch origin…"
git fetch --quiet origin 2>/dev/null || echo "  (fetch failed — offline? origin/$BASE may be stale)"

# Main checkout — best-effort, never affects exit code (your work is yours).
mb=$(git symbolic-ref --quiet --short HEAD || echo "(detached)")
if [ -n "$(git status --porcelain)" ]; then
    echo "  main  [$mb]  dirty — left as is"
elif [ "$mb" != "$BASE" ]; then
    echo "  main  [$mb]  not on $BASE — left as is"
elif git merge --ff-only --quiet "origin/$BASE" 2>/dev/null; then
    echo "  main  [$BASE]  → $(git rev-parse --short HEAD)"
else
    echo "  main  [$BASE]  $(git rev-parse --short HEAD) (no ff from origin/$BASE)"
fi

# Not the local base where there is a remote one: it can lag, and labs start at
# the remote's.
TARGET_NAME="origin/$BASE"
if ! TARGET=$(git rev-parse --verify --quiet "refs/remotes/origin/$BASE"); then
    TARGET_NAME="local $BASE"
    TARGET=$(git rev-parse --verify --quiet "$BASE") || { echo "park: no $BASE branch" >&2; exit 2; }
fi
echo "park: target $TARGET_NAME ($(git rev-parse --short "$TARGET"))"

# A worktree parks iff clean and not ahead of the base tip; () body = subshell so
# the cd doesn't leak across iterations.
park_one() (
    cd "$1" || { echo "  ${1##*/}  cannot enter — skipped"; exit 1; }
    name=${1##*/}
    br=$(git symbolic-ref --quiet --short HEAD || echo "(detached)")
    if [ -n "$(git status --porcelain)" ]; then
        echo "  $name  [$br]  dirty — left as is"; exit 0
    fi
    ahead=$(git rev-list --count "$TARGET..HEAD")
    if [ "$ahead" -gt 0 ]; then
        echo "  $name  [$br]  AHEAD $ahead — skipped"; exit 1
    fi
    if err=$(git merge --ff-only --quiet "$TARGET" 2>&1); then
        echo "  $name  [$br]  → $(git rev-parse --short HEAD)"; exit 0
    fi
    echo "  $name  [$br]  ff failed: $(tr -s '[:space:]' ' ' <<< "$err")"; exit 1
)

rc=0
while IFS= read -r line; do
    [[ "$line" == "worktree "* ]] || continue
    wt=${line#worktree }
    [ "$wt" = "$ROOT" ] && continue
    park_one "$wt" || rc=1
done <<< "$worktrees"

exit "$rc"
