#!/usr/bin/env bash
# Exercise the hook in throwaway repos.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PUBLIC_DIR=$(dirname "$SCRIPT_DIR")
HOOK="$PUBLIC_DIR/scripts/to-main-land.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" TASKS_ROOT="$TMP/tasks" XDG_STATE_HOME="$TMP/state"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null LC_ALL=C
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export IDLE_RUN=0
export CALLS="$TMP/calls"
export TASK_NAME=N055-example TASK_FILE="$TASKS_ROOT/example/active/N055-example.md"
mkdir -p "$HOME/repos" "$TMP/bin" "$TMP/outside" "$TASKS_ROOT/example"/{active,done}
ln -s "$TASKS_ROOT" "$HOME/repos/tasks"
export REAL_GIT
REAL_GIT=$(command -v git)
export PATH="$TMP/bin:$PATH"

cat > "$TMP/bin/git" <<'STUB'
#!/usr/bin/env bash
if [[ "$*" == "${FAIL_GIT:-}" ]]; then
    printf 'git lookup failed\nextra diagnostic\n' >&2
    exit 128
fi
exec "$REAL_GIT" "$@"
STUB
cat > "$TMP/bin/lab-current.sh" <<'STUB'
#!/usr/bin/env bash
[[ -n "$LAB_NAME" ]] || exit 1
printf '%s\n' "$LAB_NAME"
STUB
cat > "$TMP/bin/taskania" <<'STUB'
#!/usr/bin/env bash
set -eu
case "$*" in
    'list --status active --ids')
        printf '%s\n' "${ACTIVE_TASKS-$TASK_NAME}"
        if [[ ${FAIL_TASKANIA:-} == list ]]; then
            echo 'task listing failed' >&2
            exit 1
        fi
        ;;
    project)
        if [[ ${FAIL_TASKANIA:-} == project ]]; then
            echo 'project lookup failed' >&2
            exit 1
        fi
        echo example
        ;;
    "done $TASK_NAME")
        [[ -s "$TASK_FILE" ]] || exit 1
        printf 'done %s\n' "$2" >> "$CALLS"
        mv "$TASK_FILE" "${TASK_FILE%/active/*}/done/$2.md"
        if [[ ${FAIL_TASKANIA:-} == done ]]; then
            echo 'task push failed' >&2
            exit 1
        fi
        echo 'taskania completed the task'
        ;;
    *) exit 99 ;;
esac
STUB
cat > "$TMP/bin/idle-run.sh" <<'STUB'
#!/usr/bin/env bash
[[ $# == 1 && "$1" != *'IDLE_RUN=0 '* ]] || exit 99
printf 'idle-run\n' >> "$CALLS"
exec bash -c "$1"
STUB
cat > "$TMP/merge" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ "$PWD" == "$REPO" ]] || exit 99
printf 'merge\n' >> "$CALLS"
case "${MERGE_MODE:-}" in
    fail)
        echo 'outside the last 100 lines'
        for ((i=1; i<=100; i++)); do echo "line $i"; done
        echo 'Resolve the conflict' >&2
        exit 42
        ;;
    long-failure)
        printf 'outside the last 8000 characters %08100d\n' 0
        echo 'Keep this final line' >&2
        exit 45
        ;;
    warn)
        echo '   warning: push rejected' >&2
        echo 'routine output'
        echo 'warning: main landed locally'
        ;;
    leftover) printf "\n## What's left\n\n- Later phase\n" >> "$TASK_FILE" ;;
    task-removed) rm "$TASK_FILE" ;;
    unwritable)
        # Readable to the next lookup, but the kernel rejects appends.
        rm "$TASK_FILE"
        ln -s /proc/version "$TASK_FILE"
        ;;
esac
branch=$(git branch --show-current)
git switch --quiet "$BASE"
git merge --quiet --ff-only "$branch"
if [[ ${MERGE_MODE:-} == batch ]]; then
    git commit -qm 'Another lab landed' --allow-empty
fi
# The push: a remote ref reaches the landed commit.
[[ ${MERGE_MODE:-} == unpushed ]] || git update-ref "refs/remotes/origin/$BASE" HEAD
git switch --quiet --detach
git branch -d "$branch"
STUB
chmod +x "$TMP/bin/"* "$TMP/merge"

