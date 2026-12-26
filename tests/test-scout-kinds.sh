#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that /scout picks its model, source count and brief by the kind of run."
    echo "Usage: test-scout-kinds.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
SCOUT="$SCRIPT_DIR/../claude/skills/scout"
SKILL="$SCOUT/SKILL.md"
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }
step() { awk -v n="$1" '/^[0-9]+\. / { on = index($0, n ". ") == 1 } on' "$SKILL"; }

question=$(grep '^- \*\*Question\*\*' "$SKILL")
hunt=$(grep '^- \*\*Idea hunt\*\*' "$SKILL")
ok "a question runs on Haiku" "$(has "$question" 'Haiku')" yes
ok "a question takes few sources" "$(has "$question" '6–10 sources')" yes
ok "a hunt runs on Opus" "$(has "$hunt" 'Opus')" yes
ok "a hunt takes many sources" "$(has "$hunt" '50 sources')" yes
ok "no arguments is a hunt" "$(has "$hunt" 'no arguments')" yes
ok "a count in the arguments wins" "$(has "$(sed '/^## Steps/,$d' "$SKILL")" 'A source count in the arguments wins')" yes

dispatch=$(step 4)
ok "question scouts are dispatched on Haiku" "$(has "$(grep '^   - \*\*Question' <<< "$dispatch")" '`model: haiku`')" yes
ok "hunt scouts are dispatched on Opus" "$(has "$(grep '^   - \*\*Idea hunt' <<< "$dispatch")" '`model: opus`')" yes
ok "a question's figures are checked at the source" "$(has "$(step 5)" 'every figure the answer rests on')" yes
ok "a question is answered before the offers" "$(has "$(step 6)" 'answer first')" yes

for brief in BRIEF.md QUESTION-BRIEF.md; do
    ok "$brief is linked" "$(has "$(step 3)" "($brief)")" yes
    ok "$brief exists" "$([ -s "$SCOUT/$brief" ] && echo yes || echo no)" yes
done

report
