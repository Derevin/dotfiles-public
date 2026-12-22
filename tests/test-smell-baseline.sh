#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that review prompts reference the shared smell baseline."
    echo "Usage: test-smell-baseline.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CLAUDE_DIR="$SCRIPT_DIR/../claude"

ok "the shared smell baseline exists" "$([ -f "$CLAUDE_DIR/prompts/smell-baseline.md" ] && echo yes || echo no)" yes

# A whole path, optionally ending a clause: smell-baseline.md.bak must not count.
reference="(^|[][[:space:]\`\"'(<])~/\.claude/prompts/smell-baseline\.md[.,:;]?($|[][[:space:]\`\"')>])"
for brief in commands/review-branch.md skills/quality-sweep/SKILL.md agents/code-reviewer.md; do
    ok "$brief references the shared smell baseline" "$(grep -Eq "$reference" "$CLAUDE_DIR/$brief" && echo yes || echo no)" yes
done

report