fixture() {
    unset FAIL_GIT FAIL_TASKANIA ACTIVE_TASKS MERGE_MODE
    export LAB_NAME=hlab-055-example BASE="${1:-main}"
    export REPO="$TMP/repo ${TESTS}"
    git init -q -b "$BASE" "$REPO"
    (
        cd "$REPO"
        git config user.name Tester
        git config user.email tester@example.invalid
        cp "$TMP/merge" merge-to-main.sh
        mkdir sub
        git add merge-to-main.sh
        git commit -qm Base
        git switch -qc task-branch
        git commit -qm 'First "quoted" title' --allow-empty
        git commit -qm 'Second title with \ slash' --allow-empty
    )
    BEFORE='# Task'
    rm -f "$TASK_FILE" "$TASKS_ROOT/example/done/$TASK_NAME.md"
    printf '%s\n' "$BEFORE" > "$TASK_FILE"
    : > "$CALLS"
}

git_here() (cd "$REPO" && git "$@")

payload() {
    jq -nc --arg name "${1-to-main}" --arg args "${2-}" --arg cwd "${3-$REPO/sub}" \
        '{command_name:$name, command_args:$args, cwd:$cwd}'
}

run() {
    RC=0
    OUT=$(printf '%s' "$1" | "$HOOK" 2>"$TMP/stderr") || RC=$?
    ERR=$(cat "$TMP/stderr")
}

ignored() {
    run "$2"
    ok "$1" "$RC|$OUT|$ERR|$(cat "$CALLS")" '0|||'
}

not_ready() {
    run "$(payload)"
    ok "$1" "$RC|$OUT|$ERR|$(cat "$CALLS")|$(cat "$TASK_FILE" 2>/dev/null || true)" \
        "0|to-main hook: not landed — $2|||$BEFORE"
}

fixture
ignored 'another command' "$(payload deploy)"
ignored 'keep argument' "$(payload to-main keep)"
ignored 'newline argument' "$(payload to-main $'\n')"
ignored 'outside git' "$(payload to-main '' "$TMP/outside")"
ignored 'empty stdin' ''
ignored 'invalid JSON' "{"
ignored 'valid JSON followed by a second record' "$(payload; payload)"
chmod -x "$REPO/merge-to-main.sh"
ignored 'merge script is not executable' "$(payload)"
rm "$REPO/merge-to-main.sh"
mkdir "$REPO/merge-to-main.sh"
ignored 'merge script is a directory' "$(payload)"
rmdir "$REPO/merge-to-main.sh"
ignored 'merge script is missing' "$(payload)"

fixture
git_here config status.showUntrackedFiles no
touch "$REPO/untracked"
not_ready 'untracked even with status.showUntrackedFiles=no' 'worktree has uncommitted or untracked changes'
rm "$REPO/untracked"
echo '# edit' >> "$REPO/merge-to-main.sh"
not_ready 'tracked edit' 'worktree has uncommitted or untracked changes'
git_here restore merge-to-main.sh
git_here switch -q --detach
not_ready 'detached HEAD' 'HEAD is detached'

fixture
ln -s "$HOOK" "$TMP/bin/to-main-land.sh"
HOOK="$TMP/bin/to-main-land.sh" not_ready 'missing installed lab library' 'cannot load lab-lib.sh'
LAB_NAME='' not_ready 'outside a lab' 'no lab'
LAB_NAME=hlab-tmp42 not_ready 'anonymous lab' 'lab hlab-tmp42 has no task id'
ACTIVE_TASKS=N0555-example not_ready 'no exact active ID' 'expected one active task for 055'
ACTIVE_TASKS=$'N055-example\nX055-another' not_ready 'ambiguous active ID' 'expected one active task for 055'
FAIL_TASKANIA=list not_ready 'task listing failed despite a match' 'taskania list failed: N055-example task listing failed'
FAIL_TASKANIA=project not_ready 'project lookup failed' 'taskania project failed: project lookup failed'
FAIL_GIT='status --porcelain --untracked-files=normal' \
    not_ready 'git status fails with a multiline error' 'git status failed: git lookup failed extra diagnostic'
FAIL_GIT='branch --show-current' \
    not_ready 'branch lookup fails' 'git branch failed: git lookup failed extra diagnostic'
FAIL_GIT='for-each-ref --format=%(refname) refs/heads/main' \
    not_ready 'base lookup fails' 'git main lookup failed: git lookup failed extra diagnostic'
