#!/usr/bin/env bash
# List the cwd project's labs as lane, name, backend, task, session, dirty,
# ahead, status, reason and task slug, tab-separated. Read each backend without starting it.
set -uo pipefail

usage() {
    echo 'Usage: lab-lanes.sh [--checkout [project] | --default-backend]'
}

case "${1:-}:$#" in
    --help:1 | -h:1)
        echo "List the current project's labs by lane, one tab-separated row per lab."
        usage
        exit 0 ;;
    :0 | --checkout:1 | --checkout:2 | --default-backend:1) ;;
    *) usage >&2; exit 2 ;;
esac

LAB_QUERY_SECS="${LAB_QUERY_SECS:-30}"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-lib.sh" || exit 2

if [ "$#" = 2 ]; then
    lab_conf_load
    checkout=$(lab_conf_key "$(lab_project_key "$2")" CHECKOUT)
    [ -n "$checkout" ] || { echo "lab-lanes: '$2' has no checkout in $LAB_CONF" >&2; exit 2; }
    printf '%s\n' "$checkout"
    exit 0
fi
project=$(lab_project_from_cwd) || { echo 'lab-lanes: not in a project checkout' >&2; exit 2; }
lab_project_paths "$project" "$project" || exit 2
case "${1:-}" in
    --checkout) printf '%s\n' "$LAB_CHECKOUT"; exit 0 ;;
    --default-backend)
        [ -n "$LAB_DEFAULT_BACKEND" ] || { echo "lab-lanes: $project declares no default backend (see $LAB_CONF)" >&2; exit 1; }
        printf '%s\n' "$LAB_DEFAULT_BACKEND"
        exit 0 ;;
esac

