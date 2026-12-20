#!/usr/bin/env bash
# The M-j picker fills plan-task's model from its chooser's first line: Fable,
# unless its weekly usage is over 95%, when Opus leads. A stub fable-usage.sh
# on PATH stands for the usage.
#
# Skips where `just` is absent.
#
# Usage: test-plan-task-model.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check plan-task's model chooser leads with Opus once Fable's weekly usage is over 95%."
    echo "Usage: test-plan-task-model.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

JUSTFILE="$SCRIPT_DIR/../just/justfile"
command -v just >/dev/null || { echo "just not installed — skipping"; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export PATH="$TMP:$PATH"

models() {  # [fable usage] — none: usage unknown
    if [ $# -gt 0 ]; then
        printf '#!/bin/sh\necho %s\n' "$1" > "$TMP/fable-usage.sh"
    else
        printf '#!/bin/sh\nexit 1\n' > "$TMP/fable-usage.sh"
    fi
    chmod +x "$TMP/fable-usage.sh"
    just --justfile "$JUSTFILE" _plan-task-model 2>/dev/null | paste -sd' '
}

ok "leads with fable at the cap" "$(models 95)" "fable opus"
ok "leads with opus over the cap" "$(models 96)" "opus fable"
ok "leads with fable when usage is unknown" "$(models)" "fable opus"

report