FAIL_GIT='for-each-ref --format=%(refname) refs/remotes/origin/main' \
    not_ready 'origin base lookup fails' 'git origin/main lookup failed: git lookup failed extra diagnostic'
FAIL_GIT='log --reverse --format=- %s refs/heads/main..HEAD' \
    not_ready 'commit listing fails' 'git log failed: git lookup failed extra diagnostic'
XDG_STATE_HOME="$TASK_FILE" run "$(payload)"
ok 'log creation failure stops the merge and gives Claude the error' \
    "$RC|$ERR|$(cat "$CALLS")|$(grep -cF 'to-main hook: not landed — cannot create merge log:' <<< "$OUT")" '0|||1'
BEFORE+=$'\n\n## What\x27s left for the next phase\n\n- Later phase'
printf '%s\n' "$BEFORE" > "$TASK_FILE"
not_ready "What's left heading at the start of a line" "task has a ## What's left section"
rm "$TASK_FILE"
run "$(payload)"
ok 'unreadable task stops the merge with its error' \
    "$RC|$(cat "$CALLS")|$ERR|${OUT%%"$TASK_FILE"*}|${OUT##*"$TASK_FILE"}" \
    '0|||to-main hook: not landed — cannot read task: grep: |: No such file or directory'

merge_failed() {
    run "$(payload)"
    local log saved tail_line excluded
    log=$(sed -n 's/^Log: //p' <<< "$OUT")
    local state_dir=${XDG_STATE_HOME:-$HOME/.local/state}
    saved=$(if [[ "$log" == "$state_dir/to-main-land/"* && -f "$log" ]]; then echo log; fi)
    tail_line=$(grep -cFx "$3" <<< "$OUT" || true)
    excluded=$(grep -cF "$4" <<< "$OUT" || true)
    ok "$1" "$RC|$ERR|$(cat "$CALLS")|$(cat "$TASK_FILE")|$(grep -cF "exit $2" <<< "$OUT")|$saved|$(grep -ciF 'treat this as the skill' <<< "$OUT")|$tail_line|$excluded" \
        $'0||idle-run\nmerge|# Task|1|log|1|1|0'
}

fixture
MERGE_MODE=fail merge_failed 'merge failure reports last 100 lines' 42 'Resolve the conflict' 'outside the last 100 lines'
fixture
MERGE_MODE=long-failure merge_failed 'merge failure caps tail at 8000 characters' 45 'Keep this final line' 'outside the last 8000 characters'
fixture
XDG_STATE_HOME='' MERGE_MODE=fail merge_failed 'failure log defaults to local state' 42 'Resolve the conflict' 'outside the last 100 lines'

landed() {
    run "$(payload)"
    local sha reason done_file="${TASK_FILE%/active/*}/done/$TASK_NAME.md"
    sha=$(git_here rev-parse --short HEAD)
    reason="Landed task-branch on $BASE as $sha; completed $TASK_NAME.$1"
    ok "$2" "$RC|$ERR|$(cat "$CALLS")|$(jq -rs 'select(length == 1 and (.[0] | keys == ["decision", "hookSpecificOutput", "reason"]) and .[0].hookSpecificOutput == {hookEventName:"UserPromptExpansion", suppressOriginalPrompt:true}) | .[0] | .decision, .reason' <<< "$OUT")|$([[ ! -e "$TASK_FILE" ]] && echo done)|$(cat "$done_file" 2>/dev/null || true)" \
        "0||"$'idle-run\nmerge\ndone '"$TASK_NAME|"$'block\n'"$reason|done|$BEFORE"$'\n\n## Resolution\n\n'"Landed on \`$BASE\` as $sha, from branch \`task-branch\`."$'\n\n- First "quoted" title\n- Second title with \\ slash'
}