# Runs inside the backend too. Print the cwd even if git fails, to distinguish a
# failed query from a failed connection. Status uses the same key as the
# statusline and lab-status.sh.
read_worktree() (
    local cwd root key status="" changes base ahead dirty='?'
    export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1
    cwd=$(pwd -P) || return 1
    root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$cwd
    key=${root//[^a-zA-Z0-9]/-}
    status=$(sed -n -E '1{s/[[:cntrl:]]+/ /g;p;q;}' \
        "${XDG_STATE_HOME:-$HOME/.local/state}/lab-status/$key" 2>/dev/null) || status=""
    if [ "$root" = "$cwd" ] &&
        changes=$(git status --porcelain 2>/dev/null) &&
        base=$(lab_base_branch . 2>/dev/null) &&
        ahead=$(git rev-list --count "refs/remotes/origin/$base..HEAD" 2>/dev/null); then
        dirty=0
        [ -z "$changes" ] || dirty=1
    else
        ahead='?'
    fi
    printf '%s\n%s\n%s\n%s\n' "$cwd" "$dirty" "$ahead" "$status"
)

emit() {
    local reason=$9
    reason=$(printf '%s' "$reason" | tr -s '[:cntrl:]' ' ')
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${@:1:8}" "$reason" "${10:-}"
}

inventory_reason() { printf '%s' "${1##*$'\t'}"; }

docker="" coder="" docker_error="" coder_error="" prefix=""
if [ -x "$LAB_PROVISIONER" ] && [ -n "$LAB_PREFIX" ]; then
    prefix=$LAB_PREFIX
fi
local_names=$(lab_list_names "$LAB_CHECKOUT" "" </dev/null) ||
    { echo 'lab-lanes: cannot list labs' >&2; exit 2; }
if [ -n "$prefix" ] || [[ "$local_names" == d* || "$local_names" == *$'\n'd* ]]; then
    docker=$(lab_stalled_ask docker docker ps -a --format '{{.Names}} {{.State}}') ||
        { docker_error=$(inventory_reason "$docker"); docker=""; }
fi
if [ -n "$prefix" ] || [[ "$local_names" == c* || "$local_names" == *$'\n'c* ]]; then
    raw=$(lab_stalled_ask coder coder list --output json) ||
        coder_error=$(inventory_reason "$raw")
    if [ -z "$coder_error" ]; then
        coder=$(lab_workspace_rows <<<"$raw" 2>/dev/null) ||
            { coder_error='coder list did not print a list of workspaces'; coder=""; }
    fi
fi
inventories="$docker"$'\n'"$coder"
backend_names=$(lab_list_names "" "$prefix" <<<"$(cut -d' ' -f1 <<<"$inventories")") ||
    { echo 'lab-lanes: cannot list labs' >&2; exit 2; }
names=$(sort -u <<<"$local_names"$'\n'"$backend_names") ||
    { echo 'lab-lanes: cannot list labs' >&2; exit 2; }

[ -z "$docker_error" ] || emit broken docker docker - unknown '?' '?' '' "$docker_error"
[ -z "$coder_error" ] || emit broken coder coder - unknown '?' '?' '' "$coder_error"

declare -A docker_state coder_state coder_started
while read -r name state; do
    [ -z "$name" ] || docker_state[$name]=$state
done <<<"$docker"
while read -r name state started; do
    [ -n "$name" ] || continue
    coder_state[$name]=$state
    coder_started[$name]=$started
done <<<"$coder"

boot=$LAB_BOOT_SECS
[ -n "$boot" ] || boot=$(sed -n 's/^btime //p' /proc/stat)

lab_row() {
    local name=$1 backend task=- slug="" task_error="" id task_file rc=0
    local container="$LAB_PREFIX$name" worktree="$LAB_CHECKOUT-$name"
    local status="" dirty='?' ahead='?' cwd="" meta remote=false started="" session_error=""
    local sessions='[]' pick state="" classification stalled="" stall="" session reason="" lane
    local -a info
    backend=$(lab_backend "$name") || return 1
    if id=$(lab_task_id "$name"); then
        # The lookup says "none" for a root it cannot read.
        if [ ! -d "$LAB_TASKS_ROOT" ] || [ ! -r "$LAB_TASKS_ROOT" ]; then rc=3; fi
        [ "$rc" != 0 ] || task_file=$(lab_task_find "$project" "$id" todo planning planned active stale done canceled 2>/dev/null) || rc=$?
        case "$rc" in
            0)
                slug=$(basename "$task_file" .md)
                slug=${slug#*-}
                task_file=${task_file%/*}; task=${task_file##*/} ;;
            1) task=missing ;;
            3) task='?'; task_error="cannot read tasks in $LAB_TASKS_ROOT" ;;
            *) task='?'; task_error="task id $id is ambiguous" ;;
        esac
    fi

    case "$backend" in
        host) sessions=$host_sessions; session_error=$host_error ;;
        docker)
            session_error=$docker_error
            if [ "${docker_state[$container]:-}" = running ]; then
                remote=true
                started=running
            fi ;;
        coder)
            session_error=$coder_error
            if [ -z "$session_error" ]; then
                if [ "${coder_state[$container]:-}" = running ]; then
                    remote=true
                    started=${coder_started[$container]}
                else
                    session_error="workspace is ${coder_state[$container]:-unknown}"
                fi
            fi ;;
    esac

    if [ "$backend" != coder ] && meta=$(cd "$worktree" 2>/dev/null && read_worktree); then
        mapfile -t info <<<"$meta"
        cwd=${info[0]} dirty=${info[1]} ahead=${info[2]}
        if [ "$backend" = host ]; then status=${info[3]:-}; fi
    fi
    if $remote; then
        if meta=$(lab_stalled_ask "$worktree" lab_session_run "$name" bash -c \
            "$(declare -f lab_base_branch read_worktree); LAB_BASE_OVERRIDE=\$1; read_worktree" _ "$LAB_BASE_OVERRIDE"); then
            mapfile -t info <<<"$meta"
            cwd=${info[0]} status=${info[3]:-}
            if [ "$backend" = coder ] || [ ! -d "$worktree" ]; then
                dirty=${info[1]} ahead=${info[2]}
            fi
            if ! sessions=$(lab_stalled_ask "$worktree" lab_session_list "$name" --all); then
                session_error=$(inventory_reason "$sessions")
            fi
        else
            session_error=$(inventory_reason "$meta")
        fi
    fi

    if [ -z "$session_error" ]; then
        local alias=$worktree
        if [ "$backend" = coder ]; then alias=$cwd; fi
        pick=$(lab_session_picks "${cwd:-$worktree}" "$alias" <<<"$sessions") ||
            session_error='cannot select a Claude session'
        classification=$(jq -r '
            if .state == "blocked" or (.pid != null and .status == "waiting") then ["waiting", ""]
            elif .state == "working" then ["working", ""]
            elif .state == "done" or .state == "failed" or .state == "stopped" then ["over", ""]
            else ["unknown", ((.state // "?") | tostring | gsub("[[:cntrl:]]+"; " "))] end
            | join("\u001f")' <<<"$pick") || session_error='cannot read Claude session state'
        IFS=$'\x1f' read -r session state <<<"${classification:-none}"
        if [ "$session" != waiting ]; then
            if [ "$backend" = host ]; then
                if [ -n "$pick" ]; then
                    if stalled=$(lab_stalled_rows "" <<<"[$pick]"); then
                        if [ -n "$stalled" ]; then
                            stalled=$(lab_stalled_ask "$worktree" lab_stalled_session "" "$worktree" "${boot:-0}" "$stalled") ||
                                session_error=$(inventory_reason "$stalled")
                        fi
                    else
                        session_error='cannot check for a stalled session'
                    fi
                fi
            else
                stalled=$(lab_stalled_ask "$worktree" lab_stalled_backend_snapshot "$LAB_PROJECT_KEY" "$name" "$started" "$cwd" "$sessions") ||
                    session_error=$(inventory_reason "$stalled")
            fi
            case "${stalled%%$'\t'*}:$session" in
                died:*) session=stalled stall='session died mid-work' ;;
                unknown:*) session=stalled stall='session died with no record of its work' ;;
                reopened:*) session=stalled stall='cut off by a restart' ;;
                # Finished or stopped early: Claude can list either as working.
                idle:*) session=idle ;;
                *:unknown) session_error=${session_error:-"unrecognized session state: $state"} ;;
            esac
        fi
    fi
    if [ -n "$session_error" ]; then session=unknown; fi
    reason=${session_error:-$task_error}
    if [ -z "$reason" ] && [ "$dirty" = '?' ]; then reason='cannot read git worktree or base ref'; fi
    reason=${reason:-$stall}
    if [ -n "$reason" ]; then lane=broken
    elif [ "$session" = working ]; then lane=working
    elif [ "$session" = waiting ] || [ "$session" = idle ]; then lane=turn
    elif [ "$dirty" = 1 ] || [ "$ahead" -gt 0 ]; then lane=turn
    elif [ "$task" = done ] || [ "$task" = canceled ]; then lane=drop
    else lane=turn
    fi
    emit "$lane" "$name" "$backend" "$task" "$session" "$dirty" "$ahead" "$status" "$reason" "$slug"
}

host_sessions='[]' host_error=""
if [[ "$names" == h* || "$names" == *$'\n'h* ]]; then
    host_sessions=$(lab_stalled_ask host lab_session_list "" --all) ||
        host_error="cannot list Claude sessions: $(inventory_reason "$host_sessions")"
fi

export LAB_PROJECT_KEY
while IFS= read -r name; do
    if [ -n "$name" ]; then lab_row "$name" </dev/null; fi
done <<<"$names"
