#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check how /yolo-task picks a light task, what its run leaves out, and how a misjudged one gets the full run."
    echo "Usage: test-light-task.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CMD="$SCRIPT_DIR/../claude/commands"
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }
# step <file> <n> — the numbered step's text, up to the next one.
step() { awk -v n="$2" '$0 ~ "^[0-9]+\\. " { on = index($0, n ". ") == 1 } on' "$CMD/$1"; }

size=$(step yolo-task.md 4)
ok "the driver sizes before planning" "$(has "$size" '**Size.**')" yes
ok "in doubt, a task is not light" "$(has "$size" "in doubt, it isn't one")" yes
ok "an open question rules it out" "$(has "$size" 'always ask')" yes
ok "a costly mistake rules it out" "$(has "$size" 'easy to undo')" yes
ok "a light task skips the planner" "$(has "$size" 'skip step 5')" yes
ok "it still gets acceptance criteria" "$(has "$size" '`## Acceptance`')" yes
ok "the flag is passed on" "$(has "$(step yolo-task.md 6)" '`--light`')" yes

intro=$(sed '/^1\. /,$d' "$CMD/implement-task.md")
ok "lessons learned and exercise are skipped" "$(has "$intro" 'skip steps 7 and 9')" yes
deep=$(step implement-task.md 6)
ok "the review gets the flag" "$(has "$deep" 'and `--light` if you carry it')" yes
ok "no conformance is no verdict" "$(has "$deep" '`Conformance: not run — light task` is no verdict')" yes
ok "a full review ends the light run" "$(has "$deep" 'drop `--light` from here on')" yes
ok "the handoff says the run was light" "$(has "$(step implement-task.md 10)" '`Light task: <why>`')" yes

review=$(step fork-review.md 2)
ok "one reviewer, no dispatch" "$(has "$review" 'Dispatch nobody')" yes
for brief in code test silent-failure comment; do
    ok "it reads the $brief brief" "$(has "$review" "\`$brief-reviewer.md\`")" yes
done
ok "a big diff gets the full review" "$(has "$review" 'Over 300 changed lines')" yes
ok "so does an optional reviewer's trigger" "$(has "$review" "meets an optional reviewer's trigger")" yes
ok "the return says conformance didn't run" "$(has "$(step fork-review.md 6)" '`Conformance: not run — light task`')" yes

report
