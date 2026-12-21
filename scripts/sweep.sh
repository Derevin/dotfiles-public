#!/usr/bin/env bash
set -euo pipefail

usage() { echo "Usage: sweep.sh [project qa-context|quality]"; }
if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    echo "Run the next due project sweep, or force one project and kind."
    usage
    exit 0
fi

valid_project() { [[ $1 =~ ^[A-Za-z0-9_.-]+$ && $1 != . && $1 != .. && ${1,,} != .git ]]; }

config="$HOME/.config/dotfiles/sweeps.conf"
state="$HOME/.local/state/sweeps"
store="$HOME/repos/context"
projects=()
case $# in
    0)
        [[ -f $config ]] || exit 0
        while IFS= read -r line || [[ -n $line ]]; do
            read -r project extra <<< "${line%%#*}"
            if [[ -z $extra ]] && valid_project "$project"; then
                projects+=("$project")
            fi
        done < "$config"
        [[ ${#projects[@]} -gt 0 ]] || exit 0
        ;;
    2)
        if ! valid_project "$1" || [[ $2 != qa-context && $2 != quality ]]; then
            usage >&2
            exit 2
        fi
        ;;
    *) usage >&2; exit 2 ;;
esac

mkdir -p "$state"
# A scheduled run's stdio is /dev/null; keep its own failures somewhere.
[[ $# != 0 ]] || exec 2>>"$state/runner.log"
note() { printf '%s sweep: %s\n' "$(date +%F)" "$*" >&2; }
# Children get `{lock}>&-`: a descendant outliving the run must not hold the lock.
exec {lock}>"$state/sweep.lock"
lock_status=0
flock -n -E 75 "$lock" || lock_status=$?
[[ $lock_status != 75 ]] || exit 0
[[ $lock_status == 0 ]] || exit "$lock_status"

weekly_usage_high() {
    local reset
    reset=$(jq -er '.limits[]? | select(.kind == "weekly_all" and (.percent | type) == "number")
        | select(.percent > 80) | (.resets_at // "null")' "$HOME/.cache/claude-usage.json" 2>/dev/null) || return 1
    if reset=$(date -d "$reset" +%s 2>/dev/null); then
        # The API can stamp a reset a fraction of a second before the intended minute.
        (( (reset + 30) / 60 * 60 > $(date +%s) ))
    else
        return 0
    fi
}

if [[ $# == 0 ]] && weekly_usage_high; then
    exit 0
fi

source "$(dirname "${BASH_SOURCE[0]}")/lab-lib.sh"
lab_conf_load

checkout_path() {
    local key path
    lab_project_key "$1" key
    path=$(lab_conf_key "$key" CHECKOUT)
    printf '%s\n' "${path:-$HOME/repos/$1}"
}

on_clean_default_branch() {
    local default branch status
    branch=$(git symbolic-ref --quiet --short HEAD) || return 1
    if default=$(git symbolic-ref --quiet refs/remotes/origin/HEAD); then
        default=${default#refs/remotes/origin/}
    else
        local ref
        for ref in refs/remotes/origin/master refs/remotes/origin/main refs/heads/master refs/heads/main; do
            if git show-ref --verify --quiet "$ref"; then
                default=${ref##*/}
                break
            fi
        done
    fi
    [[ $branch == "$default" ]] || return 1
    status=$(git status --porcelain --untracked-files=all) && [[ -z $status ]]
}

ledger_entries() {
    local file="$store/$1/SWEEPS.md"
    [[ -e $file ]] || return 0
    awk '$1 == "-" && $2 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ &&
        ($3 == "quality" || $3 == "qa-context") && $4 == "—" { print $2, $3 }' "$file"
}

# A symlink is hashed by its target path: following it fails on a directory or a
# missing target.
untracked_digests() {
    local file
    while IFS= read -r -d '' file; do
        if [[ -L $file ]]; then
            printf 'link %s -> %s\n' "$file" "$(readlink -- "$file")"
        else
            sha256sum -- "$file" || return
        fi
    done < <(git ls-files --others --exclude-standard -z)
}

checkout_hash() {
    {
        git status --porcelain --untracked-files=all &&
            git diff --no-ext-diff --no-textconv --binary HEAD -- &&
            untracked_digests
    } | sha256sum
}

run_sweep() (
    local project=$1 kind=$2 checkout=$3 day head hash_before hash_after ledger_before ledger_after rc=0 log prompt
    day=$(date +%F)
    log="$state/$project-$kind-$day.log"
    cd -- "$checkout"
    head=$(git rev-parse HEAD)
    hash_before=$(checkout_hash)
    ledger_before=$(ledger_entries "$project")

    case $kind in
        qa-context) prompt="/qa-context $project --file" ;;
        quality) prompt="/quality-sweep $project" ;;
    esac
    env -u CLAUDE_LABEL -u TMUX -u TMUX_PANE -u LAB_PANE_ID -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT \
        timeout --kill-after=1m 3h claude -p "$prompt" --model opus --effort medium --permission-prompts none \
        </dev/null >>"$log" 2>&1 {lock}>&- || rc=$?

    if [[ $(git rev-parse HEAD 2>>"$log") != "$head" ]] ||
        ! hash_after=$(checkout_hash 2>>"$log") || [[ $hash_after != "$hash_before" ]]; then
        printf 'sweep: CHECKOUT CHANGED %s\n' "$checkout" >> "$log"
        return 1
    fi

    ledger_after=$(ledger_entries "$project")
    if ! awk -v kind="$kind" -v start="$day" -v end="$(date +%F)" -v before="$ledger_before" '
        BEGIN {
            n = split(before, lines, "\n")
            for (i = 1; i <= n; i++) count[lines[i]]++
        }
        $2 == kind && ($1 == start || $1 == end) && --count[$0] < 0 { added = 1 }
        END { exit !added }
    ' <<< "$ledger_after"; then
        if [[ $(tail -n 1 "$log") != "Sweep failed:"* ]]; then
            printf 'sweep: no new ledger entry (claude exit %s)\n' "$rc" >> "$log"
        fi
        return 1
    fi
)

if [[ $# == 2 ]]; then
    checkout=$(checkout_path "$1")
    if [[ ! -e $checkout/.git ]]; then
        printf 'sweep: no checkout at %s\n' "$checkout" >&2
        exit 1
    fi
    if [[ $2 == quality ]] && ! (cd -- "$checkout" && on_clean_default_branch); then
        printf 'sweep: quality requires a clean default branch at %s\n' "$checkout" >&2
        exit 1
    fi
    context-sync.sh {lock}>&-
    run_sweep "$1" "$2" "$checkout"
    exit
fi

context-sync.sh {lock}>&- || { note "context-sync failed"; exit 1; }
today=$(date +%F)
cutoff=$(date -d "$today 7 days ago" +%F)
candidates=()
for project in "${projects[@]}"; do
    entries=$(ledger_entries "$project")
    # One sweep per day across all projects, not per project.
    [[ $'\n'$entries != *$'\n'"$today "* ]] || exit 0
    checkout=$(checkout_path "$project")
    [[ -e $checkout/.git ]] || continue
    for kind in qa-context quality; do
        last=$(awk -v kind="$kind" '
            $2 == kind && $1 > latest { latest = $1 }
            END { print (latest ? latest : "0000-00-00") }
        ' <<< "$entries")
        if [[ $last < "$cutoff" || $last == "$cutoff" ]]; then
            candidates+=("$last $project $kind")
        fi
    done
done

[[ ${#candidates[@]} -gt 0 ]] || exit 0
while read -r _ project kind; do
    checkout=$(checkout_path "$project")
    if [[ $kind == quality ]] && ! (cd -- "$checkout" && on_clean_default_branch); then
        note "skip quality $project: $checkout is not a clean default branch"
        continue
    fi
    run_sweep "$project" "$kind" "$checkout"
    exit
done < <(printf '%s\n' "${candidates[@]}" | LC_ALL=C sort -u)
