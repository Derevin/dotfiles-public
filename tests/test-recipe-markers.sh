#!/usr/bin/env bash
# The M-j chooser (just.sh) reads a recipe's dispatch mode from `@#` body markers
# via `just --show`: `# background` sends it to a dispatch pane that closes on
# success and holds on failure; without it the recipe lands in an interactive
# pane that never closes. A destructive one-shot like drop-lab wants the former —
# it left its pane behind for want of the marker.
#
# Skips where `just` is absent.
#
# Usage: test-recipe-markers.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check the lab recipes carry the @# dispatch markers just.sh reads."
    echo "Usage: test-recipe-markers.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

JUSTFILE="$SCRIPT_DIR/../just/justfile"
command -v just >/dev/null || { echo "just not installed — skipping"; exit 0; }

# The anchor is just.sh's own: `^[[:space:]]*@?#[[:space:]]*<marker>\b`.
marker() {
    if just --justfile "$JUSTFILE" --show "$1" 2>/dev/null \
        | grep -qE "^[[:space:]]*@?#[[:space:]]*$2\b"; then echo y; else echo n; fi
}

# attach carries it already: the control that proves a present marker is seen, so
# drop-lab's answer names the marker, not a broken probe.
ok "attach dispatches to a self-closing pane" "$(marker attach background)" y
ok "drop-lab dispatches to a self-closing pane" "$(marker drop-lab background)" y
ok "drop-lab still runs on the host" "$(marker drop-lab host_only)" y

# go takes over the caller pane (so the workspace lands in place) and stays on the
# host (it drives host windows). background_takeover, not background: the \b anchor
# means a plain `background` probe must not match it.
ok "go takes over the caller pane" "$(marker go background_takeover)" y
ok "go is not plain background" "$(marker go background)" n
ok "go runs on the host" "$(marker go host_only)" y

# A one-shot file write: a dispatch split would only flash over the Claude pane.
ok "lab-status runs in the popup" "$(marker lab-status inline)" y

report
