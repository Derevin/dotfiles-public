#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that the bar for filing a discovered fault is defined where the steps that cite it point."
    echo "Usage: test-filing-bar.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLAUDE_DIR="$SCRIPT_DIR/../claude"
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }

ok "the bar is defined once" "$(grep -c '^- \*\*Bar\.\*\*' "$CLAUDE_DIR/prompts/implement-steps.md")" 1
ok "the review files by the bar" \
    "$(has "$(grep '^   - Noted `pre-existing`' "$CLAUDE_DIR/commands/fork-review.md")" '**Bar**')" yes
ok "the exercise's bugs are filed by the bar" \
    "$(has "$(grep '^   File each `B` line' "$CLAUDE_DIR/commands/implement-task.md")" '**Bar**')" yes

report
