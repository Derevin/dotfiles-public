#!/usr/bin/env bash
set -euo pipefail

usage() { echo 'Usage: task-brief.sh [--claim todo|planned [--ignore-depends]] <task>'; }
die() { printf 'task-brief.sh: %s\n' "$*" >&2; exit 1; }

case ${1:-} in
    --help|-h)
        echo 'Print an open task and its context index. Optionally claim it first.'
        usage
        exit 0 ;;
esac
claim= ignore_depends=0
if [[ ${1:-} == --claim ]]; then
    claim=${2:-}
    [[ $claim == todo || $claim == planned ]] || die '--claim needs todo or planned'
    shift 2
    if [[ ${1:-} == --ignore-depends ]]; then
        ignore_depends=1
        shift
    fi
fi
[[ $# == 1 && $1 != -* ]] || { usage >&2; exit 2; }

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$script_dir/lab-lib.sh"
id=$(lab_read_id "$1") || die "cannot read a task id from $1"
project=$(taskania project 2>&1) || die "taskania project failed: $project"
if [[ -z $claim ]]; then
    task=$(lab_task_find "$project" "$id") || die 'cannot find open task'
elif task=$(lab_task_find "$project" "$id" "$claim" 2>&1); then
    :
else
    rc=$?
    [[ $rc == 1 ]] || die "$task"
    other=$(lab_task_find "$project" "$id" todo planning planned active stale done canceled 2>&1) ||
        die "$other"
    status=${other%/*}
    die "task $id is in ${status##*/}/, expected $claim/"
fi

if ! sync=$(context-sync.sh 2>&1); then
    printf 'task-brief.sh: context store may be stale: %s\n' "$sync" >&2
fi
context_project=$(find-project.sh 2>&1) || die "find-project.sh failed: $context_project"
case $context_project in
    ''|.|..|.[gG][iI][tT]|*/*|*\\*) die "project must name a single context directory: $context_project" ;;
esac
context="$HOME/repos/context/$context_project"
names=
if [[ -d $context ]]; then
    names=$(cd -- "$context" && find . -maxdepth 2 \( -type f -o -type l \) \
        \( -path './adr/*' -o ! -path './*/*' \) -printf '  %P\n' | LC_ALL=C sort 2>&1) ||
        die "cannot list context in $context: $names"
fi

if [[ -n $claim ]]; then
    if (( ! ignore_depends )); then
        missing=()
        # A fence closes only on its own character, at least as long as it opened.
        deps=$(awk 'match($0, /^ ? ? ?(```+|~~~+)/) {
                run = substr($0, 1, RLENGTH); gsub(/ /, "", run)
                if (fence == "") fence = run
                else if (index(run, fence) == 1 && substr($0, RLENGTH + 1) ~ /^[[:space:]]*$/) fence = ""
                next
            }
            fence == "" && sub(/^Depends:/, "") { printf "%s ", $0 }' "$task") ||
            die "cannot read dependencies in $task"
        IFS=$' \t\r' read -r -a ids <<< "${deps//,/ }"
        for dep in "${ids[@]}"; do
            [[ $dep =~ ^[0-9]{3}$ ]] || die "invalid Depends: id $dep"
            if problem=$(lab_task_find "$project" "$dep" done 2>&1); then
                continue
            elif [[ $? == 1 ]]; then
                missing+=("$dep")
            else
                die "cannot check dependency $dep: $problem"
            fi
        done
        (( ${#missing[@]} == 0 )) || die "dependencies missing from done/: ${missing[*]}"
    fi
    result=$(taskania claim "${task##*/}" 2>&1) || die "taskania claim failed: $result"
    case $claim in
        todo) status=planning ;;
        planned) status=active ;;
    esac
    task=$(lab_task_find "$project" "$id" "$status") || die "claimed task $id but cannot find it in $status/"
else
    status=${task%/*}
    status=${status##*/}
fi

printf 'Project: %s\nTask file: %s\nStatus: %s\nContext: %s\n%s\nTask text:\n' \
    "$project" "$task" "$status" "$context" "${names:-  none}"
cat -- "$task" || die "cannot read task text at $task"
