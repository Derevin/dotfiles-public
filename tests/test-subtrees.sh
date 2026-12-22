#!/usr/bin/env bash
# Tests the subtree round trip: sync.sh's apply_subtrees pulling a mirror and
# subtrees-push.sh publishing to it. Publishing copies local commits into the
# mirror, so a pull must take nothing it already holds, merge a commit made in
# the mirror against the last state both sides share, and leave nothing half
# merged on a real conflict; a publish after such a pull must not replay what
# the mirror already has.
#
# Self-contained: each case builds a throwaway superproject with a squash-added
# `lib/` from its own bare mirror, so nothing reaches a real remote. sync.sh runs
# its flow on load, so only its functions are sourced.
# Usage: test-subtrees.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test the subtree pull (sync.sh) and publish (subtrees-push.sh) round trip."
    echo "Usage: test-subtrees.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
SYNC="$SCRIPT_DIR/../scripts/sync.sh"
PUSH="$SCRIPT_DIR/../scripts/subtrees-push.sh"

source <(sed -n '/^apply_subtrees() {/,/^}/p; /^subtree_ingest() {/,/^}/p' "$SYNC")

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com

# setup <case> — cd into a superproject whose lib/ is subtree-added from a fresh
# mirror holding a seed commit, the way a new mirror starts.
setup() {
    local d=$TMP/$1
    MIRROR=$d/mirror.git
    git init -q --bare "$MIRROR"
    git init -q "$d/seed"
    (cd "$d/seed" && printf 'seed\n' > README.md && printf 'license\n' > LICENSE &&
        git add -A && git commit -qm "Initial commit" && git push -q "$MIRROR" HEAD:refs/heads/main)
    git init -q "$d/super"
    cd "$d/super" || exit 1
    printf 'top\n' > top.txt
    git add -A && git commit -qm "Init"
    git subtree add -q --prefix=lib "$MIRROR" main --squash >/dev/null 2>&1
    printf 'lib %s main\n' "$MIRROR" > .subtrees
    git add -A && git commit -qm "Lib: Register subtree"
}

# edit <file> <line> — a local commit appending <line> to lib/<file>.
edit() {
    printf '%s\n' "$2" >> "lib/$1"
    git add -A && git commit -qm "Lib: $1 $2"
}

# contrib <file> <line> — a commit made in the mirror itself.
contrib() {
    local c=$TMP/contrib.$RANDOM
    git clone -q --branch main "$MIRROR" "$c" 2>/dev/null
    (cd "$c" && printf '%s\n' "$2" >> "$1" && git add -A && git commit -qm "Contrib: $1 $2" &&
        git push -q origin main)
}

publish() { "$PUSH" >/dev/null 2>&1; }

capture_publish() {
    rc=0
    out=$("$@" "$PUSH" 2>&1) || rc=$?
}

publish_result() {
    printf 'exit %s\n' "$rc"
    sed -n -E '/^  (pushed|.*failed.*|remote unreachable|.*push manually)$/p; s/^error: failed to push .*/git push error/p' <<< "$out"
}

reject_pushes() {
    printf '#!/bin/sh\nexit 1\n' > "$MIRROR/hooks/pre-receive"
    chmod +x "$MIRROR/hooks/pre-receive"
}

# pull — one sync of the subtrees, the ref refreshed as sync's prefetch does.
# Prints apply_subtrees' line for lib.
pull() {
    git fetch -q "$MIRROR" "+main:refs/sync/lib"
    apply_subtrees "$PWD" | grep '/lib: '
}

mirror_tip() { GIT_DIR="$MIRROR" git rev-parse -q --verify refs/heads/main; }
mirror_tree() { git --git-dir="$MIRROR" rev-parse 'main^{tree}'; }
dup_subjects() { git --git-dir="$MIRROR" log --no-merges --format=%s main | sort | uniq -d | tr '\n' ' '; }
clean() { [ -z "$(git status --porcelain)" ] && ! git rev-parse -q --verify MERGE_HEAD >/dev/null && echo y; }

