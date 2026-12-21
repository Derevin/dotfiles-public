#!/usr/bin/env bash
# Scans the branch diff for gate weakening: a change that could get Local CI
# green by loosening a check instead of fixing the code. One line per hit,
# `<file>:<line> — <kind> — <text>`, for a human to judge; silent when clean.
# Never fails a run: exit 0 whatever it finds. A scan that couldn't run fully
# says so on stdout too, so a caller carrying its lines can't mistake it for clean.
#
# Reads the same range as review-diff.sh (merge base → working tree, untracked
# included) but without its -w and generated/ exclusion: a whitespace-only
# gate-file edit still counts. It reads the diff, not tool calls, so it also
# covers what gate-guard.sh can't see: Bash-side and Codex edits.
#
# Kinds, on added lines unless noted, patterns scoped by file type:
#   allow         .rs  #[allow(…)], #![allow(…)], #[expect(…)], also in cfg_attr
#   ignore        .rs  #[ignore]
#   todo          .rs  todo!(…), unimplemented!(…)
#   nolint        C/C++  NOLINT in any form
#   deleted-test  a deleted test file (line 0), or a .rs file losing more
#                 #[test] attributes than it gains (line on the old side)
#   gate-file     any change to a gate file (list: gate-guard.sh --gate-files)
#   lints         a Cargo.toml whose [lints] / [workspace.lints] tables differ
#                 from the base's
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Print gate weakening in the branch diff (silenced lints, skipped or deleted tests, gate-file edits); always exit 0."
    echo "Usage: gate-scan.sh"
    exit 0
