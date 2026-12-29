#!/usr/bin/env bash
# Claim an anonymous lab for a task and resume its conversation in its panes
# on the main server.
#
# Usage: lab-claim.sh <lab> <task-id>
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Claim an anonymous lab for a task and resume it in its panes on the main server."
    echo "Usage: lab-claim.sh <lab> <task-id>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

OLD="${1:-}"
ID="${2:-}"
if [ -z "$OLD" ] || [ -z "$ID" ]; then
    echo "usage: lab-claim.sh <lab> <task-id>" >&2
    exit 2
fi
# Let the core reject invalid claims before trying to resolve the lab.
if [[ ! "$ID" =~ ^[0-9]{3}$ ]] || ! lab_is_anonymous "$OLD"; then
    exec lab-rename.sh "$OLD" "$ID"
fi

lab_resolve "$OLD"
PROJECT="$LAB_PROJECT"

# The reattach at the end launches a session. By then the old one is stopped.
if [ "$LAB_BACKEND" = host ]; then lab_refuse_idle_launch || exit 1; fi

# Typed in the lab's own Claude, the claim would die with the session the rename
# stops. A setsid copy is out of the stop's reach and can reattach the panes.
# Its output goes nowhere, so a mistyped task id is caught here.
if [ "$LAB_BACKEND" = host ] && lab_session_inside "$LAB_WORKTREE"; then
    lab_task_find "$PROJECT" "$ID" >/dev/null || exit 1
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" setsid "$SCRIPT_DIR/lab-claim.sh" "$OLD" "$ID" </dev/null >/dev/null 2>&1 &
    echo "claiming $OLD"
    exit 0
fi

PANES=()
while read -r pane; do PANES+=("$pane"); done < <(lab_panes_showing "$OLD" "$LAB_CHECKOUT")

declare -A remain=()
if [ "$LAB_BACKEND" = docker ]; then
    # Removing the container ends its exec clients before the panes are reattached.
    for pane in "${PANES[@]}"; do
        remain[$pane]=$(TMUX= tmux show-options -pqvt "$pane" remain-on-exit)
        TMUX= tmux set-option -pt "$pane" remain-on-exit on
    done
fi

if NEW=$(LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-rename.sh "$OLD" "$ID"); then
    :
else
    rc=$?
    if [ "$LAB_BACKEND" = docker ] && lab_container_exists "$LAB_CONTAINER"; then
        for pane in "${PANES[@]}"; do
            if [ -n "${remain[$pane]}" ]; then
                TMUX= tmux set-option -pt "$pane" remain-on-exit "${remain[$pane]}"
            else
                TMUX= tmux set-option -pu -t "$pane" remain-on-exit
            fi
        done
    fi
    exit "$rc"
fi

# The rename moved the worktree out from under a claim typed inside it, and
# lab-attach falls back to the cwd to find an undeclared project.
[ ! -d "$LAB_CHECKOUT" ] || cd "$LAB_CHECKOUT"
SELF=""
for pane in ${PANES+"${PANES[@]}"}; do
    if [ "$pane" = "${TMUX_PANE:-}" ]; then
        SELF="$pane"
    else
        LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-attach.sh --pane "$pane" "$NEW" --continue
        if [ "$LAB_BACKEND" = docker ]; then
            TMUX= tmux set-option -pu -t "$pane" remain-on-exit
        fi
    fi
done
# The caller respawns last so it cannot interrupt the other reattachments.
if [ -n "$SELF" ]; then
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-attach.sh --pane "$SELF" "$NEW" --continue
fi
echo "$NEW"
