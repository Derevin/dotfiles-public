#!/usr/bin/env bash
# Tests the subtree round trip: sync.sh's apply_subtrees pulling a mirror and
# subtrees-push.sh publishing to it. Publishing copies local commits into the
# mirror, so a pull must take nothing it already holds, merge a commit made in
# the mirror against the last state both sides share, and leave nothing half
# merged on a real conflict; a publish after such a pull must not replay what
# the mirror already has. It must also refuse what a private keyword marks.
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
    sed -n -E '/^  (pushed|up to date|.*failed.*|remote unreachable|.*push manually)$/p; s/^error: failed to push .*/git push error/p' <<< "$out"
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
publish
ok "copies: publish exits zero" "$?" 0
ok "copies: mirror tip descends from the copy" "$(GIT_DIR="$MIRROR" git rev-parse 'main^')" "$root"
ok "copies: published onto the copy" "$(git rev-parse HEAD:lib)" "$(mirror_tree)"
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

for path in copies fast-forward new-branch; do
    setup "reject-$path"
    case "$path" in
        copies)
            root=$(git commit-tree HEAD:lib -m "Restart")
            git push -q --force "$MIRROR" "$root:refs/heads/main"
            ;;
        new-branch) GIT_DIR="$MIRROR" git update-ref -d refs/heads/main ;;
    esac
    edit a.txt one
    before=$(mirror_tip)
    reject_pushes

    capture_publish
    ok "reject $path: failure and unchanged mirror" "$(publish_result)
tip $(mirror_tip)" "exit 1
git push error
  push failed
tip $before"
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
        commit-tree|fetch|push|subtree) printf '%s\n' "$1" >> "$calls" ;;
    esac
    case "$fault:$1:${2:-}" in
        fetch:fetch:--quiet|copy:commit-tree:*|split:subtree:*) return 1 ;;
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
BASH_ENV

# restart — replace the mirror's history with one fresh commit of lib/, made in
# the mirror so the superproject does not hold it.
restart() {
    git push -q "$MIRROR" HEAD:refs/heads/scratch
    root=$(GIT_DIR="$MIRROR" git commit-tree scratch:lib -m "Restart")
    GIT_DIR="$MIRROR" git update-ref refs/heads/main "$root"
}

for fault in fetch copy split recheck; do
    setup "fault-$fault"
    restart
    [[ "$fault" != split ]] || contrib README.md contributed
    before=$(mirror_tip)
    edit a.txt one
    calls=$TMP/calls-$fault
    case "$fault" in
        fetch) failure='  fetch failed' expected_calls=fetch ;;
        copy) failure='  commit copy failed' expected_calls='fetch commit-tree' ;;
        split) failure='  split failed' expected_calls='fetch subtree' ;;
        recheck)
            git fetch -q "$MIRROR" main
            reject_pushes
            failure=$'git push error\n  push failed'
            expected_calls='commit-tree push'
            ;;
    esac
    capture_publish env BASH_ENV="$TMP/publish-faults" fault="$fault" calls="$calls"
    ok "$fault failure: stop at the failed step" "$(publish_result)
calls $(paste -sd' ' "$calls")
tip $(mirror_tip)" "exit 1
$failure
calls $expected_calls
tip $before"
done

# --- The everyday publish: the mirror's tip is an earlier state of lib/ this
#     machine pushed. It needs neither a history split nor a fetch, and makes
#     the very commits a split would. ------------------------------------------
setup repeat
edit a.txt one
publish
edit a.txt two
git commit -q --allow-empty -m "Top: Unrelated"
printf 'three\n' >> lib/a.txt
GIT_AUTHOR_NAME="Ann  O'Other" GIT_AUTHOR_DATE='2020-02-03T04:05:06+0700' \
    git commit -qam $'Lib: Subject\n\n  Indented body \\n with "quotes"\n\nTrailer: x'
calls=$TMP/calls-repeat
capture_publish env BASH_ENV="$TMP/publish-faults" fault=none calls="$calls"
ok "repeat: copies only the new commits, without a split or fetch" "$(publish_result)
calls $(paste -sd' ' "$calls")" "exit 0
  pushed
calls commit-tree commit-tree push"
ok "repeat: mirror holds the split tip" "$(mirror_tip)" "$(git subtree split --prefix=lib HEAD 2>/dev/null)"
rm "$calls"; : > "$calls"
capture_publish env BASH_ENV="$TMP/publish-faults" fault=none calls="$calls"
ok "repeat: an unchanged subtree is up to date at once" "$(publish_result)
calls $(paste -sd' ' "$calls")" "exit 0
  up to date
