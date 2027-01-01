#!/bin/bash
# Branch diff for Claude review skill.
# Outputs commit log, a screen for error handling, and the raw diff (merge-base to
# working tree, untracked files included).

if [[ "${1:-}" == "--help" ]]; then
    echo "Branch diff for review: commits, whether error handling is touched, diff from the merge base (incl. untracked)."
    echo "Usage: review-diff.sh"
    exit 0
fi

for candidate in origin/main origin/master main master; do
    if git rev-parse --verify "$candidate" &>/dev/null; then
        base="$candidate"; break
    fi
done

# Reads a diff; prints "yes (<file>)" for the first file whose change can hide a
# failure, else "no". It clears only source and prose: shell, prompts, config and
# unknown types count whatever they hold, since a failure there has no fixed look.
touches_errors() {
    awk '
        function yes() { print "yes (" file ")"; found = 1; exit }
        /^diff --git / { file = ""; header = 1; next }
        header && /^(---|\+\+\+) / {
            path = $0; sub(/^(---|\+\+\+) /, "", path); sub(/\t$/, "", path)
            if (path != "/dev/null") { sub(/^"?[a-z]\//, "", path); sub(/"$/, "", path); file = path }
            next
        }
        header && /^Binary files / { next }
        /^@@ / {
            header = 0
            source = file ~ /\.(rs|c|cc|cpp|h|hpp|py|js|ts|lua|wgsl|snap|ron)$/
            prose = file ~ /\.(md|txt)$/ && file !~ /(^|\/)(\.?claude|prompts|commands|agents|skills)\// && file !~ /(CLAUDE|AGENTS)\.md$/
            if (!source && !prose) yes()
            next
        }
        !header && source && /^[-+]/ &&
            /\?[;,.)]|\?$|\.ok\(\)|unwrap_or|let _ =|let (Ok|Some|Err)\(|Err\(|_err\(|\|\||filter_map|flatten|\.get\(|catch|except|nodiscard|\(void\)|connect\(|open\(|errno|[Ee]rror|[Ff]ail/ { yes() }
        END { if (!found) print "no" }'
}

merge_base=$(git merge-base HEAD "${base:-origin/main}")

echo "=== COMMITS ==="
git log --oneline "$merge_base"..HEAD

diff_file=$(mktemp) && attributes=$(mktemp) || exit 1
trap 'rm -f "$diff_file" "$attributes"' EXIT

# -W shows each changed function whole, so reviewers needn't open the file for it. It
# needs git's per-language function patterns; without one it can run to the file's end.
code=() plain=()
for pair in rs:rust py:python c:cpp cc:cpp cpp:cpp h:cpp hpp:cpp; do
    echo "*.${pair%:*} diff=${pair#*:}"
    code+=(":(glob)**/*.${pair%:*}")
    plain+=(":(exclude,glob)**/*.${pair%:*}")
done > "$attributes"

{
    git -c core.attributesFile="$attributes" diff -U7 -W -w "$merge_base" -- "${code[@]}" ':(exclude)**/generated/**'
    git diff -U7 -w "$merge_base" -- . "${plain[@]}" ':(exclude)**/generated/**'
    git ls-files --others --exclude-standard -z | grep -zv '/generated/' |
        xargs -0 -r -I{} git diff -U7 -w --no-index -- /dev/null {} 2>/dev/null
} > "$diff_file"

echo ""
echo "Error handling touched: $(touches_errors < "$diff_file")"
echo ""
echo "=== DIFF ==="
cat "$diff_file"
