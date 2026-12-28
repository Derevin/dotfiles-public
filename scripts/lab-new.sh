#!/usr/bin/env bash
# Create an anonymous lab and print its name.
#
# The lab is <b>lab-tmp<N> at the lowest free index — where investigation starts
# before it is worth filing. Claiming it later renames it (lab-rename.sh).
#
# Usage: lab-new.sh [host|docker|coder]
#   backend  omit to take the project's default (lab.conf; host without a
#            provisioner).
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Create an anonymous lab (<b>lab-tmp<N>) for the current project and print its name."
    echo "Usage: lab-new.sh [host|docker|coder]"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/lab-lib.sh"

PROJECT="${LAB_PROJECT_OVERRIDE:-}"
[ -n "$PROJECT" ] || PROJECT=$(lab_project_from_cwd) || { echo "lab-new: not in a project checkout" >&2; exit 1; }
lab_project_paths "$PROJECT"

# Most projects only ever use one backend, so the project declares it and the
# argument is for the exception — and one with no provisioner has only host.
# Otherwise nothing declared is not permission to guess: a lab in the wrong
# backend is provisioned, named and claimed before it shows.
WANT="${1:-$LAB_DEFAULT_BACKEND}"
[ -n "$WANT" ] || { echo "lab-new: no backend given, and $PROJECT declares none (see $LAB_CONF)" >&2; exit 2; }
BACKEND=$(lab_backend "$WANT") || { echo "lab-new: unknown backend '$WANT'" >&2; exit 2; }
LETTER=$(lab_backend_letter "$BACKEND")

# Held from the listing until the lab is up: two overlapping runs would pick one
# index, and the loser's cleanup would delete the winner's container or workspace.
LOCK="${XDG_RUNTIME_DIR:-/tmp}/lab-new-$LAB_PROJECT_KEY-$BACKEND.lock"
exec {lock_fd}<>"$LOCK"
flock -n "$lock_fd" || {
    echo "lab-new: waiting for another $BACKEND lab of $PROJECT to be created" >&2
    flock "$lock_fd"
} || { echo "lab-new: could not lock $PROJECT $BACKEND" >&2; exit 1; }

case "$BACKEND" in
    docker) BACKEND_NAMES=$(lab_containers) ;;
    coder) lab_workspaces_load && BACKEND_NAMES=$LAB_WORKSPACES ;;
esac || { echo "lab-new: $BACKEND could not be reached" >&2; exit 1; }

NAME=""
for n in $(seq 1 99); do
    candidate="${LETTER}lab-tmp${n}"
    [ -d "${LAB_CHECKOUT}-${candidate}" ] && continue
    case "$BACKEND" in
        docker|coder) lab_backend_name_listed "$BACKEND" "$LAB_PREFIX$candidate" "$BACKEND_NAMES" && continue ;;
    esac
    NAME="$candidate"; break
done
[ -n "$NAME" ] || { echo "lab-new: no free ${LETTER}lab-tmp index" >&2; exit 1; }

# Tmp indexes are reused and Claude keys conversations on the path, so --continue
# would resume the dropped lab's. Keep that one under a name no lab resolves.
history=$(lab_claude_project_dir "$LAB_CHECKOUT-$NAME")
if [ -d "$history" ]; then
    archive=$(mktemp -d "$history-dropped-XXXXXXXX") || exit 1
    if ! mv -T -- "$history" "$archive"; then
        rmdir -- "$archive"
        exit 1
    fi
fi

# The lock is closed for the call: a background process the provisioner leaves
# would otherwise hold it after this script exits.
lab_provision "$BACKEND" "$NAME" {lock_fd}>&- || exit 1

echo "$NAME"
