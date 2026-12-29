#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "View a lab's Claude session in a tmux popup."
    echo "Usage: lab-view-popup.sh <lab>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

LAB="${1:-}"
[ -n "${TMUX:-}" ] || { echo "lab-view-popup: must run inside tmux" >&2; exit 1; }
[ "$#" -eq 1 ] && [ -n "$LAB" ] || { echo "usage: lab-view-popup.sh <lab>" >&2; exit 2; }
lab_resolve "$LAB"
# A host daemon inherits the launch environment.
unset LAB_PROJECT_OVERRIDE

# tmux prefers the most recent client of the target pane's session. It can
# fall back to another session when the target has no attached client.
CLIENT=$(tmux display-message -pt "${TMUX_PANE:?lab-view-popup: no caller pane}" \
    '#{?#{==:#{session_name},#{client_session}},#{client_name},}')
[ -n "$CLIENT" ] || { echo "lab-view-popup: no attached client for Labania's session" >&2; exit 1; }

CWD="$LAB_WORKTREE"
[ -d "$CWD" ] || CWD="$LAB_CHECKOUT"
[ -d "$CWD" ] || CWD="$HOME"

# The popup opens at once and waits on the pipe for the command to run, an empty
# line meaning the error file has the reason. The session is opened out here, so
# closing the popup early can't cut that off, and a daemon it starts doesn't
# inherit the popup server's scheduler slice.
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkfifo "$WORK/ready"
# Open both ways, so neither this nor the write below waits for the popup.
exec 3<>"$WORK/ready"

# The nested tmux client exits 0 whatever this returns, and -E closes the popup
# with it, so a failure waits here to be read.
WAIT="printf 'Opening %s…' $(lab_sq "$LAB"); IFS= read -r cmd < $(lab_sq "$WORK/ready"); printf '\\r\\033[K'
if [ -n \"\$cmd\" ]; then eval \"\$cmd\"; else cat $(lab_sq "$WORK/err"); false; fi || { echo '[press Enter to close]'; read -r _; }"
tmux display-popup -c "$CLIENT" -d "$CWD" -w 100% -h 99% -E \
    "tmux -L popup -f ~/.tmux-popup.conf new-session $(lab_sq "$WAIT")" 3>&- &
POPUP=$!

rc=0
TAG=""
SESSION=$(lab_session_open "$LAB" --continue 2>"$WORK/err" 3>&-) || rc=$?
if [ "$rc" -eq 3 ]; then
    echo "lab: its container has no private session mounts, so its Claude needs a pane: attach to it by hand" >> "$WORK/err"
fi
cat "$WORK/err" >&2

CMD=""
if [ "$rc" -eq 0 ]; then
    CMD="LAB_PROJECT_OVERRIDE=$(lab_sq "$LAB_PROJECT_KEY")"
    # An attach can start the host daemon too.
    INNER=$(lab_sq "unset LAB_PROJECT_OVERRIDE; exec claude attach $(lab_arg "$SESSION")")
    if [ "$LAB_BACKEND" != host ]; then
        TAG="popup-$$-${EPOCHREALTIME:-0}-$RANDOM"
        # Measure the popup's pane before crossing into the backend's pty.
        CMD='size=$(stty size) && set -- $size && '"$CMD LAB_POPUP_TAG=$TAG"
        INNER='"stty rows $1 cols $2; "'$INNER
    fi
    CMD+=" lab-shell $(lab_sq "$LAB") $INNER"
fi
printf '%s\n' "$CMD" >&3

popup_rc=0
wait "$POPUP" || popup_rc=$?
[ "$rc" -ne 0 ] || rc=$popup_rc

if [ -n "$TAG" ]; then
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" setsid lab-cleanup.sh "$LAB" "$TAG" </dev/null >/dev/null 2>&1 3>&- &
fi
exit "$rc"
