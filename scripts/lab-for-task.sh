#!/usr/bin/env bash
# Find or provision the lab for a task and print its name. A docker lab found
# without its container gets one, over the worktree it has.
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Find or create a task's lab and print its name."
    echo "Usage: lab-for-task.sh <task-id> [backend]"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-lib.sh"

# A chooser shows a readable N238-slug, not three bare digits; read the id back
# out of whatever form it arrives in.
RAW="${1:-}"
[ -n "$RAW" ] || { echo "usage: lab-for-task.sh <task-id> [backend]" >&2; exit 2; }
ID=$(lab_read_id "$RAW") || { echo "lab-for-task: cannot read a three-digit task id out of '$RAW'" >&2; exit 2; }

PROJECT=$(lab_project_from_cwd) || { echo "lab-for-task: not in a project checkout" >&2; exit 1; }
lab_project_paths "$PROJECT"

WANT=$(lab_backend_fallback "${2:-}")
[ -n "$WANT" ] || { echo "lab-for-task: no backend given, and $PROJECT declares none (see $LAB_CONF)" >&2; exit 1; }
BACKEND=$(lab_backend "$WANT") || { echo "lab-for-task: unknown backend '$WANT'" >&2; exit 1; }

# A missing or ambiguous task would strand an anonymous lab.
lab_task_find "$PROJECT" "$ID" >/dev/null

# One lab per (backend, task), keyed on the id. A task retitled since its lab was
# claimed derives a different name now, and asking after that name would mint a
# second lab beside the one already holding the work. The lab keeps the name it
# was claimed under: the slug was never the identity.
NAME=$(lab_task_lab "$BACKEND" "$ID")
if [ -z "$NAME" ]; then
    NEW=$(LAB_PROJECT_OVERRIDE="$PROJECT" lab-new.sh "$BACKEND")
    LAB_PROJECT_OVERRIDE="$PROJECT" lab-rename.sh "$NEW" "$ID"
    exit
fi

# A docker prune, or a claim that died partway, leaves the worktree, and the work
# in it, with no container.
if [ "$BACKEND" = docker ]; then
    CONTAINERS=$(lab_containers) || { echo "lab-for-task: $NAME may need its container rebuilt, but docker could not be reached" >&2; exit 1; }
    if ! grep -qxF "$LAB_PREFIX$NAME" <<< "$CONTAINERS"; then
        [ -x "$LAB_PROVISIONER" ] || { echo "lab-for-task: provisioner not executable: $LAB_PROVISIONER" >&2; exit 1; }
        echo "lab-for-task: $NAME has no container — provisioning one" >&2
        lab_backend_up docker "$NAME" "$LAB_CHECKOUT-$NAME" \
            || { echo "lab-for-task: provisioning $NAME failed; its worktree is untouched" >&2; exit 1; }
    fi
fi
echo "$NAME"
