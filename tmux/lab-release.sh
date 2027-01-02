#!/usr/bin/env bash
# Revert a quadrant to a launchpad: a plain shell at the project's main
# checkout with its lab and backend tags cleared.
#
# Releasing is not a teardown. The lab keeps running; only the view goes away.
# The lab's Claude session keeps running. On Docker and Coder, cleanup reaps
# the pane's shell, attach client and other pane-owned processes.
#
# Usage: lab-release.sh [--pane <id>]
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Revert a lab quadrant to a launchpad (the lab keeps running)."
    echo "Usage: lab-release.sh [--pane <id>]"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

PANE=""
[ "${1:-}" = "--pane" ] && { PANE="${2:-}"; shift 2; }

SELF_SOCKET="${TMUX:-}"; SELF_SOCKET="${SELF_SOCKET%%,*}"
export TMUX=
[ -n "$PANE" ] || PANE=$(lab_caller_pane "$SELF_SOCKET")
[ -n "$PANE" ] || { echo "lab-release: no target pane" >&2; exit 1; }

HIDDEN=$(tmux display-message -pt "$PANE" '#{?#{&&:#{@lab_hidden},#{@lab_claude}},#{session_id},}')
if [[ -n "$HIDDEN" ]]; then
    exec tmux detach-client -s "$HIDDEN"
fi

LAB=$(tmux show-options -pvt "$PANE" @lab 2>/dev/null || true)
[ -n "$LAB" ] || { echo "lab-release: pane is already a launchpad"; exit 0; }

CHECKOUT=$(tmux show-options -pvt "$PANE" @lab_checkout 2>/dev/null || true)
if [ -n "$CHECKOUT" ]; then
    cd -- "$CHECKOUT"
    LAB_PROJECT_OVERRIDE=$(lab_project_from_cwd)
fi
lab_resolve "$LAB" || exit 1

# respawn-pane -k below kills the target pane's process group, ours included when
# we were typed into that pane. Everything after it — the untag, the backend —
# would be lost, leaving a plain shell still claiming a lab. Hand the rest to a
# detached copy.
if [ "$PANE" = "${TMUX_PANE:-}" ] && [ -z "${LAB_RELEASE_DETACHED:-}" ]; then
    LAB_RELEASE_DETACHED=1 setsid "$SCRIPT_DIR/lab-release.sh" --pane "$PANE" \
        </dev/null >/dev/null 2>&1 &
    exit 0
fi

LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" setsid lab-cleanup.sh "$LAB" "$PANE" </dev/null >/dev/null 2>&1 &

# respawn-pane with no command re-runs the pane's ORIGINAL one, which attach set
# to `lab-shell <lab>` — the release would hand the lab straight back, and
# lab-shell would re-tag the pane on its way in. A launchpad runs whatever a
# fresh pane runs, so say so: tmux's own rule is default-command, falling back to
# default-shell as a login shell when it is empty.
LAUNCHPAD_CMD=$(tmux show-options -gv default-command 2>/dev/null || true)
if [ -z "$LAUNCHPAD_CMD" ]; then
    LAUNCHPAD_CMD="$(tmux show-options -gv default-shell 2>/dev/null || echo "${SHELL:-/bin/sh}") -l"
fi
# clear first: respawn blanks the visible screen but leaves the dropped lab's
# frame in scrollback. exec keeps the launchpad as the pane's own process.
tmux respawn-pane -k -c "$LAB_CHECKOUT" -t "$PANE" "clear; exec $LAUNCHPAD_CMD"
tmux set-option -pu -t "$PANE" @lab
tmux set-option -pu -t "$PANE" @lab_checkout

# A launchpad names no backend, so the released lab's goes with it. Leaving one
# behind would have the quadrant answering for a lab it no longer shows.
tmux set-option -pu -t "$PANE" @backend
[ "$(tmux show-options -pqv -t "$PANE" @lab_claude)" != 1 ] || lab_untag_window "$PANE"

echo "released $LAB"
