#!/usr/bin/env bash
# Destroy a lab's backend and worktree, keeping its conversation history.
#
# Refuses while the lab still holds work: a dirty worktree, a HEAD no remote ref
# can reach, or an attached task in planning, active or stale. --force
# overrides all three. --finished tightens the last one: only a lab whose task is
# done or canceled goes, so an anonymous, todo or groomed one is refused too.
#
# --check runs the guards and stops without destroying anything: exit 0 droppable,
# exit 1 not, the reason on stdout. The picker resolves every lab through it.
#
# Exit 3, in every mode: docker or Coder could not be asked whether the lab has a
# container or workspace. Dropping the rest would strand it, so nothing goes.
#
# Usage: lab-destroy.sh [--force | --finished] [--check] <lab>
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Destroy a lab: its worktree and its container or workspace."
    echo "Usage: lab-destroy.sh [--force | --finished] [--check] <lab>"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-lib.sh"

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
[ -n "$NAME" ] || { echo "usage: lab-destroy.sh [--force | --finished] [--check] <lab>" >&2; exit 2; }
[ "$FORCE" -eq 0 ] || [ "$FINISHED" -eq 0 ] || { echo "lab-destroy: --force and --finished exclude each other" >&2; exit 2; }

lab_resolve "$NAME"

# In check mode the reason is data the picker captures, so it goes to stdout bare;
# a real drop addresses the user, naming the lab and the escape hatch.
refuse() {
    [ "$CHECK" -eq 1 ] && { printf '%s\n' "$1"; exit 1; }
    local hint=" — use --force to drop anyway"
    [ "$FINISHED" -eq 0 ] || hint=""
    echo "lab-destroy: $NAME $1$hint" >&2
    exit 1
}

unreachable() {
    echo "lab-destroy: $NAME not dropped: $LAB_BACKEND could not be reached" >&2
    exit 3
}
case "$LAB_BACKEND" in
    docker) BACKEND_NAMES=$(lab_containers) || unreachable ;;
    coder) lab_workspaces_load || unreachable; BACKEND_NAMES=$LAB_WORKSPACES ;;
    *) BACKEND_NAMES="" ;;
esac

# Uncommitted or unpushed work. The common case is a detached HEAD with no
# branch and no upstream, so the guard is on HEAD itself: reachable from some
# remote ref or it exists only here. A branch with an upstream is the same check
# by another name.
if [ "$FORCE" -eq 0 ]; then
    if [ "$LAB_BACKEND" = coder ]; then
        # A clab's code lives inside the workspace, so the check has to run
        # there. Unreachable means unverifiable, which is not the same as clean.
        state=$(LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-run "$NAME" -- bash -lc '
            test -n "$(git status --porcelain)" && echo dirty
            for r in $(git for-each-ref --format="%(refname)" refs/remotes); do
                git merge-base --is-ancestor HEAD "$r" 2>/dev/null && exit 0
            done
            echo unreachable' 2>/dev/null) \
            || refuse "workspace is not reachable, so its state cannot be checked"
        case "$state" in
            *dirty*) refuse "has uncommitted changes" ;;
            *unreachable*) refuse "has commits no remote ref can reach" ;;
        esac
    elif [ -d "$LAB_WORKTREE" ]; then
        [ -n "$(git -C "$LAB_WORKTREE" status --porcelain)" ] && refuse "has uncommitted changes"
        reachable=0
        while read -r ref; do
            git -C "$LAB_WORKTREE" merge-base --is-ancestor HEAD "$ref" 2>/dev/null && { reachable=1; break; }
        done < <(git -C "$LAB_WORKTREE" for-each-ref --format='%(refname)' refs/remotes)
        [ "$reachable" -eq 1 ] || refuse "has commits no remote ref can reach"
    fi

    # An attached task somebody started and hasn't finished. In todo and planned
    # nobody holds it, and the next claim can make a fresh lab.
    id=$(lab_task_id "$NAME") || true
    if [ -z "$id" ]; then
        [ "$FINISHED" -eq 0 ] || refuse "has no task"
    else
        task_path=$(lab_task_find "$LAB_PROJECT" "$id" todo planning planned active stale done canceled 2>/dev/null) || rc=$?
        # A task that cannot be found is a lab whose task was deleted — nothing
        # left to hold it, though nothing says it was finished either. A task id
        # that resolves to two files is the opposite: one of them may well be in
        # flight, and refusing to guess is the whole point of the ambiguity error.
        case "${rc:-0}" in
            0)
                dir=$(basename "$(dirname "$task_path")")
                case "$dir" in
                    done|canceled) ;;
                    todo|planned) [ "$FINISHED" -eq 0 ] || refuse "is attached to a task in $dir/" ;;
                    *) refuse "is attached to a task in $dir/" ;;
                esac
                ;;
            2) refuse "has an ambiguous task id $id" ;;
            *) [ "$FINISHED" -eq 0 ] || refuse "is attached to task $id, which cannot be found" ;;
        esac
    fi
fi

[ "$CHECK" -eq 1 ] && exit 0

# A host lab's Claude session is the lab's, so it goes with it — first, so no
# worktree is removed from under a live one. Typed in that session, this script
# would be killed by the stop partway through.
if [ "$LAB_BACKEND" = host ]; then
    if lab_session_inside "$LAB_WORKTREE"; then
        echo "lab-destroy: runs inside $NAME's Claude session, which the drop stops — use lab-drop.sh, or another shell" >&2
        exit 1
    fi
    lab_session_stop "$LAB_WORKTREE" || { echo "lab-destroy: $NAME not dropped" >&2; exit 1; }
fi

if grep -qxF "$LAB_CONTAINER" <<< "$BACKEND_NAMES"; then
    case "$LAB_BACKEND" in
        docker) docker rm -f "$LAB_CONTAINER" >/dev/null ;;
        coder) coder delete "$LAB_CONTAINER" -y ;;
    esac
fi

if [ "$LAB_BACKEND" != coder ] && [ -d "$LAB_WORKTREE" ]; then
    git -C "$LAB_CHECKOUT" worktree remove --force "$LAB_WORKTREE"
fi

if pin_dir=$(lab_pin_dir "$LAB_PROJECT") && [[ "$NAME" != */* ]]; then
    rm -f -- "$pin_dir/$NAME" || echo "lab-destroy: could not remove pin for $NAME" >&2
else
    echo "lab-destroy: could not locate pin for $NAME" >&2
fi

echo "dropped $NAME"
