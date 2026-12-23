#!/usr/bin/env bash
# Pick a lab to attach. Lists the cwd project's labs (every project's outside a
# repo), by default only those no pane shows yet — none tagged @lab with it on
# the main tmux server. ctrl-a toggles to every lab, attached ones marked. Opens
# on every lab when each is attached already, rather than on an empty list.
# A claimed lab's row carries its task's status, e.g. (active), and rows sort by
# it, live work nearest the prompt and stale tasks farthest.
#
# Any @lab pane counts, so a lab shown only in an inflight window's shell is
# attached too.
#
# Prints the chosen lab name on stdout, nothing on abort. The internal
# subcommands (init/render/header/toggle) are how fzf calls back in; they are
# not meant for direct use.
#
# Usage: lab-attach-pick.sh
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Pick a lab no pane shows yet (ctrl-a shows all); prints the chosen name."
    echo "Usage: lab-attach-pick.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SELF=$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")

is_attached() { grep -qxF -- "$1" "$2/attached"; }

# task_state <lab> — set TASK_STATE to the status of the lab's task and TASK_FILE
# to its filename, both empty for a lab without one. Variables, not stdout:
# lab_resolve caches the project per process, which a command substitution would
# throw away for every lab.
task_state() {
    local id path rc=0
    TASK_STATE="" TASK_FILE=""
    id=$(lab_task_id "$1") || return 0
    lab_resolve "$1" 2>/dev/null || { TASK_STATE="unknown project"; return 0; }
    path=$(lab_task_find "$LAB_PROJECT" "$id" todo planning planned active stale done canceled 2>/dev/null) || rc=$?
    case "$rc" in
        0) TASK_FILE=${path##*/}; path=${path%/*}; TASK_STATE=${path##*/} ;;
        2) TASK_STATE="ambiguous task" ;;
        *) TASK_STATE="task not found" ;;
    esac
}

# state_rank <state> — set STATE_RANK, the row order. Taskania's section order,
# except stale goes last: there it sits above todo.
state_rank() {
    case "$1" in
        active)   STATE_RANK=0 ;;
        planned)  STATE_RANK=1 ;;
        planning) STATE_RANK=2 ;;
        "")       STATE_RANK=3 ;;
        todo)     STATE_RANK=4 ;;
        done)     STATE_RANK=5 ;;
        canceled) STATE_RANK=6 ;;
        stale)    STATE_RANK=8 ;;
        *)        STATE_RANK=7 ;;   # no single task found
    esac
}

case "${1:-}" in
init)
    STATE=$2
    # lab-lib.sh sits beside this script once installed; in the repo the tmux and
    # script helpers are kept apart, and the private tmux scripts a level further.
    for d in "$SCRIPT_DIR" "$SCRIPT_DIR/../scripts" "$SCRIPT_DIR/../public/scripts"; do
        [ -f "$d/lab-lib.sh" ] && { source "$d/lab-lib.sh"; break; }
    done
    declare -F lab_resolve >/dev/null || { echo "lab-attach-pick: cannot find lab-lib.sh" >&2; exit 1; }
    { lab-list.sh --here 2>/dev/null || true; } | while read -r name; do
        [ -n "$name" ] || continue
        task_state "$name"
        state_rank "$TASK_STATE"
        printf '%s\t%s\t%s\t%s\n' "$STATE_RANK" "$TASK_FILE" "$name" "$TASK_STATE"
    done | LC_ALL=C sort -s -t $'\t' -k1,1n -k2,2 | cut -f3- > "$STATE/labs"
    # The M-j popup is a tmux server of its own; the panes that matter are the
    # main one's.
    { TMUX= tmux list-panes -a -F '#{@lab}' 2>/dev/null || true; } | sed '/^$/d' | sort -u > "$STATE/attached"
    mode=all
    while IFS=$'\t' read -r name _; do
        [ -n "$name" ] || continue
        is_attached "$name" "$STATE" || { mode=unattached; break; }
    done < "$STATE/labs"
    echo "$mode" > "$STATE/mode"
    ;;

render)
    STATE=$2
    mode=$(cat "$STATE/mode")
    while IFS=$'\t' read -r name note; do
        [ -n "$name" ] || continue
        if is_attached "$name" "$STATE"; then
            [ "$mode" = all ] || continue
            note="${note:+$note, }attached"
        fi
        printf '%s\t%s\n' "$name" "${note:+($note)}"
    done < "$STATE/labs"
    ;;

header)
    STATE=$2
    if [ "$(cat "$STATE/mode")" = all ]; then
        echo 'ctrl-a: unattached only'
    else
        hidden=0
        while IFS=$'\t' read -r name _; do
            [ -n "$name" ] || continue
            if is_attached "$name" "$STATE"; then hidden=$((hidden + 1)); fi
        done < "$STATE/labs"
        printf 'ctrl-a: show all   |   %d attached hidden\n' "$hidden"
    fi
    ;;

toggle)
    STATE=$2
    if [ "$(cat "$STATE/mode")" = all ]; then
        echo unattached > "$STATE/mode"
    else
        echo all > "$STATE/mode"
    fi
    ;;

"")
    STATE=$(mktemp -d "${TMPDIR:-/tmp}/lab-attach-pick.XXXXXX")
    trap 'rm -rf "$STATE"' EXIT
    "$SELF" init "$STATE"
    if [ ! -s "$STATE/labs" ]; then
        echo "lab-attach-pick: no labs to attach" >&2
        exit 0
    fi
    # Tab stop past the longest name, so the notes line up in a column.
    width=$(cut -f1 "$STATE/labs" | wc -L)
    sel=$("$SELF" render "$STATE" | fzf \
        --tabstop $((width + 2)) \
        --prompt 'attach lab> ' \
        --header-first \
        --bind "start:transform-header($SELF header $STATE)" \
        --bind "ctrl-a:execute-silent($SELF toggle $STATE)+reload($SELF render $STATE)+transform-header($SELF header $STATE)" \
    ) || sel=""
    name=$(printf '%s' "$sel" | cut -f1)
    # Abort is not an error: the caller reads it off the empty stdout.
    if [ -n "$name" ]; then printf '%s\n' "$name"; fi
    ;;

*)
    echo "lab-attach-pick: unknown subcommand '$1'" >&2
    exit 2
    ;;
esac
