#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that every reviewer agent is on the roster, that a light review reads the always-run ones, and that a skip reaches the handoff."
    echo "Usage: test-review-roster.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLAUDE_DIR="$SCRIPT_DIR/../claude"
REVIEW="$CLAUDE_DIR/commands/review-branch.md"

has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }

for agent in "$CLAUDE_DIR"/agents/*-reviewer.md; do
    agent=$(basename "$agent" .md)
    ok "$agent is on the roster" "$(has "$(<"$REVIEW")" "**$agent**")" yes
done

fork="$CLAUDE_DIR/commands/fork-review.md"
always=$(awk '
    /^   Always run:/ { on = 1; next }
    on && /^   - / { print; next }
    on && NF { exit }
' "$REVIEW" | grep -oE '^   - \*\*[a-z-]+' | grep -oE '[a-z-]+-reviewer' | sort)
light=$(grep '^   \*\*With `--light`\*\*' "$fork" | grep -oE '`[a-z-]+-reviewer\.md`' | tr -d '`' | sed 's/\.md$//' | sort)
ok "a light review reads the brief of every always-run reviewer" "$light" "${always:-no always-run list}"

# The skip line's way to the user: synthesis, triage record, return, handoff.
ok "synthesis ends on the skips" "$(has "$(grep '^   Include any domain-term drift' "$REVIEW")" '`Skipped: none`')" yes
ok "the triage header records them" "$(has "$(grep '^5\. \*\*Record\.\*\*' "$fork")" '`Skipped:`')" yes
ok "the return names them" "$(has "$(grep '^   Before listing any \*\*Ask\*\*' "$fork")" '`Skipped: <names>` or `Skipped: none`')" yes
count=$(grep '^      - `Deep review: <n> items fixed\.' "$CLAUDE_DIR/commands/implement-task.md")
ok "the handoff shows them" "$(has "$count" 'Skipped: <names>.')" yes
ok "the handoff omits an empty skip" "$(has "$count" 'without the `Skipped:` part when it returned `Skipped: none`')" yes
ok "the handoff marks a missing skip line" "$(has "$count" '`Skipped: not reported` when it returned neither')" yes

report
