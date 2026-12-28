#!/usr/bin/env bash
# Keep view dependencies out of the lab core, and session listing in one place.
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that lab core scripts have no tmux dependencies, and that scripts list sessions through lab_session_list."
    echo "Usage: test-lab-boundary.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

matches=$(grep -nE '(^|[^[:alnum:]_])(tmux|TMUX|TMUX_PANE|JUST_CALLER|pane-lib\.sh|@lab|@lab_checkout|@backend|@quadrant|lab-view-lib\.sh|lab_caller_pane|lab_panes_showing|lab_pane_backend|lab_just_caller|lab_recipe_caller)([^[:alnum:]_]|$)' \
    "$SCRIPT_DIR"/../scripts/lab-*.sh)
rc=$?
ok "lab core stays independent of tmux" "$matches" ""
if [ "$rc" -gt 1 ]; then exit "$rc"; fi

# A bare jq reads empty output with exit 0 as no sessions.
direct=$(for script in "$SCRIPT_DIR"/../scripts/*.sh "$SCRIPT_DIR"/../tmux/*.sh; do
    sed -e '/^lab_session_list() {/,/^}/d' -e '/^[[:space:]]*#/d' "$script" \
        | grep -E '[[:space:]]agents[[:space:]].*--json' | sed "s|^|${script##*/}: |"
done)
ok "sessions are listed only by lab_session_list, which fails on empty output: call it instead" "$direct" ""
report
