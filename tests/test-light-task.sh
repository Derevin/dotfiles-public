#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that the tier flags, the acceptance section and the conformance line pass between the prompts of a yolo run."
    echo "Usage: test-light-task.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
CMD="$SCRIPT_DIR/../claude/commands"
has() { grep -Fq -- "$2" <<< "$1" && echo yes || echo no; }
# step <file> <n> — the numbered step's text, up to the next one.
step() { awk -v n="$2" '$0 ~ "^[0-9]+\\. " { on = index($0, n ". ") == 1 } on' "$CMD/$1"; }

ok "a light task gets the section its readers look for" "$(has "$(step yolo-task.md 4)" '`## Acceptance`')" yes
ok "the flag is passed on" "$(has "$(step yolo-task.md 6)" '`--light`')" yes

deep=$(step implement-task.md 6)
first=$(head -n 1 <<< "$deep")
ok "a full task's review gets the flag" "$(has "$first" '`--full` if you carry it')" yes
ok "a light task goes to the Opus reviewer's command" "$(has "$first" '`/fork-review-light`')" yes
ok "that command passes the flag on" "$(has "$(<"$CMD/fork-review-light.md")" '$ARGUMENTS --light')" yes
ok "the planner is told of a full task" "$(has "$(step yolo-task.md 5 | head -n 1)" '`--full` for a full task')" yes
ok "the implementer is told of a full task" "$(has "$(step yolo-task.md 6)" '`--full` for a full one')" yes
ok "a review below full asks for the core line-up" "$(has "$(step fork-review.md 2 | head -n 1)" '`--core` unless you carry `--full`')" yes
ok "the handoff knows the review's conformance line" "$(has "$deep" '`Conformance: not run — light task`')" yes
ok "the return says conformance didn't run" "$(has "$(step fork-review.md 6)" '`Conformance: not run — light task`')" yes

report
