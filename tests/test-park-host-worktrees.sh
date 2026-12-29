#!/usr/bin/env bash
# Tests for park-host-worktrees.sh against real repos: which worktrees move onto
# the base tip, which are left and why, and what the exit code says.
#
# Usage: test-park-host-worktrees.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the park-host-worktrees.sh tests."
    echo "Usage: test-park-host-worktrees.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PARK="$SCRIPT_DIR/../tmux/park-host-worktrees.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1 LC_ALL=C
mkdir -p "$HOME" "$TMP/bin"
git config --global user.email t@t
git config --global user.name T
git config --global init.defaultBranch main

commit() { (cd "$1" && git commit -q --allow-empty -m "$2"); }
head_of() { (cd "$1" && git rev-parse "${2:-HEAD}"); }

# fresh — a checkout one commit behind origin/main, with worktrees started at the
# old tip: "old" and "dirty" untouched since, "ahead" with a commit of its own.
fresh() {
    rm -rf "$TMP/origin.git" "$TMP/other" "$TMP/repo"*
    git init -q --bare "$TMP/origin.git"
    git clone -q "$TMP/origin.git" "$TMP/repo" 2>/dev/null
    REPO="$TMP/repo"
    commit "$REPO" one
    (cd "$REPO" && git push -q -u origin main 2>/dev/null
        for wt in old dirty ahead; do git worktree add -q --detach "$TMP/repo-$wt"; done)
    echo x > "$TMP/repo-dirty/file"
    commit "$TMP/repo-ahead" mine
    git clone -q "$TMP/origin.git" "$TMP/other"
    commit "$TMP/other" two
    (cd "$TMP/other" && git push -q origin main)
    TIP=$(head_of "$TMP/other")
    ONE=$(head_of "$REPO")
}
drop_ahead() { (cd "$REPO" && git worktree remove --force "$TMP/repo-ahead"); }
park() { OUT=$("$PARK" "$REPO" 2>&1); RC=$?; }

fresh
park
ok "a clean worktree behind the base lands on its tip" "$(head_of "$TMP/repo-old")" "$TIP"
ok "a dirty worktree is left and says so" \
    "$(head_of "$TMP/repo-dirty")|$(grep -c 'repo-dirty .*dirty — left as is' <<< "$OUT")" "$ONE|1"
ok "a worktree with its own commit is skipped with the count" "$(grep -c 'repo-ahead .*AHEAD 1 — skipped' <<< "$OUT")" 1
ok "an ahead worktree makes the exit code 1" "$RC" 1
ok "a clean main checkout on the base moves too" "$(head_of "$REPO")" "$TIP"

fresh
drop_ahead
park
ok "a dirty worktree doesn't affect the exit code" "$RC" 0

# The main checkout moves only when clean and on the base, so the local base goes
# stale while labs start at the remote one.
fresh
drop_ahead
echo x > "$REPO/file"
(cd "$REPO" && git fetch -q origin && git worktree add -q --detach "$TMP/repo-new" origin/main)
park
ok "a dirty main checkout stays put and doesn't affect the exit code" "$(head_of "$REPO")|$RC" "$ONE|0"
ok "with a stale local base, an untouched lab is not ahead" "$(grep -c AHEAD <<< "$OUT")" 0
ok "with a stale local base, an older worktree lands on the remote tip" "$(head_of "$TMP/repo-old")" "$TIP"
ok "the output names the remote base as the target" "$(grep -c 'target origin/main ' <<< "$OUT")" 1

fresh
drop_ahead
(cd "$REPO" && git remote remove origin && git commit -q --allow-empty -m local)
park
ok "without a remote base, worktrees land on the local one" "$(head_of "$TMP/repo-old")|$RC" "$(head_of "$REPO")|0"
ok "without a remote base, the output names the local one" "$(grep -c 'target local main ' <<< "$OUT")" 1

fresh
drop_ahead
: > "$REPO/.git/worktrees/repo-old/index.lock"
park
ok "a failed fast-forward prints git's error and exits 1" \
    "$(grep -c 'repo-old .*ff failed: .*index.lock.*File exists' <<< "$OUT")|$RC" "1|1"

fresh
drop_ahead
(cd "$REPO" && git worktree add -q --detach "$TMP/repo with space" "$ONE")
park
ok "a worktree with a space in its path is parked" "$(head_of "$TMP/repo with space")|$RC" "$TIP|0"

fresh
drop_ahead
REAL_GIT=$(command -v git)
cat > "$TMP/bin/git" <<STUB
#!/usr/bin/env bash
case "\$1 \${2:-}" in "worktree list") echo "fatal: no list" >&2; exit 128 ;; esac
exec "$REAL_GIT" "\$@"
STUB
chmod +x "$TMP/bin/git"
ERR=$(PATH="$TMP/bin:$PATH" "$PARK" "$REPO" 2>&1 >/dev/null); RC=$?
ok "a failed worktree listing exits 2 with an error" "$RC|$(grep -c 'park: cannot list worktrees' <<< "$ERR")" "2|1"
ok "a failed worktree listing moves nothing" "$(head_of "$REPO")|$(head_of "$TMP/repo-old")" "$ONE|$ONE"

report
