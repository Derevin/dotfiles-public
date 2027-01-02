#!/usr/bin/env bash
# Tag an anonymous lab with a task: the rename that turns dlab-tmp1 into
# dlab-238-fix-the-nasty-bug.
#
# The name is the path, so the rename carries the worktree, the container and
# Claude's per-project session dir together. A coder workspace carries its own
# conversation history.
#
# Requires an existing task and never moves queue state: creation and placement
# stay with taskania.
#
# Usage: lab-rename.sh <lab> <task-id>
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Tag an anonymous lab with a task, renaming it to <b>lab-<id>-<slug>."
    echo "Usage: lab-rename.sh <lab> <task-id>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-lib.sh"

OLD="${1:-}"
ID="${2:-}"
if [ -z "$OLD" ] || [ -z "$ID" ]; then
    echo "usage: lab-rename.sh <lab> <task-id>" >&2; exit 2
fi
[[ "$ID" =~ ^[0-9]{3}$ ]] || { echo "lab-rename: task id must be three digits, got '$ID'" >&2; exit 2; }

# Callers read the new name from stdout. Backend output goes to stderr.
lab_is_lab "$OLD" || { echo "lab-rename: $OLD is a legacy fixture — it has no task and cannot be claimed" >&2; exit 1; }
lab_is_anonymous "$OLD" || { echo "lab-rename: $OLD is already claimed" >&2; exit 1; }

lab_resolve "$OLD"
OLD_WORKTREE="$LAB_WORKTREE"
OLD_CONTAINER="$LAB_CONTAINER"
BACKEND="$LAB_BACKEND"
PROJECT="$LAB_PROJECT"

