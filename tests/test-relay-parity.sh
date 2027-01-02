#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Check implementer relay parity and that the harness never references docs/claude.md."
    echo "Usage: test-relay-parity.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
PUBLIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)

command_file="$PUBLIC_DIR/claude/commands/forkwc-implement.md"
schema="$PUBLIC_DIR/claude/prompts/codex-implement.schema.json"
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

# A fix outside the plan has to reach the handoff, or the user merges it unseen.
contains "Claude fixed too" "$claude_relay" '`Fixed too:`'
contains "Codex prompt" "$(grep '^- `filed`' "$PUBLIC_DIR/claude/prompts/codex-implement.md")" '`Fixed too:`'
contains "handoff" "$(grep '^      - `Fixed too:' "$PUBLIC_DIR/claude/commands/implement-task.md")" '`Fixed too:'

# Without --report the relay gets a run id and no claims check or final message.
runs=$(grep -o 'codex-run\.sh [^`]*--schema [^`]*' "$command_file")
ok "implement runs found" "$(grep -c . <<<"$runs")" 2
ok "implement runs without --report" "$(grep -v -- ' --report ' <<<"$runs")" ""

while IFS= read -r field; do
    ok "schema property $field is classified" \
        "$(printf '%s\n' "${classified[@]}" | grep -Fxc -- "$field")" 1
done <<< "$properties"

harness_dirs=("$PUBLIC_DIR/claude")
if [[ -f $PUBLIC_DIR/../dotfiles_install.py ]]; then
    harness_dirs+=("$PUBLIC_DIR/../claude")
fi
references=$(grep -rFl 'docs/claude.md' "${harness_dirs[@]}") || [[ $? -eq 1 ]] || exit 1
ok "harness has no references to the Claude docs" "$references" ""

report