calls "

# --- A merge among the unpublished commits goes through the split, which holds
#     the commits it brought in. Diverged sides cannot be copied in a line. ----
for mirror in split copies; do
    setup "merge-$mirror"
    [[ "$mirror" == split ]] || restart
    git checkout -qb side
    edit a.txt one
    edit a.txt two
    git checkout -q -
    git merge -q --no-ff -m "Merge side" side
    capture_publish
    ok "merge $mirror: the side's commits are published" "$(publish_result)
$(GIT_DIR="$MIRROR" git log -2 --format=%s main)
$(mirror_tree)" "exit 0
  pushed
Lib: a.txt two
Lib: a.txt one
$(git rev-parse HEAD:lib)"
done

setup merge-diverged
restart
git checkout -qb side
edit a.txt one
git checkout -q -
edit b.txt one
git merge -q --no-ff -m "Merge side" side
capture_publish
ok "merge diverged: left for a manual push" "$(publish_result)
tip $(mirror_tip)" "exit 1
  merge among the unpublished commits; push manually
tip $root"

# A second, unrelated mirror: fetching it mid-publish rewrites FETCH_HEAD.
setup other-remote
other_remote=$MIRROR
contrib README.md unrelated
setup fetch-head
restart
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
restart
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

# --- The publish guard: nothing holding a private keyword or a held-back path
#     reaches a mirror. ----------------------------------------------------------
TEMPLATE="$SCRIPT_DIR/../repos.conf"

# guarded <case> — setup with both lists: `zebrafarm` is an extra sibling repo,
# `quokka` a keyword that is no repo, `held-skill/` a held-back path.
guarded() {
    setup "$1"
    { cat "$TEMPLATE"; printf 'zebrafarm  extra  git@example.com:me/zebrafarm.git  links=x\n'; } > repos.conf
    printf '# private names\n\nkeyword quokka\nhold held-skill/\n' > publish-guard.conf
    git add -A && git commit -qm "Top: Add lists"
}

# refused <name> <line> — the last publish printed <line>, pointed at the doc,
# failed, and left the mirror at $before.
refused() {
    ok "$1" "exit $rc
$(grep -cxF -- "$2" <<< "$out") $(grep -c 'docs/publishing.md' <<< "$out")
tip $(mirror_tip)" "exit 1
1 1
tip $before"
}

guarded guard-clean
printf 'zebrafarm quokka\n' > top.txt
git add -A && git commit -qm "Top: Names zebrafarm outside the prefix"
edit a.txt one
printf 'quokka\n' >> lib/a.txt
capture_publish
ok "guard: a keyword outside the prefix or uncommitted is no hit" "$(publish_result)
tree $(mirror_tree)" "exit 0
  pushed
tree $(git rev-parse HEAD:lib)"

guarded guard-repo
edit a.txt one
edit a.txt 'see ZebraFarm: 12'
git commit -q --amend -m "Lib: Clean message"
before=$(mirror_tip)
calls=$TMP/calls-guard-repo
capture_publish env BASH_ENV="$TMP/publish-faults" fault=none calls="$calls"
refused "guard: an extra repo's name in a file, any case" '  lib/a.txt:2'
ok "guard: a tree hit stops before any work on a mirror" "$(cat "$calls" 2>/dev/null)" ""

guarded guard-keyword
mkdir "lib/a b"
printf 'x\na quokka\n' > "lib/a b/c.txt"
git add -A && git commit -qm "Lib: Clean message"
before=$(mirror_tip)
capture_publish
refused "guard: a keyword from publish-guard.conf" '  lib/a b/c.txt:2'

guarded guard-name
edit quokka.txt one
git commit -q --amend -m "Lib: Clean message"
before=$(mirror_tip)
capture_publish
refused "guard: a keyword in a file's name" '  lib/quokka.txt'

guarded guard-hold
mkdir -p lib/skills/held-skill
printf 'x\n' > lib/skills/held-skill/SKILL.md
git add -A && git commit -qm "Lib: Clean message"
before=$(mirror_tip)
capture_publish
refused "guard: a held-back path" '  lib/skills/held-skill/SKILL.md'

