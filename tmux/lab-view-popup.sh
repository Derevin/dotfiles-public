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

CALLER_SESSION=$(tmux display-message -pt "$TMUX_PANE" '#{session_id}')
CWD=$(lab_view_cwd)
FOUND=$(lab_window_find "$LAB" "$LAB_CHECKOUT")
read -r WINDOW SESSION HIDDEN <<< "$FOUND"
if [ -z "$WINDOW" ]; then
    SESSION=$(lab_hidden_session "$CWD" -n "$(lab_window_name "$LAB_PROJECT" "$LAB")" 'exec sleep infinity')
    WINDOW=$(tmux display-message -pt "$SESSION:" '#{window_id}')
    lab_tag_window "$WINDOW" "$LAB" "$LAB_CHECKOUT"
    PANE=$(tmux display-message -pt "$WINDOW" '#{pane_id}')
elif [ "$HIDDEN" = 0 ]; then
    if [ "$(tmux display-message -pt "$SESSION:" '#{session_windows}')" = 1 ]; then
        echo 'lab-view-popup: moving this lab window would close its terminal (the session has no other windows)' >&2
        exit 1
    fi
    SESSION=$(lab_hide_window "$WINDOW" "$SESSION" "$CWD")
elif [ "$(tmux display-message -pt "$SESSION:" '#{session_attached}')" != 0 ]; then
    echo 'lab-view-popup: this lab already has a popup open' >&2
    exit 1
fi

PANE=${PANE:-$(lab_claude_pane "$WINDOW" "$CWD")}
# An ordinary window's attach runs under the pane's id, and respawning the pane
# below would orphan it in the backend.
if [ "$HIDDEN" = 0 ]; then
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" setsid lab-cleanup.sh "$LAB" "$PANE" </dev/null >/dev/null 2>&1 &
fi
lab_tag_claude_pane "$PANE" "$LAB" "$LAB_CHECKOUT" "$LAB_BACKEND"

# Open the lab session outside the popup, so a close during launch leaves it running.
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkfifo "$WORK/ready"
# Open both ways, so neither this nor the write below waits for the popup.
exec 3<>"$WORK/ready"

# The nested tmux client exits 0 whatever this returns, and -E closes the popup
# with it, so a failure waits here to be read.
WAIT="printf 'Opening %s…' $(lab_sq "$LAB"); IFS= read -r cmd < $(lab_sq "$WORK/ready"); printf '\r\033[K'
if [ -n \"\$cmd\" ]; then eval \"\$cmd\"; else cat $(lab_sq "$WORK/err"); false; fi || {
    active=\$(tmux display-message -pt $(lab_sq "$SESSION:$WINDOW") '#{pane_id}')
    tmux select-window -t $(lab_sq "$SESSION:$WINDOW")
    tmux select-pane -t \"\$TMUX_PANE\"
    echo '[press Enter to close]'; read -r _
    tmux select-pane -t \"\$active\"
}
tmux detach-client -s $(lab_sq "$SESSION")
exec sleep infinity"
tmux respawn-pane -k -c "${CWD//#/##}" -t "$PANE" "$WAIT"
tmux display-popup -c "$CLIENT" -d "${CWD//#/##}" -w 100% -h 99% -E \
    "TMUX= tmux -S $(lab_sq "${TMUX%%,*}") attach-session -t $(lab_sq "$SESSION")" 3>&- &
POPUP=$!

rc=0
TAG=""
CLAUDE_SESSION=$(lab_session_open "$LAB" --continue 2>"$WORK/err" 3>&-) || rc=$?
if [ "$rc" -eq 3 ]; then
    echo "lab: its container has no private session mounts, so its Claude needs a pane: attach to it by hand" >> "$WORK/err"
fi
cat "$WORK/err" >&2

CMD=""
if [ "$rc" -eq 0 ]; then
    CMD="LAB_PROJECT_OVERRIDE=$(lab_sq "$LAB_PROJECT_KEY")"
    # An attach can start the host daemon too.
    INNER=$(lab_sq "unset LAB_PROJECT_OVERRIDE; exec claude attach $(lab_arg "$CLAUDE_SESSION")")
    if [ "$LAB_BACKEND" != host ]; then
        TAG="popup-$$-${EPOCHREALTIME:-0}-$RANDOM"
        # Measure the popup's pane before crossing into the backend's pty.
        CMD='size=$(stty size) && set -- $size && '"$CMD LAB_POPUP_TAG=$TAG"
        INNER='"stty rows $1 cols $2; "'$INNER
    fi
    CMD+=" lab-shell $(lab_sq "$LAB") $INNER"
fi
# A fast attach can exit before there is a client to detach. The remote pty
# also needs the attached client's geometry.
while kill -0 "$POPUP" 2>/dev/null; do
    [ "$(tmux display-message -pt "$SESSION:" '#{session_attached}')" = 0 ] || break
    sleep 0.02
done
printf '%s\n' "$CMD" >&3

popup_rc=0
# A terminal that goes away hangs this up too, and the cleanup below still has to run.
trap : HUP
wait "$POPUP" || popup_rc=$?
[ "$rc" -ne 0 ] || rc=$popup_rc

if [ -n "$TAG" ]; then
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" setsid lab-cleanup.sh "$LAB" "$TAG" </dev/null >/dev/null 2>&1 3>&- &
fi
if [ "$(tmux display-message -pt "$SESSION:" '#{session_id}')" = "$SESSION" ]; then
    WINDOWS=$(tmux list-windows -t "$SESSION" -F '#{window_id}')
    while read -r other; do
        [ "$other" != "$WINDOW" ] || continue
        tmux move-window -d -s "$SESSION:$other" -t "$CALLER_SESSION:"
    done <<< "$WINDOWS"
    KEPT=$(tmux list-panes -t "$WINDOW" -F '#{?@lab_claude,,#{pane_id}}')
    if [ -z "${KEPT//$'\n'/}" ]; then
        tmux kill-session -t "$SESSION"
    else
        tmux respawn-pane -k -c "${CWD//#/##}" -t "$PANE" 'exec sleep infinity'
    fi
fi
exit "$rc"
