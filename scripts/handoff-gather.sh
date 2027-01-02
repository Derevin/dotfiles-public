#!/usr/bin/env bash
set -uo pipefail

usage() { echo 'Usage: handoff-gather.sh [<task-file>]'; }
case ${1:-} in
    --help|-h)
        echo "Gather gates, Git state, and task and exercise pointers for a handoff."
        usage
        exit 0 ;;
esac
[[ $# -le 1 && ${1:-} != -* ]] || { usage >&2; exit 2; }

branch_info() {
    local branch root executable=no
    branch=$(git branch --show-current) && root=$(git rev-parse --show-toplevel) || return 1
    [[ ! -x "$root/merge-to-main.sh" ]] || executable=yes
    printf '%s\n./merge-to-main.sh executable: %s\n' "${branch:-detached}" "$executable"
}

commits() {
    local base fork
    for base in origin/main origin/master main master; do
        if git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then
            fork=$(git merge-base HEAD "$base") || { echo "cannot find merge base with $base"; return 1; }
            git log --oneline "$fork"..HEAD
            return
        fi
    done
    echo 'cannot find a base branch'
    return 1
}

task_remainder() {
    local task=$1 lab id project script_dir
    if [[ -z $task ]]; then
        lab=$(lab-current.sh) || { echo 'cannot identify the lab task; pass its file'; return 1; }
        script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || return 1
        source "$script_dir/lab-lib.sh" || return 1
        id=$(lab_task_id "$lab") || { echo "cannot read a task id from $lab"; return 1; }
        project=$(taskania project) && task=$(lab_task_find "$project" "$id" active) || return 1
    fi
    if grep -q "^## What's left" "$task"; then
        echo present
    elif [[ $? != 1 ]]; then
        return 1
    fi
}

exercise() {
    local project context
    project=$(find-project.sh) || return 1
    context="$HOME/repos/context/$project"
    if [[ ! -d $context ]]; then
        echo 'no context directory'
    elif [[ ! -e $context/EXERCISE.md ]]; then
        echo 'no EXERCISE.md'
    elif [[ -f $context/EXERCISE.md && -r $context/EXERCISE.md ]]; then
        printf '%s\n' "$context/EXERCISE.md"
    else
        printf 'cannot read %s/EXERCISE.md\n' "$context"
        return 1
    fi
}

failed=0
section() {
    local title=$1 output
    shift
    printf '%s:\n' "$title"
    if output=$("$@" 2>&1); then
        printf '%s\n' "${output:-none}"
    else
        printf 'unavailable: %s\n' "${output:-$* failed}"
        failed=1
    fi
}

section Gate gate-scan.sh
section Status git --no-optional-locks status --short
section Branch branch_info
section Commits commits
section "What's left" task_remainder "${1:-}"
section Exercise exercise
exit "$failed"