# A tree hit under one prefix holds back every prefix, listed before it or after.
guarded guard-all
other=$TMP/guard-all/other.git
git init -q --bare "$other"
printf 'other %s main\nlib %s main\n' "$other" "$MIRROR" > .subtrees
mkdir other && printf 'clean\n' > other/x
edit a.txt quokka
git commit -q --amend -m "Lib: Clean message"
before=$(mirror_tip)
capture_publish
refused "guard: a hit in a later prefix stops an earlier one" '  lib/a.txt:1'
ok "guard: the earlier prefix's mirror stays empty" "$(GIT_DIR=$other git for-each-ref)" ""

# guarded_route <case> <path> — the four publish paths, with a second mirror
# listed after lib. For split, the caller merges the side branch after editing.
guarded_route() {
    guarded "$1"
    git init -q --bare other.git
    mkdir other && printf 'clean\n' > other/x
    printf 'lib %s main\nother %s main\n' "$MIRROR" "$PWD/other.git" > .subtrees
    printf 'other.git\n' > .gitignore
    git add -A && git commit -qm "Other: Add"
    case "$2" in
        split) restart; git checkout -qb side ;;
        fast-forward)
            edit a.txt one
            publish
            contrib README.md contributed
            edit a.txt two
            pull >/dev/null
            ;;
        new-branch) GIT_DIR="$MIRROR" git update-ref -d refs/heads/main ;;
    esac
}

# Messages and identities of the commits a publish would copy.
for where in title body author-name author-email committer-name committer-email; do
    for path in copy split fast-forward new-branch; do
        guarded_route "guard-$where-$path" "$path"
        message="Lib: Clean message" name=T email=t@example.com cname=T cemail=t@example.com
        case "$where" in
            title) message="Lib: Name the Quokka" ;;
            body) message=$'Lib: Clean message\n\nFor zebrafarm.' ;;
            author-name) name="Quokka Smith" ;;
            author-email) email=me@quokka.example ;;
            committer-name) cname="Quokka Smith" ;;
            committer-email) cemail=me@quokka.example ;;
        esac
        printf 'two\n' >> lib/b.txt
        git add -A
        GIT_AUTHOR_NAME=$name GIT_AUTHOR_EMAIL=$email GIT_COMMITTER_NAME=$cname GIT_COMMITTER_EMAIL=$cemail \
            git commit -qm "$message"
        edit b.txt three
        if [[ "$path" == split ]]; then
            git checkout -q - && git merge -q --no-ff -m "Merge side" side
        fi
        before=$(mirror_tip)
        capture_publish
        hit=$(grep -E "^  [0-9a-f]{7,} ${message%%$'\n'*}( \(|$)" <<< "$out" | wc -l)
        ok "guard: keyword in a commit's $where, $path" "exit $rc
splits $(sed -n '/^=== subtree: other/q; /splitting/p' <<< "$out" | wc -l)
hits $hit $(grep -c 'docs/publishing.md' <<< "$out")
tip $(mirror_tip)
other $(GIT_DIR=other.git git rev-parse 'main^{tree}')" "exit 1
splits $([[ "$path" == copy ]] && echo 0 || echo 1)
hits 1 1
tip $before
other $(git rev-parse HEAD:other)"
    done
done

guarded guard-identity
GIT_COMMITTER_EMAIL=me@quokka.example edit a.txt one
capture_publish
ok "guard: an identity hit shows the identity" "$(grep -c 'me@quokka.example' <<< "$out")" 1

# What the mirror already holds is not in range.
for path in copy fast-forward; do
    guarded "guard-published-$path"
    mv publish-guard.conf "$TMP/held.conf"
    edit a.txt one
    git commit -q --amend -m "Lib: Name the quokka"
    publish
    mv "$TMP/held.conf" publish-guard.conf
    edit a.txt two
    if [[ "$path" == fast-forward ]]; then
        contrib README.md contributed
        pull >/dev/null
    fi
    capture_publish
    ok "guard: a keyword only in a commit the mirror holds is no hit, $path" "$(publish_result)
splits $(grep -c splitting <<< "$out")
tree $(mirror_tree)" "exit 0
  pushed
splits $([[ "$path" == copy ]] && echo 0 || echo 1)
tree $(git rev-parse HEAD:lib)"
done

commit_hits() {
    sed -n '/^  private content in commits to copy, not pushed:$/,/^  rewrite them in the private history, see docs\/publishing.md$/p' <<< "$out"
}

