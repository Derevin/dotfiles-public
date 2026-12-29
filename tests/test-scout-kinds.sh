#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that each brief /scout links exists."
    echo "Usage: test-scout-kinds.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
SCOUT="$SCRIPT_DIR/../claude/skills/scout"
SKILL="$SCOUT/SKILL.md"
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }
step() { awk -v n="$1" '/^[0-9]+\. / { on = index($0, n ". ") == 1 } on' "$SKILL"; }

for brief in BRIEF.md QUESTION-BRIEF.md; do
    ok "$brief is linked" "$(has "$(step 3)" "($brief)")" yes
    ok "$brief exists" "$([ -s "$SCOUT/$brief" ] && echo yes || echo no)" yes
done

report
