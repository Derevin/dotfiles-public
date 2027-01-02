#!/usr/bin/env bash
# Release a lab's panes on the main server, killing a kept popup's, and destroy
# the lab after checking for work it holds.
#
# --finished drops only a lab whose task is done or canceled.
#
# Exit 1: a guard refused, and --force overrides it. Exit 3: docker or Coder
# could not be asked. Exit 4: the guards passed and the drop itself failed.
#
# Usage: lab-drop.sh [--force | --finished] [--check] <lab>
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Release the lab's panes on the main server, then destroy its worktree and container or workspace."
    echo "Usage: lab-drop.sh [--force | --finished] [--check] <lab>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-view-lib.sh"

ARGS=("$@")
FORCE=0
CHECK=0
FINISHED=0
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=1; shift ;;
        --check) CHECK=1; shift ;;
        --finished) FINISHED=1; shift ;;
        *) break ;;
    esac
done
NAME="${1:-}"
[ -n "$NAME" ] || { echo "usage: lab-drop.sh [--force | --finished] [--check] <lab>" >&2; exit 2; }
[ "$FORCE" -eq 0 ] || [ "$FINISHED" -eq 0 ] || { echo "lab-drop: --force and --finished exclude each other" >&2; exit 2; }

lab_resolve "$NAME"

if [ "$CHECK" -eq 1 ]; then
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" exec lab-destroy.sh "${ARGS[@]}"
fi
# Forced or not, the check comes before any pane is released: --force skips the
# work guards, but a backend that cannot be reached still refuses.
rc=0
GUARDS=(--check)
HINT=" — use --force to drop anyway"
if [ "$FORCE" -eq 1 ]; then GUARDS+=(--force); fi
if [ "$FINISHED" -eq 1 ]; then GUARDS+=(--finished); HINT=""; fi
reason=$(LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-destroy.sh "${GUARDS[@]}" "$NAME") || rc=$?
# Only a guard refusal (exit 1 with a reason) is one --force can override.
if [ "$rc" -eq 1 ] && [ -n "$reason" ]; then
    echo "lab-drop: $NAME $reason$HINT" >&2
    exit 1
fi
[ "$rc" -eq 0 ] || exit "$rc"
trap 'rc=$?; [ "$rc" -ne 1 ] || exit 4' EXIT

# Killing a popup's kept panes can close the one this runs in, and a pane that
# closes as this exits hangs up a copy below before its setsid runs.
trap '' HUP

# Typed in the lab's own Claude, the drop would die with the session it stops.
# A setsid copy is out of the stop's reach; the guards have run, so it forces.
if [ "$LAB_BACKEND" = host ] && lab_session_inside "$LAB_WORKTREE"; then
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" setsid "$SCRIPT_DIR/lab-drop.sh" --force "$NAME" </dev/null >/dev/null 2>&1 &
    echo "dropping $NAME"
    exit 0
fi

PANES=()
while read -r pane; do
    PANES+=("$pane")
    # Releasing the caller respawns it and kills this process group. TMUX_PANE is
    # cleared so the copy does not defer itself again.
    if [ "$pane" = "${TMUX_PANE:-}" ]; then
        LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" TMUX_PANE= setsid "$SCRIPT_DIR/lab-drop.sh" --force "$NAME" </dev/null >/dev/null 2>&1 &
        echo "dropping $NAME"
        exit 0
    fi
done < <(lab_panes_showing "$NAME" "$LAB_CHECKOUT")

FOUND=$(TMUX= lab_window_find "$NAME" "$LAB_CHECKOUT" 2>/dev/null) || [ "${#PANES[@]}" -eq 0 ] ||
    { echo "lab-drop: cannot list tmux windows" >&2; exit 1; }
read -r WINDOW SESSION HIDDEN <<< "$FOUND"
if [ "$HIDDEN" = 1 ]; then
    POPUP_PANES=$(TMUX= tmux list-panes -s -t "$SESSION" -F '#{pane_id} #{@lab} #{@lab_checkout}')
    while read -r pane lab checkout; do
        [ -n "$lab" ] || continue
        lab_cleanup_pane "$lab" "$pane" "$checkout"
    done <<< "$POPUP_PANES"
    TMUX= tmux kill-session -t "$SESSION"
elif [ -n "$WINDOW" ]; then
    # Its Claude pane may be gone, leaving no release to untag it.
    TMUX= tmux set-option -wu -t "$WINDOW" @lab_window \; set-option -wu -t "$WINDOW" @lab_window_checkout
fi
# Release resolves the lab, so the backend still has to exist.
for pane in ${PANES+"${PANES[@]}"}; do
    if [ "$HIDDEN" = 1 ] && ! TMUX= tmux show-options -p -t "$pane" >/dev/null 2>&1; then
        continue
    fi
    lab-release.sh --pane "$pane" >/dev/null
done
LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-destroy.sh --force "$NAME"
