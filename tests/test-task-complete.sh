#!/usr/bin/env bash
set -uo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$TEST_DIR/test-lib.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" TASKS_ROOT="$TMP/tasks" PATH="$TMP/bin:/usr/bin:/bin"
export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com
export calls="$TMP/calls"
unset LAB_TASKS_ROOT
queue="$TASKS_ROOT/proj"
active="$queue/active/N014-ship.md"
done_file="$queue/done/N014-ship.md"
mkdir -p "$HOME" "$TMP/bin" "$TMP/repo" "$queue"/{active,done}
cd "$TMP/repo" || exit 1
git init -qb main
git commit -qm Base --allow-empty
git switch -qc ship
cat > "$TMP/bin/taskania" <<'STUB'
#!/usr/bin/env bash
set -eu
queue="$TASKS_ROOT/proj"
case "$*" in
    project) echo proj ;;
    'list --status active --ids') echo N015-other ;;
    'done N014-ship.md')
        echo done >> "$calls"
        if [[ ${DONE_FAIL:-} ]]; then echo 'task publish failed' >&2; exit 1; fi
        mv "$queue/active/$2" "$queue/done/$2"
        case ${DONE_STOP:-} in
            moved) echo 'not committed' >&2; exit 1 ;;
            committed)
                cd "$TASKS_ROOT" && git add -A && git commit -qm 'Done: ship'
                echo 'not pushed' >&2; exit 1 ;;
        esac
        echo '--- Done: proj/N014-ship.md ---' ;;
    'commit Done: ship') cd "$TASKS_ROOT" && git add -A && git commit -qm "$2" && git push -q ;;
    *) echo "unexpected taskania call: $*" >&2; exit 2 ;;
esac
STUB
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
[[ "$*" == 'pr view --json state,url --jq [.state, .url] | @tsv' ]] || exit 2
echo gh >> "$calls"
case "$PR" in
    MERGED|OPEN) printf '%s\thttps://github.com/example/proj/pull/42\n' "$PR" ;;
    absent) echo 'no pull requests found for branch "ship"' >&2; exit 1 ;;
    no-remote) echo 'no git remotes found' >&2; exit 1 ;;
    other-remote)
        echo 'none of the git remotes configured for this repository point to a known GitHub host. To tell gh about a new GitHub host, please use `gh auth login`' >&2
        exit 1 ;;
    denied) echo 'HTTP 403: access denied' >&2; exit 1 ;;
esac
STUB
printf '#!/usr/bin/env bash\necho "${LAB_NAME:-hlab-014-ship}"\n' > "$TMP/bin/lab-current.sh"
cat > "$TMP/bin/task-cleanup-branch.sh" <<'STUB'
#!/usr/bin/env bash
test -f "$TASKS_ROOT/proj/done/N014-ship.md" || exit 2
echo cleanup >> "$calls"
if [[ ${CLEANUP_FAIL:-} ]]; then echo 'cannot delete branch' >&2; exit 1; fi
STUB
chmod +x "$TMP/bin/"*

reset_task() {
    rm -f "$done_file"
    printf '# Ship it\n' > "$active"
    : > "$calls"
}
complete() {
    rc=0
    out=$(PR="$1" bash "$TEST_DIR/../scripts/task-complete.sh" "${@:3}" <<<"$2" 2>&1) || rc=$?
}
resolution_count() { grep -cFx '## Resolution' "$1" 2>/dev/null; }

reset_task
complete MERGED 'Passes review.'
ok "merged PR completes the lab task before cleanup" "$rc:$(cat "$calls"):$(cat "$done_file" 2>/dev/null)" "0:gh
done
cleanup:# Ship it

## Resolution

Passes review.

