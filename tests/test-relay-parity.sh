#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check that the Codex and Claude implementer paths relay the same fields."
    echo "Usage: test-relay-parity.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

command_file="$SCRIPT_DIR/../claude/commands/forkwc-implement.md"
schema="$SCRIPT_DIR/../claude/prompts/codex-implement.schema.json"
properties=$(jq -er '.properties | keys[]' "$schema") || exit 1

codex_return=$(awk '
    /^\*\*Claude\.\*\*/ { exit }
    /^\*\*Codex return\.\*\*/ { in_return = 1 }
    in_return
' "$command_file")
claude=$(sed -n '/^\*\*Claude\.\*\*/,$p' "$command_file")
claude_relay=$(awk -v RS='' '/^Dispatching is the work you were given/' <<< "$claude")
codex_relay=$(awk -v RS='' '/^Whatever the status,/' <<< "$codex_return")

codex_bullet() {
    awk -v marker="- \`$1\`:" '
        /^- / || /^[[:space:]]*$/ { in_bullet = index($0, marker) == 1 }
        in_bullet
    ' <<< "$codex_return"
}

contains() {
    local name=$1 body=$2 phrase=$3 found=no
    if grep -Fwq -- "$phrase" <<< "$body"; then found=yes; fi
    ok "$name contains $phrase" "$found" yes
}

# Status selects the branch, codex-claims.sh reads tests_run, git status shows the files.
not_relayed=(status tests_run files_changed)
classified=("${not_relayed[@]}")
while IFS='|' read -r field location phrase extra_phrase; do
    classified+=("$field")
    if [[ "$location" == all ]]; then
        codex_text=$codex_relay
    else
        codex_text=$(codex_bullet "$location")
    fi
    contains "Codex $location $field" "$codex_text" "\`$field\`"
    contains "Claude $field" "$claude_relay" "$phrase"
    if [[ -n "$extra_phrase" ]]; then
        contains "Claude $field" "$claude_relay" "$extra_phrase"
    fi
done <<'FIELDS'
questions|blocked|question
gaps|done|gaps
rulings|all|`Ruling:`|`Rulings: none`
notes|done|tried and rejected|reviewer should know
filed|all|`Filed:`|`Not filed:`
FIELDS

contains "Codex failed gaps" "$(codex_bullet failed)" '`gaps`'
contains "Codex rulings" "$codex_relay" 'Ruling:'
contains "Codex rulings" "$codex_relay" 'Rulings: none'

while IFS= read -r field; do
    ok "schema property $field is classified" \
        "$(printf '%s\n' "${classified[@]}" | grep -Fxc -- "$field")" 1
done <<< "$properties"

report
