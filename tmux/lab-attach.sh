#!/usr/bin/env bash
# Take over a pane with a lab: convert a launchpad quadrant into a view of the
# lab, and connect the view to the lab's Claude session.
#
# Usage: lab-attach.sh [--pane <id>] <lab> [claude-arg...]
#   --pane  which pane to take over; default is the just caller, else this pane.
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Take over a pane with a lab and launch Claude in it."
    echo "Usage: lab-attach.sh [--pane <id>] <lab> [claude-arg...]"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

PANE=""
if [ "${1:-}" = "--pane" ]; then PANE="${2:-}"; shift 2; fi
LAB="${1:-}"
[ -n "$LAB" ] || { echo "usage: lab-attach.sh [--pane <id>] <lab> [claude-arg...]" >&2; exit 2; }
shift

# The popup that runs a just recipe is its own tmux server, so bare tmux calls
# have to reach the main one.
SELF_SOCKET="${TMUX:-}"; SELF_SOCKET="${SELF_SOCKET%%,*}"
export TMUX=
[ -n "$PANE" ] || PANE=$(lab_caller_pane "$SELF_SOCKET")
[ -n "$PANE" ] || { echo "lab-attach: no target pane (not in tmux, and no --pane)" >&2; exit 1; }

lab_resolve "$LAB" || exit 1

# Settled before the pane is touched, and before the handoff below, so a failure
# leaves the pane as it was and its reason where whoever ran this can read it.
# That includes starting the container: lab-shell starts it too, but a failure
# there degrades the pane to a host shell, and the Claude launch typed in below
# would run on the host. A container without private session mounts (3) gets a
# pane-owned Claude.
SESSION=${LAB_ATTACH_SESSION:-}
if [ -z "${LAB_ATTACH_DETACHED:-}" ]; then
    rc=0
    SESSION=$(lab_session_open "$LAB" "$@") || rc=$?
    [ "$rc" = 0 ] || [ "$rc" = 3 ] || exit 1
fi

# respawn-pane -k kills the target pane's process group, and when the target is
# the pane we were typed into, that group is ours — the tagging and the Claude
# launch below would both die with the pane they are for.
# Hand the rest to a detached copy that nothing about this pane can reach.
if [ "$PANE" = "${TMUX_PANE:-}" ] && [ -z "${LAB_ATTACH_DETACHED:-}" ]; then
    LAB_ATTACH_DETACHED=1 LAB_ATTACH_SESSION=$SESSION setsid "$SCRIPT_DIR/lab-attach.sh" --pane "$PANE" "$LAB" "$@" \
        </dev/null >/dev/null 2>&1 &
    exit 0
fi

# Reap whatever the pane was showing before: respawn-pane -k only SIGHUPs the
# local docker-exec / coder-ssh client, orphaning everything behind it.
PREV=$(tmux show-options -pvt "$PANE" @lab 2>/dev/null || true)
PREV_CHECKOUT=$(tmux show-options -pvt "$PANE" @lab_checkout 2>/dev/null || true)
if [ -n "$PREV" ] && { [ "$PREV" != "$LAB" ] || ! lab_checkout_matches "$PREV_CHECKOUT" "$LAB_CHECKOUT"; }; then
    lab_cleanup_pane "$PREV" "$PANE" "$PREV_CHECKOUT"
fi
# Another lab in a lab window's Claude pane takes the window from the first.
if [ "$(tmux show-options -pqv -t "$PANE" @lab_claude)" = 1 ]; then
    OWNER=$(tmux show-options -wqv -t "$PANE" @lab_window)
    OWNER_CHECKOUT=$(tmux show-options -wqv -t "$PANE" @lab_window_checkout)
    if [ -n "$OWNER" ] &&
        { [ "$OWNER" != "$LAB" ] || ! lab_checkout_matches "$OWNER_CHECKOUT" "$LAB_CHECKOUT"; }; then
        lab_untag_window "$PANE"
    fi
fi

# Host-side cwd of the pane process: popups (M-j, M-g) resolve the project
# justfile from pane_current_path, and tmux -c needs the dir to exist. A coder
# lab has no host worktree, so the project checkout stands in.
CWD="$LAB_WORKTREE"
[ -d "$CWD" ] || CWD="$LAB_CHECKOUT"
[ -d "$CWD" ] || CWD="$HOME"

tmux respawn-pane -k -c "$CWD" -t "$PANE" "lab-shell $(lab_sq "$LAB")"
tmux set-option -pt "$PANE" @lab "$LAB"
tmux set-option -pt "$PANE" @lab_checkout "$LAB_CHECKOUT"
tmux set-option -pt "$PANE" @backend "$LAB_BACKEND"

# Claude goes in by send-keys, after the pane exists at its final size:
# launching it as the pane command renders it against the pre-split geometry.
# docker exec / coder ssh do not reliably size their pty to the pane either, so
# force the winsize we know is correct right now.
CMD=""
if [ "$LAB_BACKEND" != host ]; then
    read -r H W <<<"$(tmux display-message -p -t "$PANE" '#{pane_height} #{pane_width}')"
    CMD="stty rows $H cols $W; "
fi
if [ -n "$SESSION" ]; then
    tmux send-keys -t "$PANE" "${CMD}claude attach $(lab_arg "$SESSION")" Enter
    exit 0
fi
# A legacy Docker container shares the host's roster. Keep its Claude
# pane-owned and disable the on-demand supervisor.
CMD+="export CLAUDE_CODE_DISABLE_AGENT_VIEW=1; "
CLAUDE_OPTS=(--no-auto-memory)
# A --continue is a relaunch: resume at the session's last effort.
for a in "$@"; do
    if [ "$a" = --continue ]; then CLAUDE_OPTS+=(--recorded-effort); break; fi
done
CMD+=$(lab_claude_cmd ${CLAUDE_OPTS+"${CLAUDE_OPTS[@]}"} "$(lab_head "$LAB")" "$@")
tmux send-keys -t "$PANE" "$CMD" Enter
