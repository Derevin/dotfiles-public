#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check which reviewers always run, that each optional one has a trigger, and that a skip reaches the handoff."
    echo "Usage: test-review-roster.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLAUDE_DIR="$SCRIPT_DIR/../claude"
REVIEW="$CLAUDE_DIR/commands/review-branch.md"

# list_after <lead-in> — the bullets between the paragraph opening with it and
# the next paragraph.
list_after() {
    awk -v lead="   $1" '
        index($0, lead) == 1 { on = 1; next }
        on && /^   - / { print; next }
        on && /[^[:space:]]/ { exit }
    ' "$REVIEW"
}
names() { grep -oE '^   - \*\*[a-z-]+-reviewer\*\*' | grep -oE '[a-z-]+-reviewer' | sort | paste -sd' '; }
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }

ok "always run" "$(list_after 'Always run:' | names)" \
    "code-reviewer comment-reviewer silent-failure-reviewer test-reviewer"
optional=$(list_after 'Optional,')
ok "optional" "$(names <<< "$optional")" \
    "architecture-reviewer codex-reviewer perf-reviewer security-reviewer"
while IFS= read -r bullet; do
    ok "$(names <<< "$bullet") has a trigger" "$(has "$bullet" 'Run it when ')" yes
done <<< "$optional"
ok "an optional reviewer is skipped by default" \
    "$(has "$(grep '^   Optional,' "$REVIEW")" 'skipped unless')" yes

# Every agent the review can dispatch is on one of the lists.
for agent in "$CLAUDE_DIR"/agents/*-reviewer.md; do
    agent=$(basename "$agent" .md)
    ok "$agent is on the roster" "$(has "$(<"$REVIEW")" "**$agent**")" yes
done

# The skip line's way to the user: synthesis, triage record, return, handoff.
ok "synthesis ends on the skips" "$(has "$(grep '^   Include any domain-term drift' "$REVIEW")" '`Skipped: none`')" yes
fork="$CLAUDE_DIR/commands/fork-review.md"
ok "the triage header records them" "$(has "$(grep '^5\. \*\*Record\.\*\*' "$fork")" '`Skipped:`')" yes
ok "the return names them" "$(has "$(grep '^   Before listing any \*\*Ask\*\*' "$fork")" '`Skipped: <names>` or `Skipped: none`')" yes
count=$(grep '^      - `Deep review: <n> items fixed\.' "$CLAUDE_DIR/commands/implement-task.md")
ok "the handoff shows them" "$(has "$count" 'Skipped: <names>.')" yes
ok "the handoff omits an empty skip" "$(has "$count" 'without the `Skipped:` part when it returned `Skipped: none`')" yes
ok "the handoff marks a missing skip line" "$(has "$count" '`Skipped: not reported` when it returned neither')" yes

report
