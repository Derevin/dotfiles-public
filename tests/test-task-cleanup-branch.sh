#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test task branch cleanup in a scratch repo."
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLEANUP="$SCRIPT_DIR/../scripts/task-cleanup-branch.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" PATH="$TMP/bin:$PATH"
export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com
mkdir -p "$HOME" "$TMP/bin"
git init -q --bare -b main "$TMP/origin"
git clone -q "$TMP/origin" "$TMP/repo" 2>/dev/null
cd "$TMP/repo"
git commit -qm Base --allow-empty
git push -qu origin main
base=$(git rev-parse HEAD)

cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
[[ -n "$PR_STATE" ]] || exit 1
case "$*" in
    *state,headRefOid*) printf '%s\t%s\n' "$PR_STATE" "$PR_HEAD" ;;
    *) exit 2 ;;
esac
STUB
chmod +x "$TMP/bin/gh"
real_git=$(command -v git)
export real_git
cat > "$TMP/bin/git" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == merge-base && "${2:-}" == --is-ancestor &&
    "${3:-}" == "${NO_ANCESTRY_FOR:-}" && "${4:-}" == "$3" ]]; then
    exit 128
fi
exec "$real_git" "$@"
STUB
chmod +x "$TMP/bin/git"

checkout() {
    git checkout -qB feat "$base"
    if [[ "$1" == ahead ]]; then git commit -qm Feature --allow-empty; fi
}

cleanup() {
    rc=0
    out=$(PR_STATE="$1" PR_HEAD="$2" bash "$CLEANUP" 2>&1) || rc=$?
}

branch() { git for-each-ref --format='%(refname:short)' refs/heads/feat; }

checkout ahead
cleanup MERGED "$(git rev-parse HEAD)"
ok "merged head can be deleted" "$rc:$(branch)" "0:"

checkout ahead
cleanup OPEN "$(git rev-parse HEAD)"
ok "open PR keeps the branch" "$rc:$(branch)" "1:feat"

checkout base
cleanup '' ''
ok "without a PR, a tip on the base can be deleted" "$rc:$(branch)" "0:"

checkout ahead
cleanup '' ''
ok "without a PR, an unmerged tip is kept" "$rc:$(branch)" "1:feat"

checkout ahead
head=$(git rev-parse HEAD)
git commit -qm Follow-up --allow-empty
tip=$(git rev-parse HEAD)
cleanup MERGED "$head"
ok "a follow-up commit keeps the branch" "$rc:$(branch)" "1:feat"
ok "refusal gives the PR head and local tip" \
    "$(grep -c "$head.*$tip\|$tip.*$head" <<<"$out")" 1

checkout ahead
tip=$(git rev-parse HEAD)
NO_ANCESTRY_FOR="$tip" cleanup MERGED "$tip"
ok "an exact head match needs no ancestry query" "$rc:$(branch)" "0:"

checkout ahead
git reset -q --hard "$head"
git commit -qm Pushed --allow-empty
pushed=$(git rev-parse HEAD)
git reset -q --hard "$head"
cleanup MERGED "$pushed"
ok "an ancestor of the PR head can be deleted" "$rc:$(branch)" "0:"

checkout base
cleanup MERGED 0123456789012345678901234567890123456789
ok "a tip on the base can be deleted with an unavailable PR head" "$rc:$(branch)" "0:"

report