fixture
BEFORE="A reference to ## What's left in prose"
printf '%s\n' "$BEFORE" > "$TASK_FILE"
landed $'\n\nYou can drop this lab.' 'clean landing and completion'
fixture
TASKS_ROOT='' landed $'\n\nYou can drop this lab.' 'tasks root defaults to the home checkout'
fixture
git_here switch -qc upstream "$BASE"
git_here commit -qm 'Already on origin' --allow-empty
git_here update-ref "refs/remotes/origin/$BASE" HEAD
git_here switch -q task-branch
git_here rebase -q upstream
landed $'\n\nYou can drop this lab.' 'commit titles exclude work already on origin when local main lags'
fixture master
git_here tag main
MERGE_MODE=batch landed $'\n\nYou can drop this lab.' 'batch landing on master records the detached batch tip'
fixture
MERGE_MODE=warn landed $'\n   warning: push rejected\nwarning: main landed locally' 'warning lines suppress the lab drop message'
fixture
MERGE_MODE=unpushed landed $' No remote ref reaches it yet.' 'no remote ref at the landed commit suppresses the lab drop message'
fixture
FAIL_GIT='for-each-ref --count=1 --contains HEAD --format=%(refname) refs/remotes' \
    landed $' No remote ref reaches it yet.' 'failed remote lookup suppresses the lab drop message'

completion_failed() {
    run "$(payload)"
    local sha
    sha=$(git_here rev-parse --short HEAD)
    ok "$1" "$RC|$ERR|$(cat "$CALLS")|$(grep -cF "Landed task-branch on $BASE as $sha" <<< "$OUT")|$(grep -cF "$2" <<< "$OUT")|$(grep -cF 'Skip the skill' <<< "$OUT")|$(grep -cF '"decision"' <<< "$OUT")" \
        "0||$3|1|1|1|0"
}

fixture
MERGE_MODE=leftover completion_failed "What's left appeared during merge" "task has a ## What's left section" \
    $'idle-run\nmerge'
ok 'leftover keeps the original task active without Resolution' "$RC|$(cat "$TASK_FILE")" \
    $'0|# Task\n\n## What\x27s left\n\n- Later phase'
ok 'leftover tells Claude to keep the task active, not complete it' \
    "$(grep -cF 'keep the task active' <<< "$OUT")|$(grep -cF 'by hand' <<< "$OUT")" '1|0'

fixture
MERGE_MODE=unwritable completion_failed 'resolution cannot be written' 'cannot append Resolution' $'idle-run\nmerge'
fixture
FAIL_TASKANIA=done completion_failed 'taskania done failed after moving the task' 'taskania done failed: task push failed' \
    $'idle-run\nmerge\ndone N055-example'
ok 'taskania done failure says the Resolution is already written' \
    "$(grep -cF 'Resolution is already written' <<< "$OUT")" 1
fixture
MERGE_MODE=task-removed completion_failed 'task file disappears during the merge' 'cannot read task' $'idle-run\nmerge'
fixture
FAIL_GIT='rev-parse --short HEAD' run "$(payload)"
ok 'landed commit lookup failure leaves the task active' \
    "$RC|$ERR|$(cat "$CALLS")|$(cat "$TASK_FILE")|$(grep -cF 'git rev-parse failed:' <<< "$OUT")|$(grep -cF 'Skip the skill' <<< "$OUT")" \
    $'0||idle-run\nmerge|# Task|1|1'

RC=0
OUT=$("$HOOK" --help 2>&1) || RC=$?
ok 'help gives a description and usage' "$RC|$(grep -ciE 'land.*task|task.*land' <<< "$OUT")|$(grep -c '^Usage: ' <<< "$OUT")" '0|1|1'

settings=$(jq -rc '.hooks.UserPromptExpansion[]? | .matcher as $matcher | .hooks[] | [$matcher,.type,.command,.timeout,.statusMessage]' "$PUBLIC_DIR/claude/settings.json")
ok 'settings run the hook before /to-main expansion' "$settings" \
    '["to-main","command","IDLE_RUN=0 ~/.local/bin/to-main-land.sh",3600,"Landing on main"]'

installed=$(cd "$TMP" && PYTHONPATH="$PUBLIC_DIR" python3 -B - <<'PY'
from pathlib import Path
import dotfiles_install as installer

target = Path.home() / ".local/bin/to-main-land.sh"
for root, src, dst in installer.merge_mappings([installer.own_layer()]):
    if Path.home() / dst == target:
        installer.link(root / src, target, dry_run=False)
if target.is_symlink():
    print(target.resolve())
PY
)
ok 'installer links the executable hook' "${installed##*$'\n'}" "$HOOK"

for prompt in "$PUBLIC_DIR/claude/commands/implement-task.md" "$PUBLIC_DIR/claude/prompts/revise-step.md"; do
    ok "${prompt##*/} writes the hook's task marker and publishes it" \
        "$(grep -F "\`## What's left\`" "$prompt" | grep -cF 'taskania commit "Update: <slug>"')" 1
done

report
