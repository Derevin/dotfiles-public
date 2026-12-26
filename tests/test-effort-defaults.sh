#!/usr/bin/env bash
# The default effort is spelled in lab-lib.sh, settings.json and the justfile,
# where a picker fills the param from its chooser's first line and `just <recipe>`
# from the recipe's own default.
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that every place spelling the default effort agrees."
    echo "Usage: test-effort-defaults.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PUBLIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
source "$PUBLIC_DIR/scripts/lab-lib.sh"

want="medium"
ok "lab launch" "$(lab_claude_cmd x)" "CLAUDE_LABEL=x claude --effort $want"
ok "settings.json" "$(jq -r .effortLevel "$PUBLIC_DIR/claude/settings.json")" "$want"

dump=$(just --justfile "$PUBLIC_DIR/just/justfile" --dump --dump-format json) || exit 1
recipes=$(jq -r '.recipes[] | select(any(.parameters[]; .name == "effort")) | .name' <<< "$dump")
ok "the justfile has effort recipes" "$([ -n "$recipes" ] && echo yes)" yes
for recipe in $recipes; do
    ok "$recipe default" \
        "$(jq -r --arg r "$recipe" '.recipes[$r].parameters[] | select(.name == "effort") | .default' <<< "$dump")" "$want"
    ok "$recipe chooser's first line" \
        "$(just --justfile "$PUBLIC_DIR/just/justfile" "_$recipe-effort" | head -1)" "$want"
done

report