# --- Right after the add the mirror is only the seed: nothing to do. -----------
setup fresh
ok "fresh: in sync" "$(pull)" "super/lib: ✓"

# --- Publish, change lib locally, sync: the mirror holds nothing new. ----------
setup roundtrip
edit a.txt one
publish
ok "roundtrip: fast-forward publish exits zero" "$?" 0
ok "roundtrip: mirror holds the split tip" "$(mirror_tip)" "$(git subtree split --prefix=lib HEAD 2>/dev/null)"
ok "roundtrip: published" "$(git rev-parse HEAD:lib)" "$(mirror_tree)"
ok "roundtrip: in sync after publish" "$(pull)" "super/lib: ✓"
edit a.txt two
before=$(git rev-parse HEAD)
ok "roundtrip: local change is unpublished" "$(pull)" "super/lib: unpublished (publish via subtrees-push.sh)"
ok "roundtrip: nothing merged" "$(git rev-parse HEAD)" "$before"
ok "roundtrip: tree clean" "$(clean)" y

# --- Publish, someone commits in the mirror, sync: it is merged in. -----------
setup ingest
edit a.txt one
publish
contrib README.md contributed
ok "ingest: ingested" "$(pull)" "super/lib: ingested"
ok "ingest: mirror commit arrived" "$(tail -1 lib/README.md)" contributed
ok "ingest: tree clean" "$(clean)" y
ok "ingest: in sync after" "$(pull)" "super/lib: ✓"

# --- The same with a local change pending, then publish again. ----------------
setup mixed
edit a.txt one
publish
contrib README.md contributed
edit a.txt two
ok "mixed: ingested" "$(pull)" "super/lib: ingested"
ok "mixed: mirror commit arrived" "$(tail -1 lib/README.md)" contributed
ok "mixed: local change kept" "$(tail -1 lib/a.txt)" two
publish
ok "mixed: published after ingest" "$(git rev-parse HEAD:lib)" "$(mirror_tree)"
ok "mixed: no commit published twice" "$(dup_subjects)" ""
contrib README.md again
edit b.txt one
ok "mixed: second ingest" "$(pull)" "super/lib: ingested"
ok "mixed: second mirror commit arrived" "$(tail -1 lib/README.md)" again
publish
ok "mixed: published after second ingest" "$(git rev-parse HEAD:lib)" "$(mirror_tree)"
ok "mixed: still no commit published twice" "$(dup_subjects)" ""

# --- A real conflict is reported, and nothing is left half merged. ------------
setup conflict
edit a.txt one
publish
contrib a.txt theirs
edit a.txt ours
out=$(pull)
case "$out" in *conflict*) out=conflict ;; esac
ok "conflict: reported" "$out" conflict
ok "conflict: tree clean" "$(clean)" y
fails apply_subtrees "$PWD"

# --- A mirror whose history is copies, not the split (as one restarted from a
#     fresh root is): publish still works, and so does a pull after it. -------
setup copies
edit a.txt one
publish
root=$(git commit-tree "HEAD:lib" -m "Restart")
git push -q --force "$MIRROR" "$root:refs/heads/main"
edit c.txt one
worktrees=$(git worktree list --porcelain)
publish
ok "copies: cherry-pick publish exits zero" "$?" 0
ok "copies: mirror tip descends from the copy" "$(GIT_DIR="$MIRROR" git rev-parse 'main^')" "$root"
ok "copies: published onto the copy" "$(git rev-parse HEAD:lib)" "$(mirror_tree)"
ok "copies: cherry-pick worktree removed" "$(git worktree list --porcelain)" "$worktrees"
contrib README.md contributed
edit d.txt one
ok "copies: ingested" "$(pull)" "super/lib: ingested"
ok "copies: mirror commit arrived" "$(tail -1 lib/README.md)" contributed
publish
ok "copies: published after ingest" "$(git rev-parse HEAD:lib)" "$(mirror_tree)"
ok "copies: no commit published twice" "$(dup_subjects)" ""

