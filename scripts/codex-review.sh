#!/usr/bin/env bash
# Review the branch diff with Codex: a second vendor's read beside the Claude
# reviewers. Codex gets the same review-diff.sh output they do, in a read-only
# sandbox through codex-run.sh, and its findings render to Markdown.
#
# Never fails the review it serves: a missing, failing or silent codex still exits
# 0 and leaves a report saying why, which the synthesizer reads as "no findings".
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Review the branch diff with Codex (gpt-6.2-sol) and write its findings to a report."
    echo "Usage: codex-review.sh <report-path>"
    exit 0
fi

REPORT="${1:?usage: codex-review.sh <report-path>}"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCHEMA="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/prompts/codex-review.schema.json"
# Under the Bash tool's 10-minute ceiling, so the caller sees the report, not a kill.
TIMEOUT=540

mkdir -p "$(dirname "$REPORT")"

unavailable() {
    printf 'Codex review unavailable: %s\n' "$1" > "$REPORT"
    exit 0
}

command -v codex >/dev/null || unavailable "codex not installed"

read -r -d '' PROMPT <<'EOF'
You are one reviewer in a multi-reviewer branch review. Others cover readability,
architecture, performance, tests, security, silent failures and comments. Yours is
correctness: does the change do what it sets out to do?

The diff (merge base to the working tree, untracked files included) is in the
<stdin> block. You are in the repository with read-only access: read the
surrounding code and callers as far as you need to judge a hunk.

Look for wrong behaviour, edge cases the change breaks, regressions in callers,
races, error paths that lose or corrupt state, and contracts the diff breaks.

Report only noteworthy findings, no praise. Not findings: code the diff neither
introduced nor made worse; anything a linter, formatter, compiler or type checker
catches; nitpicks a senior engineer wouldn't raise; code that looks wrong but is
correct once its callers are read; an issue the code explicitly silences, such as
a lint-ignore with a reason.

Trace before claiming: a dangerous-looking pattern is not a finding until you have
followed the value from where it enters to where it is used. Similar code being
wrong elsewhere proves nothing here. Don't grade severity up to make a finding land.

Return a JSON object under the supplied schema. Give each finding its
repo-relative file, working-tree line, severity, problem (what goes wrong and on
what input), fix, evidence, and evidence_detail. For deleted code, cite the
surviving line the deletion breaks. If there is none, use the nearest surviving
line in that file or line 1 of a file that still references it. Set evidence to
REPRODUCED with what you ran and its result, SOURCE with the file:line that shows
it, or REASONED with what you could not confirm. If the change is correct,
return an empty findings array.
EOF

scratch=$(mktemp -d) || unavailable "cannot create scratch directory"
trap 'rm -rf "$scratch"' EXIT
stderr="$scratch/stderr"
json="$scratch/final.json"
rm -f "$REPORT"

{ printf '%s\n\n<stdin>\n' "$PROMPT"; review-diff.sh; printf '</stdin>\n'; } \
    | timeout "$TIMEOUT" "$SCRIPT_DIR/codex-run.sh" -l review -s read-only \
        --max-5h 97 --max-week 100 --schema "$SCHEMA" -o "$json" \
        >/dev/null 2>"$stderr"
rc=${PIPESTATUS[1]}

[ "$rc" -eq 124 ] && unavailable "timed out after ${TIMEOUT}s"
[ "$rc" -ne 0 ] && unavailable "$(sed 's/^codex-run.sh: //' "$stderr")"

jq -er '
    if (.findings | type) != "array" then error("expected a findings array")
    elif .findings == [] then "The change is correct."
    else [.findings[] |
        "### `\(.file):\(.line)` (\(.severity))\n\n\(.problem)\n\nFix: \(.fix)\n\n\(.evidence): \(.evidence_detail)"
    ] | join("\n\n")
    end
' "$json" >"$REPORT" 2>"$stderr" || unavailable "cannot render findings: $(cat "$stderr")"
exit 0