TASK_PATH=$(lab_task_find "$PROJECT" "$ID")
SLUG=$(basename "$TASK_PATH" .md)
SLUG=${SLUG#?"$ID"-}

NEW=$(lab_claimed_name "$BACKEND" "$ID" "$SLUG" "$LAB_PREFIX")
# Pinned: the new name has neither a worktree nor a container yet, so resolving
# it on its own evidence would fall through to the cwd and could land on a
# different project's checkout than the lab we are renaming.
LAB_PROJECT_OVERRIDE="$PROJECT" lab_resolve "$NEW"
NEW_WORKTREE="$LAB_WORKTREE"
NEW_CONTAINER="$LAB_CONTAINER"

move_pin() {
    local dir parent
    if ! dir=$(lab_pin_dir "$PROJECT"); then
        echo "lab-rename: could not locate pin for $OLD" >&2
    elif [[ -e "$dir/$OLD" || -L "$dir/$OLD" ]]; then
        mv -T -- "$dir/$OLD" "$dir/$NEW" >&2 ||
            echo "lab-rename: could not move pin for $OLD to $NEW" >&2
    else
        # A failed existence test can mean an ancestor is unsearchable.
        parent=$dir
        while [[ ! -e "$parent" && ! -L "$parent" ]]; do
            case "$parent" in
                */*) parent=${parent%/*}; parent=${parent:-/} ;;
                *) parent=. ;;
            esac
        done
        if [[ ! -d "$parent" || ! -x "$parent" ]]; then
            echo "lab-rename: could not move pin for $OLD to $NEW: cannot access $dir" >&2
        fi
    fi
}

# Loaded here so the collision check below reuses it. A failure is left to
# lab_task_lab, which asks again and reports it.
[ "$BACKEND" != coder ] || lab_workspaces_load || true

# Keyed on the id, because the checks below compare whole names and a name
# carries the slug: a lab claimed for this task before it was retitled derives a
# different name now and would slip past every one of them. NEW itself is left to
# those checks — they can tell a collision from a claim that died partway, which
# this cannot.
EXISTING=$(lab_task_lab "$BACKEND" "$ID")
if [ -n "$EXISTING" ] && [ "$EXISTING" != "$NEW" ]; then
    echo "lab-rename: task $ID already has the $BACKEND lab $EXISTING" >&2; exit 1
fi

# One lab per (backend, task): a second would need a suffix, and then the id no
# longer identifies the lab. The new worktree standing where the old one has
# already gone is the exception — that is a claim that died partway, so pick it
# up at the backend rather than calling it a collision.
RESUME=0
if [ "$BACKEND" != coder ] && [ -d "$NEW_WORKTREE" ]; then
    if [ -d "$OLD_WORKTREE" ]; then
        echo "lab-rename: $NEW already exists at $NEW_WORKTREE" >&2; exit 1
    fi
    RESUME=1
fi
case "$BACKEND" in
    docker)
        lab_container_exists "$NEW_CONTAINER" && { echo "lab-rename: container $NEW_CONTAINER already exists" >&2; exit 1; }
        # Checked here, not at the recreate below: by then the old container is
        # gone and the worktree has moved, so a provisioner that is missing or
        # has lost its +x would leave a lab with no backend.
        [ -x "$LAB_PROVISIONER" ] || { echo "lab-rename: provisioner not executable: $LAB_PROVISIONER" >&2; exit 1; }
        ;;
    coder) lab_workspace_exists "$NEW_CONTAINER" && { echo "lab-rename: workspace $NEW_CONTAINER already exists" >&2; exit 1; } ;;
esac

# 0. A host lab's Claude session. A session cannot follow its cwd to a new path,
# so it is stopped here and not restarted: the next view to attach with
# --continue copies the conversation from the moved project dir. Typed in that
# session, this script would be killed by the stop partway through.
if [ "$BACKEND" = host ]; then
    if lab_session_inside "$OLD_WORKTREE"; then
        echo "lab-rename: runs inside $OLD's Claude session, which the claim stops — use lab-claim.sh, or another shell" >&2
        exit 1
    fi
    lab_session_stop "$OLD_WORKTREE" || { echo "lab-rename: $OLD not renamed" >&2; exit 1; }
elif [ "$BACKEND" = coder ]; then
    lab_session_stop_backend "$OLD" || { echo "lab-rename: $OLD not renamed" >&2; exit 1; }
fi

# 1. The container. LAB_NAME is baked into a docker container's environment at
# create and `docker rename` cannot change it, while lab_current reads it
# and the provisioner derives the worktree path from it — so the container is
# destroyed and recreated against the moved worktree rather than renamed.
# Nothing is lost: home is a shared volume, code is a bind mount, ~/.claude is a
# host bind mount. Removing it first keeps a stale bind mount from outliving the
# move; if the recreate then fails, re-running the claim resumes from here, as
# does lab-for-task.sh.
if [ "$BACKEND" = docker ] && lab_container_exists "$OLD_CONTAINER"; then
    docker rm -f "$OLD_CONTAINER" >/dev/null
fi

# 2. The worktree — the path IS the name.
if [ "$BACKEND" != coder ] && [ "$RESUME" = 0 ]; then
    [ -d "$OLD_WORKTREE" ] || { echo "lab-rename: no worktree at $OLD_WORKTREE" >&2; exit 1; }
    git -C "$LAB_CHECKOUT" worktree move "$OLD_WORKTREE" "$NEW_WORKTREE" >&2
fi
[ "$BACKEND" = coder ] || move_pin

# 3. Claude's per-project session dir, keyed on the encoded cwd. Without this
# the conversation the claim exists to preserve is stranded under the old name.
# A coder lab keeps its sessions inside the workspace, so there is nothing here
# to move.
if [ "$BACKEND" != coder ]; then
    OLD_PROJ=$(lab_claude_project_dir "$OLD_WORKTREE")
    NEW_PROJ=$(lab_claude_project_dir "$NEW_WORKTREE")
    if [ -d "$OLD_PROJ" ] && [ ! -e "$NEW_PROJ" ]; then
        mv "$OLD_PROJ" "$NEW_PROJ"
    fi
fi

# 4. Recreate the container / rename the workspace.
case "$BACKEND" in
    docker)
        lab_backend_up docker "$NEW" "$NEW_WORKTREE" \
            || { echo "lab-rename: provisioning $NEW failed — run the same claim again to resume it" >&2; exit 1; }
        ;;
    coder)
        coder rename "$OLD_CONTAINER" "$NEW_CONTAINER" -y >&2
        move_pin
        ;;
esac

echo "$NEW"