setup new-branch
GIT_DIR="$MIRROR" git update-ref -d refs/heads/main
publish
ok "new branch: publish exits zero" "$?" 0
ok "new branch: main holds the subtree tree" "$(mirror_tree)" "$(git rev-parse HEAD:lib)"

for path in cherry-pick fast-forward new-branch; do
    setup "reject-$path"
    case "$path" in
        cherry-pick)
            root=$(git commit-tree HEAD:lib -m "Restart")
            git push -q --force "$MIRROR" "$root:refs/heads/main"
            ;;
        new-branch) GIT_DIR="$MIRROR" git update-ref -d refs/heads/main ;;
    esac
    edit a.txt one
    before=$(mirror_tip)
    worktrees=$(git worktree list --porcelain)
    reject_pushes

    capture_publish
    ok "reject $path: failure, unchanged mirror and no leftover worktree" "$(publish_result)
tip $(mirror_tip)
$(git worktree list --porcelain)" "exit 1
git push error
  push failed
tip $before
$worktrees"
done

cat > "$TMP/move-main" <<'HOOK'
#!/bin/sh
set -eu
test ! -f moved-tip || exit 0
unset GIT_QUARANTINE_PATH GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
tip=$(git commit-tree "$competing_tree" -p main -m 'Concurrent publish')
git update-ref refs/heads/main "$tip"
printf '%s\n' "$tip" > moved-tip
HOOK

for movement in shared-tree new-tree; do
    setup "moved-$movement"
    edit a.txt one
    before=$(mirror_tip)
    if [[ "$movement" == shared-tree ]]; then
        competing_tree=$(mirror_tree)
    else
        competing_tree=$(GIT_DIR="$MIRROR" git mktree </dev/null)
    fi
    cp "$TMP/move-main" "$MIRROR/hooks/pre-receive"
    chmod +x "$MIRROR/hooks/pre-receive"
    capture_publish env competing_tree="$competing_tree"
    rejection="$(publish_result)
tip $(mirror_tip)
parent $(GIT_DIR="$MIRROR" git rev-parse 'main^')"
    moved_tip=$(cat "$MIRROR/moved-tip")
    capture_publish
    if [[ "$movement" == shared-tree ]]; then
        expected_retry="exit 0
  pushed
tree $(git rev-parse HEAD:lib)
parent $moved_tip"
    else
        expected_retry="exit 1
  no tree-equivalent commit on local split; push manually
tree $competing_tree
parent $before"
    fi
    ok "moved $movement: diagnose rejection and check rerun" "$rejection
$(publish_result)
tree $(mirror_tree)
parent $(GIT_DIR="$MIRROR" git rev-parse 'main^')" "exit 1
git push error
  push failed: remote moved, rerun
tip $moved_tip
parent $before
$expected_retry"
done

setup unreachable
GIT_DIR="$MIRROR" git update-ref -d refs/heads/main
cp -R lib other
git add other && git commit -qm 'Add another subtree'
printf 'other %s main\nlib %s main\n' "$PWD/missing.git" "$MIRROR" > .subtrees
capture_publish
ok "unreachable: later prefix still publishes" "$(publish_result)
tree $(mirror_tree)" "exit 1
  remote unreachable
  pushed
tree $(git rev-parse HEAD:lib)"

cat > "$TMP/publish-faults" <<'BASH_ENV'
git() {
    case "$1" in
        cherry-pick|push) printf '%s\n' "$1" >> "$calls" ;;
    esac
    case "$fault:$1:${2:-}" in
        fetch:fetch:--quiet|cherry-pick:cherry-pick:--quiet) return 1 ;;
        worktree:worktree:add)
            command git "$@"
            return 1
            ;;
        recheck:ls-remote:*) [[ ! -f "$calls" ]] || return 1 ;;
        fetch-head:fetch:--quiet)
            command git "$@" && command git fetch --quiet "$other_remote" main
            return $?
            ;;
        fetch-tip:fetch:--quiet)
            GIT_DIR="$mirror" command git update-ref refs/heads/main "$next_tip" || return 1
            ;;
    esac
    command git "$@"
}

