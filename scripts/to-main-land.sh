#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    echo 'Land a ready /to-main branch and complete its task before Claude runs.'
    echo 'Usage: to-main-land.sh < hook-payload.json'
    exit 0
fi

cwd=$(jq -ers 'select(length == 1) | .[0] | objects |
    select(.command_name == "to-main" and .command_args == "") |
    .cwd | strings | select(length > 0)' 2>/dev/null) || exit 0
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd -- "$cwd" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd -- "$repo" 2>/dev/null || exit 0
[[ -f merge-to-main.sh && -x merge-to-main.sh ]] || exit 0

not_ready() {
    local reason=${1//$'\r'/ }
    printf 'to-main hook: not landed — %s\n' "${reason//$'\n'/ }"
    exit 0
}

source "$script_dir/lab-lib.sh" 2>/dev/null || not_ready 'cannot load lab-lib.sh'

status=$(git status --porcelain --untracked-files=normal 2>&1) || not_ready "git status failed: $status"
[[ -z "$status" ]] || not_ready 'worktree has uncommitted or untracked changes'
branch=$(git branch --show-current 2>&1) || not_ready "git branch failed: $branch"
[[ -n "$branch" ]] || not_ready 'HEAD is detached'

lab=$(lab-current.sh 2>&1) || not_ready "no lab${lab:+: $lab}"
task_id=$(lab_task_id "$lab") || not_ready "lab $lab has no task id"
active=$(taskania list --status active --ids 2>&1) || not_ready "taskania list failed: $active"
matches=()
while IFS= read -r filename; do
    if [[ "$filename" =~ ^[A-Z]$task_id- ]]; then
        matches+=("$filename")
    fi
done <<< "$active"
[[ ${#matches[@]} == 1 ]] || not_ready "expected one active task for $task_id"
filename=${matches[0]}
project=$(taskania project 2>&1) || not_ready "taskania project failed: $project"
task_file="${TASKS_ROOT:-$HOME/repos/tasks}/$project/active/$filename.md"

check_task() {
    local problem rc
    if problem=$(grep "^## What's left" "$task_file" 2>&1 >/dev/null); then
        echo "task has a ## What's left section"
        return 2
    else
        rc=$?
        if [[ $rc == 1 ]]; then
            return 0
        fi
        printf 'cannot read task: %s\n' "$problem"
        return 1
    fi
}

problem=$(check_task) || not_ready "$problem"
main_ref=$(git for-each-ref --format='%(refname)' refs/heads/main 2>&1) || not_ready "git main lookup failed: $main_ref"
main=main
[[ "$main_ref" == refs/heads/main ]] || main=master
upstream="refs/remotes/origin/$main"
refs=$(git for-each-ref --format='%(refname)' "$upstream" 2>&1) || not_ready "git origin/$main lookup failed: $refs"
exclude=()
if [[ "$refs" == "$upstream" ]]; then exclude+=("^$upstream"); fi
titles=$(git log --reverse --format='- %s' "refs/heads/$main..HEAD" "${exclude[@]}" 2>&1) || not_ready "git log failed: $titles"

log_dir="${XDG_STATE_HOME:-$HOME/.local/state}/to-main-land"
log=$(mkdir -p -- "$log_dir" 2>&1 && mktemp "$log_dir/merge.XXXXXXXX" 2>&1) || not_ready "cannot create merge log: $log"
rc=0
idle-run.sh './merge-to-main.sh' > "$log" 2>&1 || rc=$?
if (( rc != 0 )); then
    output=$(tail -n 100 -- "$log")
    if (( ${#output} > 8000 )); then
        output=${output: -8000}
    fi
    printf '%s\n' "to-main hook: already ran ./merge-to-main.sh (exit $rc)." \
        "Log: $log" \
        'Treat this as the skill’s first merge run and act on the output. Check whether it landed before retrying.' \
        "$output"
    exit 0
fi

landed_incomplete() {
    printf '%s\n' "to-main hook: Landed $branch on $main as $1, but completion failed." \
        "$2" "Skip the skill’s merge step and ${3:-finish task completion by hand}."
    exit 0
}

sha=$(git rev-parse --short HEAD 2>&1) || landed_incomplete 'an unknown commit' "git rev-parse failed: $sha"
problem=$(check_task) || {
    rc=$?
    (( rc != 2 )) || landed_incomplete "$sha" "$problem" 'keep the task active'
    landed_incomplete "$sha" "$problem"
}
problem=$(printf '\n## Resolution\n\nLanded on `%s` as %s, from branch `%s`.\n%s\n' \
    "$main" "$sha" "$branch" "${titles:+$'\n'$titles}" 2>&1 >> "$task_file") ||
    landed_incomplete "$sha" "cannot append Resolution: $problem"
problem=$(taskania done "$filename" 2>&1) ||
    landed_incomplete "$sha" "taskania done failed: $problem"$'\n''The Resolution is already written; do not add another.'

# A batch member can exit before its leader pushes, so its log can't vouch for the push.
remote=$(git for-each-ref --count=1 --contains HEAD --format='%(refname)' refs/remotes 2>/dev/null) || remote=''
warnings=$(sed -n '/^[[:space:]]*warning:/p' "$log")
reason="Landed $branch on $main as $sha; completed $filename."
if [[ -n "$warnings" ]]; then
    reason+=$'\n'"$warnings"
elif [[ -z "$remote" ]]; then
    reason+=' No remote ref reaches it yet.'
else
    reason+=$'\n\nYou can drop this lab.'
fi
# Without the flag Claude Code ends the message with "Original prompt: /to-main".
jq -nc --arg reason "$reason" '{decision:"block", reason:$reason,
    hookSpecificOutput:{hookEventName:"UserPromptExpansion", suppressOriginalPrompt:true}}'
