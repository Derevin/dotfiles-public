#!/usr/bin/env bash
set -euo pipefail

declare -A interval_days=([qa-context]=7 [quality]=7 [claude-md]=7 [test-bloat]=14 [test-echo]=7 [build-cost]=28 [implicit-state]=28)
# A kind listed here runs only where a project tracks its marker at the repo root.
declare -A opt_in_marker=([claude-md]=.claudesweep [test-bloat]=.testsweep [test-echo]=.testsweep [build-cost]=.buildsweep [implicit-state]=.statesweep)
usage() {
    local -a kinds
    local IFS='|'
    mapfile -t kinds < <(printf '%s\n' "${!interval_days[@]}" | LC_ALL=C sort)
    printf 'Usage: sweep.sh [project %s]\n' "${kinds[*]}"
}
if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    echo "Run every due project sweep, or force one project and kind."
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
        if ! valid_project "$1" || [[ -z $2 || ! ${interval_days[$2]:-} ]]; then
            usage >&2
            exit 2
        fi
        ;;
    *) usage >&2; exit 2 ;;
esac

mkdir -p "$state"
# A scheduled run's stdio is /dev/null; keep its own failures somewhere.
[[ $# != 0 ]] || exec 2>>"$state/runner.log"
note() { printf '%s sweep: %s\n' "$(date +%F {lock}>&-)" "$*" >&2; }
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

source "$(dirname "${BASH_SOURCE[0]}" {lock}>&-)/lab-lib.sh" {lock}>&-
lab_conf_load {lock}>&-

checkout_path() {
    local key path
    lab_project_key "$1" key
    path=$(lab_conf_key "$key" CHECKOUT)
    printf '%s\n' "${path:-$HOME/repos/$1}"
}

opted_in() (
    local marker=${opt_in_marker[$2]:-} tracked
    [[ -n $marker ]] || return 0
    exec {lock}>&-
    cd -- "$1" || return 1
    # When Git fails here, the clean-branch check fails too and reports the checkout.
    tracked=$(git ls-files -- "$marker") || return 0
    [[ -n $tracked ]]
)

needs_clean_default_branch() {
    [[ $1 == quality || $1 == claude-md || $1 == test-bloat || $1 == test-echo || $1 == build-cost || $1 == implicit-state ]]
}

on_clean_default_branch() (
    exec {lock}>&-
    cd -- "$1" || return 1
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
)

# The filed list is opt-in: run_sweep compares whole entries, and an edited list is not a new run.
ledger_entries() {
    local file="$store/$1/SWEEPS.md"
    [[ -e $file ]] || return 0
    awk -v filed="${2:-0}" '
        $1 == "-" && $2 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ && $4 == "—" {
            if (filed && match($0, / — filed:[[:space:]]*/)) print $2, $3, substr($0, RSTART + RLENGTH)
            else print $2, $3
        }' "$file"
}

# Match IDs by number: the priority letter can change after filing.
filed_tasks_open() {
    local project=$1 kind=$2 entries=$3 tasks
    if ! tasks=$(taskania list --project "$project" --ids --no-header --status todo planning planned active stale); then
        note "taskania list failed for $kind $project"
        printf '0\n'
        return
    fi
    awk -F '[[:space:],]+' -v kind="$kind" '
        FILENAME == "-" {
            if (match($0, /^[A-Z][0-9]+-/)) open[substr($0, 2, RLENGTH - 2)] = 1
            next
        }
        $2 == kind {
            for (i = 3; i <= NF; i++) {
                id = substr($i, 2)
                if ($i ~ /^[A-Z][0-9]+$/ && id in open) {
                    count++
                    delete open[id]
                }
            }
        }
        END { print count + 0 }
    ' - /dev/fd/3 <<< "$tasks" 3<<< "$entries"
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

session_tokens() (
    local root="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects" id=$1
    shopt -s nullglob
    local -a transcripts=("$root"/*/"$id".jsonl "$root"/*/"$id"/subagents/*.jsonl)
    (( ${#transcripts[@]} > 0 )) || return 1
    # Every line of one message repeats its usage, so count an id once per file.
    # Parsing by line keeps a partial append from losing the rest.
    jq -Rnr '
        reduce (inputs | fromjson? | select(.type == "assistant") | .message
            | select(.id != null and (.usage | type) == "object")
            | [input_filename, .id, .usage]) as [$file, $id, $usage]
            ({seen: {}, input: 0, output: 0, cache_write: 0, cache_read: 0};
            if .seen[$file][$id] then . else
                .seen[$file][$id] = true
                | .input += ($usage.input_tokens // 0)
                | .output += ($usage.output_tokens // 0)
                | .cache_write += ($usage.cache_creation_input_tokens // 0)
                | .cache_read += ($usage.cache_read_input_tokens // 0)
            end)
        | "in=\(.input) out=\(.output) cache_write=\(.cache_write) cache_read=\(.cache_read)"
    ' "${transcripts[@]}"
)

record_run_stats() {
    local status=$1 day=$2 project=$3 kind=$4 seconds=$5 id=$6 verdict=ok tokens
    [[ $status == 0 ]] || verdict=failed
    tokens=$(session_tokens "$id") || tokens=tokens=unknown
    printf '%s %s %s %s %ss %s\n' "$day" "$project" "$kind" "$verdict" "$seconds" "$tokens" >> "$state/runs.log"
}

run_sweep() (
    exec {lock}>&-
    local project=$1 kind=$2 checkout=$3 day head hash_before hash_after ledger_before ledger_after rc=0 log prompt
    local session_id start seconds
    day=$(date +%F)
    log="$state/$project-$kind-$day.log"
    cd -- "$checkout"
    head=$(git rev-parse HEAD)
    hash_before=$(checkout_hash)
    ledger_before=$(ledger_entries "$project")

    case $kind in
        qa-context) prompt="/qa-context $project --file" ;;
        quality) prompt="/quality-sweep $project" ;;
        claude-md) prompt="/claude-md-sweep $project" ;;
        test-bloat) prompt="/test-bloat-sweep $project" ;;
        test-echo) prompt="/test-echo-sweep $project" ;;
        build-cost) prompt="/build-cost-sweep $project" ;;
        implicit-state) prompt="/implicit-state-sweep $project" ;;
    esac
    IFS= read -r session_id < /proc/sys/kernel/random/uuid
    start=$SECONDS
    env -u CLAUDE_LABEL -u TMUX -u TMUX_PANE -u LAB_PANE_ID -u JUST_CALLER_PANE -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT \
        -u CLAUDE_CODE_EFFORT_LEVEL \
        timeout --kill-after=1m 3h claude -p "$prompt" --model opus --effort medium --permission-prompts none \
        --session-id "$session_id" </dev/null >>"$log" 2>&1 || rc=$?
    seconds=$((SECONDS - start))
    trap 'record_run_stats "$?" "$day" "$project" "$kind" "$seconds" "$session_id"' EXIT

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
    checkout=$(checkout_path "$1" {lock}>&-)
    if [[ ! -e $checkout/.git ]]; then
        printf 'sweep: no checkout at %s\n' "$checkout" >&2
        exit 1
    fi
    if ! opted_in "$checkout" "$2"; then
        printf 'sweep: %s requires a tracked %s at %s\n' "$2" "${opt_in_marker[$2]}" "$checkout" >&2
        exit 1
    fi
    if needs_clean_default_branch "$2" && ! on_clean_default_branch "$checkout"; then
        printf 'sweep: %s requires a clean default branch at %s\n' "$2" "$checkout" >&2
        exit 1
    fi
    context-sync.sh {lock}>&-
    run_sweep "$1" "$2" "$checkout"
    exit
fi

declare -A tried=() cap_noted=() date_noted=() cutoffs=()
launch_status=0
while :; do
    context-sync.sh {lock}>&- || { note "context-sync failed"; exit 1; }
    fable-usage.sh --refresh >/dev/null {lock}>&- || note "usage refresh failed"
    if weekly_usage_high {lock}>&-; then break; fi

    today=$(date +%F {lock}>&-)
    for kind in "${!interval_days[@]}"; do
        cutoffs[$kind]=$(date -d "$today ${interval_days[$kind]} days ago" +%F {lock}>&-)
    done
    candidates=()
    for project in "${projects[@]}"; do
        checkout=$(checkout_path "$project" {lock}>&-)
        [[ -e $checkout/.git ]] || continue
        entries=$(ledger_entries "$project" 1 {lock}>&-)
        for kind in "${!interval_days[@]}"; do
            pair="$project $kind"
            [[ ! ${tried[$pair]:-} ]] || continue
            last=$(awk -v kind="$kind" '
                $2 == kind && $1 > latest { latest = $1 }
                END { print (latest ? latest : "0000-00-00") }
            ' <<< "$entries" {lock}>&-)
            [[ $last > ${cutoffs[$kind]} ]] && continue
            opted_in "$checkout" "$kind" || continue
            due=$last
            if [[ $last != 0000-00-00 ]]; then
                count=$(filed_tasks_open "$project" "$kind" "$entries" {lock}>&-)
                if (( count >= 2 )); then
                    if [[ ! ${cap_noted[$pair]:-} ]]; then
                        note "skip $kind $project: $count filed tasks open"
                        cap_noted[$pair]=1
                    fi
                    continue
                fi
                if ! due=$(date -u -d "$last ${interval_days[$kind]} days" +%F 2>/dev/null {lock}>&-); then
                    if [[ ! ${date_noted[$pair]:-} ]]; then
                        note "invalid last-run date for $kind $project: $last"
                        date_noted[$pair]=1
                    fi
                    due=0000-00-00
                fi
            fi
            candidates+=("$due $project $kind")
        done
    done

    (( ${#candidates[@]} > 0 )) || break
    ran=0
    while read -r _ project kind; do
        tried["$project $kind"]=1
        checkout=$(checkout_path "$project" {lock}>&-)
        if needs_clean_default_branch "$kind" && ! on_clean_default_branch "$checkout"; then
            note "skip $kind $project: $checkout is not a clean default branch"
            continue
        fi
        # A conditional call would disable errexit inside run_sweep.
        set +e
        (set -e; run_sweep "$project" "$kind" "$checkout")
        rc=$?
        set -e
        if (( rc != 0 )); then
            note "$kind $project failed"
            launch_status=1
        fi
        ran=1
        break
    done < <(printf '%s\n' "${candidates[@]}" | LC_ALL=C sort -u {lock}>&-)
    (( ran )) || break
done
exit "$launch_status"