cd() {
    if [[ "$fault" == cd && "$1" == */subtree-push.* ]]; then return 1; fi
    builtin cd "$@"
}
BASH_ENV

for fault in fetch worktree cd cherry-pick recheck; do
    setup "fault-$fault"
    root=$(git commit-tree HEAD:lib -m "Restart")
    git push -q --force "$MIRROR" "$root:refs/heads/main"
    edit a.txt one
    worktrees=$(git worktree list --porcelain)
    calls=$TMP/calls-$fault
    expected_calls=""
    case "$fault" in
        fetch) failure='  fetch failed' ;;
        worktree) failure='  worktree add failed' ;;
        cd) failure='  worktree cd failed' ;;
        cherry-pick)
            failure='  cherry-pick failed; push manually'
            expected_calls=cherry-pick
            ;;
        recheck)
            reject_pushes
            failure=$'git push error\n  push failed'
            expected_calls=$'cherry-pick\npush'
            ;;
    esac
    capture_publish env BASH_ENV="$TMP/publish-faults" fault="$fault" calls="$calls"
    ok "$fault failure: stop at the failed step and clean up" "$(publish_result)
calls $(cat "$calls" 2>/dev/null)
tip $(mirror_tip)
$(git worktree list --porcelain)" "exit 1
$failure
calls $expected_calls
tip $root
$worktrees"
done

# A second, unrelated mirror: fetching it mid-publish rewrites FETCH_HEAD.
setup other-remote
other_remote=$MIRROR
contrib README.md unrelated
setup fetch-head
root=$(git commit-tree HEAD:lib -m "Restart")
git push -q --force "$MIRROR" "$root:refs/heads/main"
edit a.txt one
capture_publish env BASH_ENV="$TMP/publish-faults" fault=fetch-head calls="$TMP/calls-fetch-head" other_remote="$other_remote"
ok "fetch-head: intervening fetch leaves publish based on the mirror tip" "$(publish_result)
fetch head $(git rev-parse FETCH_HEAD)
tree $(mirror_tree)
parent $(GIT_DIR="$MIRROR" git rev-parse -q --verify 'main^')" "exit 0
  pushed
fetch head $(GIT_DIR="$other_remote" git rev-parse main)
tree $(git rev-parse HEAD:lib)
parent $root"

setup fetch-tip
next_tip=$(GIT_DIR="$MIRROR" git commit-tree 'main^{tree}' -p main -m 'Concurrent publish')
edit a.txt one
reject_pushes
capture_publish env BASH_ENV="$TMP/publish-faults" fault=fetch-tip calls="$TMP/calls-fetch-tip" mirror="$MIRROR" next_tip="$next_tip"
ok "fetch-tip: movement before fetch is included in the publish base" "$(publish_result)
tip $(mirror_tip)" "exit 1
git push error
  push failed
tip $next_tip"

# --- Sync's refs/sync/<prefix> is shared across linked worktrees, so a publish
#     must neither write it nor leave its own temp ref behind. ----------------
setup refs
edit a.txt one
pull >/dev/null
root=$(git commit-tree HEAD:lib -m "Restart")
git push -q --force "$MIRROR" "$root:refs/heads/main"
edit b.txt one
refs=$(git for-each-ref --format='%(refname) %(objectname)')
publish
ok "refs: publish leaves every local ref as it was" "$?:$(git for-each-ref --format='%(refname) %(objectname)')" "0:$refs"

out=$("$PUSH" --help 2>&1)
ok "help: exits zero and documents push failure status" "$?:$(grep -o 'Exits non-zero if a push fails' <<< "$out")" "0:Exits non-zero if a push fails"

report