for path in copy split fast-forward new-branch; do
    guarded_route "guard-tree-$path" "$path"
    mkdir 'lib/a b'
    file='lib/a b/c:d.txt'
    printf 'kept\nQuokka\n' > "$file"
    git add -A && git commit -qm "Lib: Add file"
    hit_commit=$(git rev-parse HEAD)
    printf 'kept\n' > "$file"
    git commit -qam "Lib: Tidy"
    if [[ "$path" == split ]]; then
        git checkout -q - && git merge -q --no-ff -m "Merge side" side
    fi
    if [[ "$path" != copy ]]; then
        hit_commit=$(git subtree split --prefix=lib "$hit_commit" 2>/dev/null)
    fi
    hit_sha=$(git rev-parse --short "$hit_commit")
    before=$(mirror_tip)
    capture_publish
    ok "guard: a scrubbed file refuses its prefix and the later prefix publishes, $path" "exit $rc
splits $(sed -n '/^=== subtree: other/q; /splitting/p' <<< "$out" | wc -l)
$(commit_hits)
tip $(mirror_tip)
other $(GIT_DIR=other.git git rev-parse 'main^{tree}')" "exit 1
splits $([[ "$path" == copy ]] && echo 0 || echo 1)
  private content in commits to copy, not pushed:
  $hit_sha Lib: Add file
    $file:2
  rewrite them in the private history, see docs/publishing.md
tip $before
other $(git rev-parse HEAD:other)"
done

for kind in name hold; do
    guarded "guard-tree-$kind"
    case "$kind" in
        name) file=lib/ZebraFarm.txt ;;
        hold)
            printf 'keyword quokka\nhold lib/held-skill/\n' > publish-guard.conf
            mkdir lib/held-skill
            file=lib/held-skill/SKILL.md
            ;;
    esac
    printf 'kept\n' > "$file"
    git add -A && git commit -qm "Lib: Add file"
    hit_sha=$(git rev-parse --short HEAD)
    git mv "$file" lib/kept.txt
    git commit -qm "Lib: Move file"
    before=$(mirror_tip)
    capture_publish
    ok "guard: a scrubbed $kind in a commit tree refuses" "exit $rc
$(commit_hits)
tip $(mirror_tip)" "exit 1
  private content in commits to copy, not pushed:
  $hit_sha Lib: Add file
    $file
  rewrite them in the private history, see docs/publishing.md
tip $before"
done

guarded guard-tree-range
mv publish-guard.conf "$TMP/held.conf"
printf 'quokka\n' > lib/published.txt
git add -A && git commit -qm "Lib: Add published file"
publish
mv "$TMP/held.conf" publish-guard.conf
git rm -q lib/published.txt && git commit -qm "Lib: Scrub published file"
capture_publish
published_scrub="$(publish_result)
tree $(mirror_tree)"
scrubbed_tree=$(git rev-parse HEAD:lib)

printf 'kept\nquokka\n' > lib/a.txt
git add -A && git commit -qm "Lib: Add file"
first_sha=$(git rev-parse --short HEAD)
printf 'kept too\n' >> lib/a.txt
git commit -qam "Lib: Extend file"
second_sha=$(git rev-parse --short HEAD)
printf 'kept\nkept too\n' > lib/a.txt
git commit -qam "Lib: Tidy"
before=$(mirror_tip)
capture_publish
unpublished_scrub="exit $rc
$(commit_hits)
tip $(mirror_tip)"
git rm -q lib/a.txt && git commit -qm "Lib: Restore mirror tree"
capture_publish
ok "guard: list both hit trees between the mirror boundary and the scrub" "$published_scrub
$unpublished_scrub
$(publish_result)
tip $(mirror_tip)" "exit 0
  pushed
tree $scrubbed_tree
exit 1
  private content in commits to copy, not pushed:
  $first_sha Lib: Add file
    lib/a.txt:2
  $second_sha Lib: Extend file
    lib/a.txt:2
  rewrite them in the private history, see docs/publishing.md
tip $before
exit 0
  up to date
tip $before"

# Bytes that look like the scan's own framing are content, not records or paths.
guarded guard-soh-message
edit a.txt one
git commit -q --amend -m $'Lib: Clean message\n\nbefore\001after'
capture_publish
ok "guard: an SOH byte in a clean message publishes" "$(publish_result)" "exit 0
  pushed"

