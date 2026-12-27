#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check the bar a discovered fault must clear, and that every step that files one applies it."
    echo "Usage: test-filing-bar.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLAUDE_DIR="$SCRIPT_DIR/../claude"
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }

steps="$CLAUDE_DIR/prompts/implement-steps.md"
bar=$(grep '^- \*\*Bar\.\*\*' "$steps")
ok "normal use clears the bar" "$(has "$bar" 'using the project as intended would hit it')" yes
ok "data loss clears it however rare" "$(has "$bar" 'loses or corrupts data or leaks a secret, however rarely')" yes
ok "a smell is dropped" "$(has "$bar" 'a smell')" yes
ok "a coincidence is dropped" "$(has "$bar" 'takes a coincidence')" yes
ok "a drop goes unmentioned" "$(has "$bar" 'without a mention')" yes
ok "filing has no smell priority" "$(has "$(grep '^- \*\*File\.\*\*' "$steps")" '-p U')" no

ok "the review files by the bar" \
    "$(has "$(grep '^   - Noted `pre-existing`' "$CLAUDE_DIR/commands/fork-review.md")" 'clears the **Bar**')" yes
ok "the exercise's bugs are filed by the bar" \
    "$(has "$(grep '^   File each `B` line' "$CLAUDE_DIR/commands/implement-task.md")" 'clears the **Bar**')" yes
ok "a harness lesson has its own reading of the bar" \
    "$(has "$(grep '^3\. \*\*File harness lessons' "$CLAUDE_DIR/commands/fork-lessons-learned.md")" 'reached the user or lost work')" yes

report
