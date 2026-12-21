#!/usr/bin/env bash
# Pick a lab to attach. Lists the cwd project's labs (every project's outside a
# repo), by default only those no pane shows yet — none tagged @lab with it on
# the main tmux server. ctrl-a toggles to every lab, attached ones marked. Opens
# on every lab when each is attached already, rather than on an empty list.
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

SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")

is_attached() { grep -qxF -- "$1" "$2/attached"; }

case "${1:-}" in
init)
    STATE=$2
    lab-list.sh --here > "$STATE/labs" 2>/dev/null || true
    # The M-j popup is a tmux server of its own; the panes that matter are the
    # main one's.
    { TMUX= tmux list-panes -a -F '#{@lab}' 2>/dev/null || true; } | sed '/^$/d' | sort -u > "$STATE/attached"
    mode=all
    while read -r name; do
        [ -n "$name" ] || continue
        is_attached "$name" "$STATE" || { mode=unattached; break; }
    done < "$STATE/labs"
    echo "$mode" > "$STATE/mode"
    ;;

render)
    STATE=$2
    mode=$(cat "$STATE/mode")
    while read -r name; do
        [ -n "$name" ] || continue
        if ! is_attached "$name" "$STATE"; then
            printf '%s\n' "$name"
        elif [ "$mode" = all ]; then
            printf '%s\t(attached)\n' "$name"
        fi
    done < "$STATE/labs"
    ;;

header)
    STATE=$2
    if [ "$(cat "$STATE/mode")" = all ]; then
        echo 'ctrl-a: unattached only'
    else
        hidden=0
        while read -r name; do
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
    sel=$("$SELF" render "$STATE" | fzf \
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
