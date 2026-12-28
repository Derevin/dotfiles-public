#!/usr/bin/env bash
# Tests what sync.sh compares a subtree against when its prefetch fails: never
# the tip an earlier sync left in refs/sync, which would report a mirror that has
# moved on as in sync.
#
# Self-contained: a repo with one subtree and a local bare mirror per case.
# sync.sh runs its flow on load, so only its functions are sourced.
# Usage: test-sync-subtree-prefetch.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test sync.sh's subtree comparison after a failed prefetch."
    echo "Usage: test-sync-subtree-prefetch.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
SYNC="$SCRIPT_DIR/../scripts/sync.sh"

source <(sed -n '/^prefetch_subtrees() {/,/^}/p; /^apply_subtrees() {/,/^}/p; /^subtree_ingest() {/,/^}/p' "$SYNC")

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
git config --global init.defaultBranch main
export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com

MIRROR=$TMP/mirror.git
REPO=$TMP/repo
git init -q --bare "$MIRROR"
git clone -q "$MIRROR" "$TMP/seed" 2>/dev/null
(cd "$TMP/seed" && echo a > a && git add a && git commit -qm A && git push -q origin main)
git init -q "$REPO"
(
    cd "$REPO" && printf 'tool %s main\n' "$MIRROR" > .subtrees && git add . && git commit -qm Init
    git subtree add -q --prefix=tool --squash "$MIRROR" main
) >/dev/null 2>&1

# Both functions cd into the repo, so each runs in a subshell.
prefetch() { (prefetch_subtrees "$REPO"); }
apply() { (apply_subtrees "$REPO"; echo "rc=$?") 2>&1; }

prefetch
ok "a prefetched mirror that matches is in sync" "$(apply)" $'repo/tool: ✓\nrc=0'

# The mirror moves on where this machine cannot see it.
(cd "$TMP/seed" && echo b > b && git add b && git commit -qm B && git push -q origin main)
mv "$MIRROR" "$TMP/away.git"
prefetch
ok "an unreachable mirror is a failed fetch, not in sync" "$(apply)" $'repo/tool: fetch failed\nrc=1'

# Unreachable for the prefetch alone: apply compares against the tip it fetches.
prefetch
mv "$TMP/away.git" "$MIRROR"
ok "a mirror back in time for the apply is compared at its new tip" "$(apply)" $'repo/tool: ingested\nrc=0'
ok "and what it moved to arrives" "$(cat "$REPO/tool/b" 2>/dev/null)" b

prefetch
echo '# dirty' >> "$REPO/.subtrees"
prefetch
(cd "$TMP/seed" && echo c > c && git add c && git commit -qm C && git push -q origin main)
(cd "$REPO" && git checkout -- .subtrees)
ok "clean at apply compares against the tip skipped by a dirty prefetch" \
    "$(apply):$(cat "$REPO/tool/c" 2>/dev/null)" $'repo/tool: ingested\nrc=0:c'

report