guarded guard-newline-name
printf 'keyword quokka\nhold lib/held-skill/\n' > publish-guard.conf
mkdir -p $'lib/notes\nheld-skill'
printf 'kept\n' > $'lib/notes\nheld-skill/SKILL.md'
git add -A && git commit -qm "Lib: Add file"
capture_publish
ok "guard: a newline in a file name makes no held path" "$(publish_result)" "exit 0
  pushed"

# A scan that fails is no all-clear. The stand-in returns git's fatal status, 128.
cat > "$TMP/guard-faults" <<'BASH_ENV'
git() {
    case "$fault:$1:${2:-}" in
        grep:grep:*|ls-tree:ls-tree:*|log:log:--no-walk*) return 128 ;;
        commit-grep:grep:*|commit-ls-tree:ls-tree:*)
            local arg
            for arg; do
                [[ "$arg" != "$commit_tree" ]] || return 128
            done
            ;;
        new-branch:rev-list:[0-9a-f]*|fast-forward:rev-list:*..*) return 128 ;;
    esac
    command git "$@"
}
BASH_ENV
for fault in grep ls-tree log; do
    guarded "guard-fault-$fault"
    edit a.txt one
    before=$(mirror_tip)
    capture_publish env BASH_ENV="$TMP/guard-faults" fault="$fault"
    ok "guard: a failing $fault refuses" "$rc:$(mirror_tip)" "1:$before"
done
for fault in commit-grep commit-ls-tree; do
    guarded "guard-fault-$fault"
    edit a.txt one
    before=$(mirror_tip)
    capture_publish env BASH_ENV="$TMP/guard-faults" fault="$fault" commit_tree="$(git rev-parse HEAD:lib)"
    ok "guard: a failing $fault refuses" \
        "$rc:$(grep -cxF '  commit scan failed' <<< "$out"):$(mirror_tip)" "1:1:$before"
done
for fault in new-branch fast-forward; do
    guarded "guard-fault-$fault"
    edit a.txt one
    if [[ "$fault" == new-branch ]]; then
        GIT_DIR="$MIRROR" git update-ref -d refs/heads/main
    else
        publish
        contrib README.md contributed
        edit a.txt two
        pull >/dev/null
        edit a.txt three
    fi
    before=$(mirror_tip)
    capture_publish env BASH_ENV="$TMP/guard-faults" fault="$fault"
    ok "guard: a failing commit list refuses, $fault" \
        "$rc:$(grep -cxF '  commit scan failed' <<< "$out"):$(mirror_tip)" "1:1:$before"
done
for list in repos.conf publish-guard.conf; do
    guarded "guard-unreadable-$list"
    edit a.txt one
    before=$(mirror_tip)
    rm "$list" && mkdir "$list"
    capture_publish
    ok "guard: an unreadable $list refuses" "$rc:$(mirror_tip)" "1:$before"
done
for line in 'keyword' 'hold' 'keywrod quokka' 'keyword two words'; do
    guarded "guard-malformed-${line// /-}"
    edit a.txt one
    before=$(mirror_tip)
    printf '%s\n' "$line" >> publish-guard.conf
    capture_publish
    ok "guard: a malformed line refuses: $line" "$rc:$(mirror_tip)" "1:$before"
done

guarded guard-bad-tier
edit a.txt one
before=$(mirror_tip)
printf 'wombat  extar  git@example.com:me/wombat.git\n' >> repos.conf
capture_publish
ok "guard: a repos.conf row with an unknown tier refuses" "$rc:$(mirror_tip)" "1:$before"

guarded guard-crlf
edit a.txt quokka
git commit -q --amend -m "Lib: Clean message"
before=$(mirror_tip)
printf 'keyword quokka\r\n' > publish-guard.conf
capture_publish
refused "guard: a list with CRLF line ends" '  lib/a.txt:1'

setup guard-absent
edit a.txt one
capture_publish
ok "guard: without the lists a clean publish goes through, naming them" "$(publish_result)
$(grep -c 'repos\.conf' <<< "$out") $(grep -c 'publish-guard\.conf' <<< "$out")" "exit 0
  pushed
1 1"

out=$("$PUSH" --help 2>&1)
ok "help: exits zero and documents push failure status" "$?:$(grep -o 'Exits non-zero if a push fails' <<< "$out")" "0:Exits non-zero if a push fails"

report
