#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that the --light flag, the acceptance section and the conformance line pass between the prompts of a light run."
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
ok "the review gets the flag" "$(has "$deep" 'and `--light` if you carry it')" yes
ok "the handoff knows the review's conformance line" "$(has "$deep" '`Conformance: not run — light task`')" yes
ok "the return says conformance didn't run" "$(has "$(step fork-review.md 6)" '`Conformance: not run — light task`')" yes

report