fi
[ $# -eq 0 ] || { echo "gate-scan.sh: takes no arguments (see --help)" >&2; exit 2; }

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

top=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$top" || exit 0

base=""
for candidate in origin/main origin/master main master; do
    if git rev-parse -q --verify "$candidate^{commit}" >/dev/null; then
        base=$candidate
        break
    fi
done
merge_base=""
[ -n "$base" ] && merge_base=$(git merge-base HEAD "$base" 2>/dev/null)
if [ -z "$merge_base" ]; then
    echo "gate-scan.sh: no base branch to diff against, nothing scanned"
    exit 0
fi

gates=$("$SCRIPT_DIR/gate-guard.sh" --gate-files 2>/dev/null)
[ -n "$gates" ] || echo "gate-scan.sh: no gate-file list from gate-guard.sh, gate-file hits skipped"

DIFF=(-c core.quotePath=false diff -U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/)

{
    git "${DIFF[@]}" "$merge_base"
    rc=$?
    # --no-index exits 1 whenever the files differ, so its status says nothing.
    git ls-files --others --exclude-standard -z | while IFS= read -r -d '' f; do
        git "${DIFF[@]}" --no-index -- /dev/null "$f"
    done
    exit "$rc"
} | awk -v gates="$gates" '
    BEGIN {
        n = split(gates, g, "\n")
        for (k = 1; k <= n; k++) if (g[k] != "") gate[g[k]] = 1
        SEP = " — "
    }
    function is_gate(p,   k, lp, lk) {
        for (k in gate) {
            lp = length(p); lk = length(k)
            if (p == k || (lp > lk && substr(p, lp - lk) == "/" k)) return 1
        }
        return 0
    }
    function is_test_name(p,   b) {
        if (p ~ /(^|\/)tests\//) return 1
        b = p; sub(/.*\//, "", b)
        return b ~ /^test[_-]/ || b ~ /_test\./ || b ~ /\.test\./
    }
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    function hit(line, kind, text) { print file ":" line SEP kind SEP text }
    function classify() {
        if (classified || file == "") return
        classified = 1
        gatef = is_gate(file) || (renamed_from != "" && is_gate(renamed_from))
        lang = file ~ /\.rs$/ ? "rs" : file ~ /\.(c|cc|cpp|cxx|h|hh|hpp|hxx)$/ ? "c" : ""
    }
    # A gate file whose first change removed lines only is reported once that hunk ends.
    function flush_gate_removal() {
        if (gatef && !deleted && !gate_done && gate_rm_seen) {
            hit(gate_rm_ln, "gate-file", "-" trim(gate_rm)); gate_done = 1
        }
    }
    function finish_file() {
        if (file == "") return
        classify(); flush_gate_removal()
        if (gatef && !gate_done) hit(0, "gate-file", deleted ? "file deleted" : "changed without a content diff")
        if (deleted && is_test_name(file)) hit(0, "deleted-test", "file deleted")
        else if (rm_tests > add_tests) hit(first_rm_test, "deleted-test", rm_tests " #[test] removed, " add_tests " added")
    }
    /^diff --git / {
        finish_file()
        file = ""; renamed_from = ""; deleted = 0; classified = 0; in_hdr = 1
        gate_done = 0; gate_rm_seen = 0; rm_tests = 0; add_tests = 0
        # "diff --git a/P b/P": both halves name the same path unless renamed.
        rest = substr($0, 12); half = (length(rest) - 1) / 2
        if (half == int(half) && substr(rest, 1, 2) == "a/" && substr(rest, half + 2, 2) == "b/" \
            && substr(rest, 3, half - 2) == substr(rest, half + 4)) file = substr(rest, 3, half - 2)
        next
    }
    in_hdr && /^deleted file mode/ { deleted = 1; next }
    in_hdr && /^rename from / { renamed_from = substr($0, 13); next }
    in_hdr && /^rename to / { file = substr($0, 11); next }
    in_hdr && /^--- a\// { p = substr($0, 7); sub(/\t$/, "", p); if (file == "") file = p; next }
    in_hdr && /^\+\+\+ b\// { p = substr($0, 7); sub(/\t$/, "", p); file = p; next }
    /^@@ / {
        in_hdr = 0; classify(); flush_gate_removal()
        split($2, o, ","); oldln = substr(o[1], 2) + 0
        split($3, w, ","); newln = substr(w[1], 2) + 0
        if (w[2] != "" && w[2] + 0 == 0) newln++
        next
    }
    in_hdr { next }
    /^\+/ {
        text = substr($0, 2)
        if (gatef && !deleted && !gate_done) { hit(newln, "gate-file", trim(text)); gate_done = 1 }
        if (lang == "rs") {
            if (text ~ /#!?\[[[:space:]]*(cfg_attr[[:space:]]*\(.*)?(allow|expect)[[:space:]]*\(/) hit(newln, "allow", trim(text))
            if (text ~ /#\[[[:space:]]*ignore[[:space:]]*(\]|=|\()/) hit(newln, "ignore", trim(text))
            if (text ~ /(^|[^A-Za-z0-9_])(todo|unimplemented)![[:space:]]*[([{]/) hit(newln, "todo", trim(text))
            if (text ~ /#\[[[:space:]]*([A-Za-z_][A-Za-z0-9_]*::)*test[[:space:]]*[\](]/) add_tests++
        } else if (lang == "c" && text ~ /NOLINT/) hit(newln, "nolint", trim(text))
        newln++
        next
    }
    /^-/ {
        text = substr($0, 2)
        if (!gate_rm_seen) { gate_rm_seen = 1; gate_rm = text; gate_rm_ln = newln }
        if (lang == "rs" && text ~ /#\[[[:space:]]*([A-Za-z_][A-Za-z0-9_]*::)*test[[:space:]]*[\](]/) {
            if (!rm_tests) first_rm_test = oldln
            rm_tests++
        }
        oldln++
        next
    }
    END { finish_file() }
'
status=("${PIPESTATUS[@]}")
[[ ${status[0]} -eq 0 && ${status[1]} -eq 0 ]] || echo "gate-scan.sh: diff scan failed, hits may be missing"

# [lints] and [workspace.lints] tables, each line as "<line number>\t<text>".
lints_tables() {
    awk '/^[[:space:]]*\[/ { inl = ($0 ~ /^[[:space:]]*\[[[:space:]]*(workspace[[:space:]]*\.[[:space:]]*)?lints[[:space:]]*(\.[^]]*)?\][[:space:]]*(#.*)?$/) }
        inl { print NR "\t" $0 }'
}

trim() { local s=$1; s=${s#"${s%%[![:space:]]*}"}; printf '%s' "${s%"${s##*[![:space:]]}"}"; }

# Whole tables, not hunks: a hunk can start below its table's header.
git diff --name-only --no-renames -z "$merge_base" | while IFS= read -r -d '' path; do
    [[ ${path##*/} == Cargo.toml && -f $path ]] || continue
    git cat-file -e "$merge_base:$path" 2>/dev/null || continue
    mapfile -t old < <(git show "$merge_base:$path" | lints_tables)
    mapfile -t new < <(lints_tables < "$path")
    old=("${old[@]#*$'\t'}")
    k=0
    while (( k < ${#new[@]} && k < ${#old[@]} )) && [[ ${new[k]#*$'\t'} == "${old[k]}" ]]; do ((k++)); done
    (( k == ${#new[@]} && k == ${#old[@]} )) && continue

    # Lines only removed, in one run: the rest of new is the tail of old.
    shift_by=$(( ${#old[@]} - ${#new[@]} ))
    removal=0
    if (( shift_by > 0 )); then
        removal=1
        for ((j = k; j < ${#new[@]}; j++)); do
            [[ ${new[j]#*$'\t'} == "${old[j + shift_by]}" ]] || { removal=0; break; }
        done
    fi
    if (( removal )); then
        # A whole removed table has no header left to point at.
        line=0
        [[ ${old[k]} =~ ^[[:space:]]*\[ ]] || for ((j = 0; j < k; j++)); do
            [[ ${new[j]#*$'\t'} =~ ^[[:space:]]*\[ ]] && line=${new[j]%%$'\t'*}
        done
        printf '%s:%s — lints — -%s\n' "$path" "$line" "$(trim "${old[k]}")"
    else
        printf '%s:%s — lints — %s\n' "$path" "${new[k]%%$'\t'*}" "$(trim "${new[k]#*$'\t'}")"
    fi
done

exit 0
