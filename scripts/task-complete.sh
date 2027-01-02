#!/usr/bin/env bash
set -euo pipefail

usage() { echo 'Usage: task-complete.sh [--branch <name>] [<task>] < summary'; }
die() { printf 'task-complete.sh: %s\n' "$*" >&2; exit 1; }

case ${1:-} in
    --help|-h)
        echo 'Complete an active task with a Resolution summary from stdin.'
        usage
        exit 0 ;;
esac
landed_branch=
if [[ ${1:-} == --branch ]]; then
    landed_branch=${2:-}
    [[ -n $landed_branch && $landed_branch != -* ]] || die '--branch needs a name'
    shift 2
fi
[[ $# -le 1 && ${1:-} != -* ]] || { usage >&2; exit 2; }

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$script_dir/lab-lib.sh"
project=$(taskania project 2>&1) || die "taskania project failed: $project"
if [[ $# == 1 ]]; then
    id=$(lab_read_id "$1") || id=
else
    lab=$(lab-current.sh) || lab=
    id=$(lab_task_id "$lab") || id=
fi
task= retry=0
if [[ -n $id ]]; then
    if found=$(lab_task_find "$project" "$id" active 2>&1); then
        task=$found
    elif [[ $? != 1 ]]; then
        die "$found"
    # `taskania done` can fail after the move: this may be its retry.
    elif found=$(lab_task_find "$project" "$id" done 2>&1); then
        task=$found retry=1
    elif [[ $? != 1 ]]; then
        die "$found"
    fi
fi
if [[ -z $task ]]; then
    active=$(taskania list --status active --ids 2>&1) || die "taskania list failed: $active"
    die "expected one active task for ${1:-${lab:-this lab}}."$'\n'"Active tasks:"$'\n'"${active:-none}"
fi

branch=$(git branch --show-current) || die 'cannot read current branch'
detached=0 pr_url=
if [[ -z $branch ]]; then
    detached=1
    branch=$landed_branch
    if [[ -z $branch ]]; then
        branch=$(git reflog --format=%gs | sed -n 's/^checkout: moving from \(.*\) to HEAD$/\1/p') ||
            die 'cannot read checkout history'
        branch=${branch%%$'\n'*}
    fi
    [[ -n $branch ]] || die 'cannot identify the landed branch; supply --branch'
elif pr=$(LC_ALL=C GH_PROMPT_DISABLED=1 gh pr view --json state,url --jq '[.state, .url] | @tsv' 2>&1); then
    IFS=$'\t' read -r state pr_url <<< "$pr"
    [[ $state == MERGED ]] || die "PR for $branch must be MERGED: $pr"
    [[ -n $pr_url && $pr != *$'\n'* ]] || die "cannot read PR URL: $pr"
else
    case "$pr" in
        "no pull requests found for branch \"$branch\""|'no git remotes found'|\
        'none of the git remotes configured for this repository point to a known GitHub host.'*) ;;
        *) die "gh pr view failed: $pr" ;;
    esac
fi

summary=$(cat) || die 'cannot read the Resolution summary'
[[ $summary == *[![:space:]]* ]] || die 'empty Resolution summary'

if (( retry )); then
    grep -qFx "Branch: \`$branch\`" "$task" || die "$task is already done, and not from branch $branch"
fi
if grep -qx '## Resolution' "$task"; then
    printf 'task-complete.sh: %s already has a Resolution; the new summary was not written\n' "$task" >&2
elif [[ $? == 1 ]]; then
    {
        printf '\n## Resolution\n\n%s\n\nBranch: `%s`\n' "$summary" "$branch"
        if [[ -n $pr_url ]]; then printf 'PR: %s\n' "$pr_url"; fi
    } >> "$task" || die "cannot append Resolution to $task"
else
    die "cannot check for a Resolution in $task"
fi
if (( ! retry )); then
    result=$(taskania done "${task##*/}" 2>&1) || die "Resolution is in place; taskania done failed: $result"
    printf '%s\n' "$result"
else
    cd_tasks() { cd -- "$LAB_TASKS_ROOT"; }
    dirty=$(cd_tasks && git status --porcelain -- "$project"/{active,done}/"${task##*/}" 2>&1) ||
        die "cannot read the tasks repo: $dirty"
    if [[ -n $dirty ]]; then
        slug=${task##*/} slug=${slug#*-} slug=${slug%.md}
        result=$(taskania commit "Done: $slug" 2>&1) || die "task is in done/; publishing it failed: $result"
    fi
    # `taskania commit` pushes only what it commits, so an earlier commit needs its own push.
    ahead=$(cd_tasks && git rev-list --count '@{upstream}..HEAD' 2>&1) ||
        die "cannot tell whether the tasks repo is pushed: $ahead"
    if [[ $ahead != 0 ]]; then
        result=$(cd_tasks && git push 2>&1) || die "task is in done/; pushing it failed: $result"
    fi
    printf 'Already in done/, now published: %s\n' "$task"
fi
if (( ! detached )); then
    task-cleanup-branch.sh || die "task completed; branch $branch is still there (cleanup failed)"
fi