Branch: \`ship\`
PR: https://github.com/example/proj/pull/42"

for pr in absent no-remote other-remote; do
    reset_task
    complete "$pr" 'Landed on main.' 014
    ok "$pr allows completion" "$rc:$(cat "$calls"):$(resolution_count "$done_file")" "0:gh
done
cleanup:1"
done

for refusal in OPEN denied empty; do
    reset_task
    case "$refusal" in
        empty) complete MERGED ""; message='empty' ;;
        OPEN) complete OPEN summary; message='OPEN' ;;
        denied) complete denied summary; message='HTTP 403: access denied' ;;
    esac
    ok "$refusal prevents any task write" "$rc:$(grep -cF "$message" <<<"$out"):$(grep -cvFx gh "$calls"):$(cat "$active")" "1:1:0:# Ship it"
done

reset_task
LAB_NAME=hlab-015-other complete MERGED summary
ok "no active match shows the active list" "$rc:$(grep -c N015-other <<<"$out"):$(cat "$calls")" "1:1:"

reset_task
DONE_FAIL=1 complete MERGED 'Original summary.'
ok "failed done leaves the resolution in active" "$rc:$(grep -c 'task publish failed' <<<"$out"):$(resolution_count "$active")" "1:1:1"
complete MERGED 'Replacement summary.'
ok "retry keeps the original resolution" "$rc:$(resolution_count "$done_file"):$(grep -cFx 'Original summary.' "$done_file" 2>/dev/null)" "0:1:1"
ok "retry says the new summary was not written" "$(grep -c 'new summary was not written' <<<"$out")" 1

reset_task
LAB_NAME=hlab-015-other complete MERGED summary 014
ok "an explicit id wins over the lab's" "$rc:$(resolution_count "$done_file")" "0:1"

reset_task
CLEANUP_FAIL=1 complete MERGED summary
ok "cleanup failure reports completion and the retained branch" "$rc:$(resolution_count "$done_file"):$(grep -c 'completed.*branch.*ship' <<<"$out"):$(grep -c 'cannot delete branch' <<<"$out")" "1:1:1:1"

git init -q --bare "$TMP/tasks.git"
tasks_git() { (cd "$TASKS_ROOT" && git "$@"); }
reset_task
tasks_git init -qb main
tasks_git add -A
tasks_git commit -qm Tasks
tasks_git remote add origin "$TMP/tasks.git"
tasks_git push -qu origin main
for stop in moved committed; do
    reset_task
    tasks_git add -A
    tasks_git commit -qm Reset --allow-empty
    tasks_git push -q
    DONE_STOP=$stop complete MERGED 'Original summary.'
    ok "done failing once $stop reports it" "$rc:$(resolution_count "$done_file"):$(grep -c cleanup "$calls")" "1:1:0"
    git switch -qc "other-$stop"
    complete MERGED 'Replacement summary.' 014
    ok "a done task isn't retried from another branch ($stop)" "$rc:$(grep -c 'already done, and not from branch' <<<"$out"):$(grep -c cleanup "$calls")" "1:1:0"
    git switch -q ship
    tasks_git remote set-url origin "$TMP/gone.git"
    complete MERGED 'Replacement summary.'
    ok "a retry that can't publish keeps the branch ($stop)" "$rc:$(grep -c 'task is in done/' <<<"$out"):$(grep -c cleanup "$calls")" "1:1:0"
    tasks_git remote set-url origin "$TMP/tasks.git"
    complete MERGED 'Replacement summary.'
    ok "a retry publishes and cleans up ($stop)" \
        "$rc:$(grep -c cleanup "$calls"):$(grep -cFx 'Original summary.' "$done_file"):$(resolution_count "$done_file"):$(tasks_git status --porcelain):$(git --git-dir="$TMP/tasks.git" ls-tree -r --name-only main | grep -c done/N014)" "0:1:1:1::1"
done

for dir in active done; do
    reset_task
    [[ $dir == done ]] && mv "$active" "$done_file"
    touch "$queue/$dir/H014-twin.md"
    complete MERGED summary
    ok "two tasks with one id in $dir stop it" "$rc:$(grep -c 'is ambiguous' <<<"$out"):$(cat "$calls")" "1:1:"
    rm "$queue/$dir/H014-twin.md"
done

git checkout -q --detach HEAD
git commit -qm 'Land another branch' --allow-empty
for branch_from in reflog argument; do
    reset_task
    args=()
    want=ship
    if [[ $branch_from == argument ]]; then args=(--branch landed-branch 014); want=landed-branch; fi
    complete denied 'Landed locally.' "${args[@]}"
    ok "detached completion uses $branch_from and skips PR and cleanup" "$rc:$(cat "$calls"):$(grep -cFx "Branch: \`$want\`" "$done_file" 2>/dev/null)" "0:done:1"
done

git switch -qc later
git checkout -q --detach HEAD
reset_task
complete denied 'Landed locally.'
ok "detached completion takes the newest checkout" "$rc:$(grep -cFx 'Branch: `later`' "$done_file" 2>/dev/null)" "0:1"

git init -qb main "$TMP/fresh"
cd "$TMP/fresh" || exit 1
git commit -qm Base --allow-empty
git checkout -q "$(git rev-parse HEAD)"
reset_task
complete denied 'Landed locally.'
ok "detached without a branch name refuses" "$rc:$(grep -c 'supply --branch' <<<"$out"):$(cat "$active")" "1:1:# Ship it"

report
