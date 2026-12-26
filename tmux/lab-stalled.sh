#!/usr/bin/env bash
# List the labs whose Claude session was cut off or went quiet mid-work, one
# tab-separated line each:
#   <kind> <lab dir name> <session name> <short id> <told> <detail>
# Host labs of any project, docker and Coder labs of the declared ones. The kind
# is died, unknown, reopened or idle, told apart in the stalled-labs section of
# lab-lib.sh, or unchecked for a Coder workspace that is not running. The short id
# is `-` where the container or workspace has no record of the session. A lab that
# waits for the user is not listed, one whose turn they stopped included. No line
# means no stalled lab in any backend that answered.
#
# --reopen first reopens the session of each died lab, shown nowhere, and its
# line names the session now running. The host cannot message a docker or Coder
# session, so there the reopen carries the message to continue, `reopened` labs
# included, and <told> reads `told` instead of `-`.
#
# Exit 1: a line on stderr, "<lab dir name>: <reason>", for each lab that cannot
# be asked or reopened; "docker: <reason>" or "coder: <reason>" where the whole
# backend cannot be. One that is not installed is skipped.
#
# Exit 2: the host's sessions cannot be listed, and nothing was reopened.
#
# --status prints "<lab dir name> <status>" for each lab named, tab-separated: the
# status its session has in its own backend, or `gone` without a running one.
#
# Usage: lab-stalled.sh [--reopen | --status <lab dir name>... | --help]
set -uo pipefail

usage() { echo "Usage: lab-stalled.sh [--reopen | --status <lab dir name>... | --help]"; }

case "${1:-}:$#" in
    --help:* | -h:*)
        echo "List the labs whose Claude session was cut off or went quiet mid-work."
        usage
        echo
        echo "  --reopen  first reopen the sessions that died, without showing them, and"
        echo "            tell the docker and Coder ones to continue"
        echo "  --status  what the session of each lab named is doing now"
        exit 0 ;;
    :0 | --reopen:1) ;;
    --status:1) usage >&2; exit 2 ;;
    --status:*) ;;
    *) usage >&2; exit 2 ;;
esac

# A Coder workspace is slow to connect to, and a container slow to start.
LAB_QUERY_SECS="${LAB_QUERY_SECS:-30}"
REOPEN_SECS=120
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh" || exit 2
# For the shells lab_ask starts.
export LAB_SESSION_BLANK_ENV

# reopen <worktree> <session-id> — reopen a host lab's session and print
# "<session name>\t<id>". From inside the worktree, which is what tells
# lab_resolve the project: two projects can have a lab of the same name.
reopen() {
    local dir=$1 lab id rows
    cd "$dir" || return 1
    LAB_PROJECT_OVERRIDE=""
    lab=$(lab_host_name "$dir") && lab_resolve "$lab" || return 1
    [ "$LAB_WORKTREE" -ef "$dir" ] || { echo "lab: $lab resolves to $LAB_WORKTREE" >&2; return 1; }
    # lab_session_open would go on with another conversation, or start a blank one.
    [ -f "$(lab_claude_project_dir "$LAB_WORKTREE")/$2.jsonl" ] \
        || { echo "lab: its conversation is gone" >&2; return 1; }
    id=$(lab_session_open "$lab" --continue) || return 1
    rows=$(lab_session_rows "$LAB_WORKTREE" "") \
        || { echo "lab: reopened as $id, but cannot list Claude sessions" >&2; return 1; }
    jq -r --arg id "$id" --arg lab "${dir##*/}" \
        'select(.id == $id) | [(.name // "" | if . == "" then $lab else . end), $id] | join("\t")' <<<"$rows"
}

# tell <worktree> <session-id> — the same for a docker or Coder lab, with the
# message to continue as the prompt.
tell() {
    local key lab id cut="The PC was switched off"
    read -r key lab <<<"$(lab_of_dir "$1")"
    [ "$(lab_backend "$lab")" = docker ] || cut="Your session was cut off"
    id=$(LAB_QUERY_SECS=$REOPEN_SECS lab_ask lab_session_tell "$key" "$lab" "$2" "continue
$cut and your background work died with it, so check first what survived. If you were waiting for my OK, keep waiting.") || return 1
    printf '%s\t%s\n' "${1##*/}" "$id"
}

# status <lab dir name>... — see --status above.
status() {
    local name key lab hosts="" now rc=0
    for name in "$@"; do
        if lab_host_name "$name" >/dev/null; then
            [ -n "$hosts" ] || hosts=$(lab_session_list "") || { echo "$name: cannot list Claude sessions" >&2; rc=1; continue; }
            now=$(jq -r --arg name "$name" 'map(select(.kind == "background" and .pid != null and (.cwd // "" | split("/") | last) == $name))
                | max_by(.startedAt) | if . then .status // "unknown" else "gone" end' <<<"$hosts")
        else
            read -r key lab <<<"$(lab_of_dir "$name")"
            [ -n "$lab" ] || { echo "$name: no such lab" >&2; rc=1; continue; }
            now=$(lab_stalled_ask "$name" lab_session_status "$key" "$lab") \
                || { echo "$name: ${now##*$'\t'}" >&2; rc=1; continue; }
        fi
        printf '%s\t%s\n' "$name" "$now"
    done
    return "$rc"
}

if [ "${1:-}" = --status ]; then
    shift
    status "$@"
    exit
fi

rows=$(lab_stalled) || { echo "lab-stalled: cannot list Claude sessions" >&2; exit 2; }
rows+=$'\n'$(lab_stalled_docker; lab_stalled_coder)

ERRORS=$(mktemp) || exit 2
trap 'rm -f "$ERRORS"' EXIT
rc=0 lines=()
while IFS=$'\t' read -r kind dir name id sid detail; do
    told=- open=""
    case "$kind" in
        "") continue ;;
        failed) echo "${dir##*/}: $detail" >&2; rc=1; continue ;;
        died | reopened)
            if ! lab_host_name "$dir" >/dev/null; then open=tell
            elif [ "$kind" = died ]; then open=reopen; fi ;;
    esac
    if [ -n "$open" ] && [ "${1:-}" = --reopen ]; then
        if ! session=$("$open" "$dir" "$sid" 2>"$ERRORS" </dev/null) || [ -z "$session" ]; then
            reason=$(tr -s '[:cntrl:]' ' ' <"$ERRORS")
            reason=${reason% }
            echo "${dir##*/}: ${reason:-its session did not come back}" >&2
            rc=1
            continue
        fi
        IFS=$'\t' read -r name id <<<"$session"
        [ "$open" = reopen ] || told=told
    fi
    lines+=("$(printf '%s\t%s\t%s\t%s\t%s\t%s' "$kind" "${dir##*/}" "$name" "$id" "$told" "$detail")")
done <<<"$rows"
[ "${#lines[@]}" -eq 0 ] || printf '%s\n' "${lines[@]}"
exit "$rc"
