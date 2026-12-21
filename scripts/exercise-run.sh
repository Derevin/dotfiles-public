#!/usr/bin/env bash
# Run a command and append it to an evidence file as one numbered entry; the
# output still reaches the caller, the entry number goes to stderr so a claim can
# cite it. Exits with the command's code, or 125 when the evidence file can't be
# read or appended.
#
# Entry: a `## Entry <n>` header at column 0, then `when:`, `cwd:`, `command:`,
# the output indented four spaces, `exit: <code>`. Entries are counted by header;
# the indent stops captured output from faking one and shifting the count.
#
# One string after `--` runs through `bash -c` (pipelines work); several words
# run as an argv.
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run a command and append it, its verbatim output and exit code to an evidence file as a numbered entry."
    echo "Usage: exercise-run.sh <evidence-file> -- <command> [args...]"
    exit 0
fi

usage() {
    echo "exercise-run: $1" >&2
    echo "Usage: exercise-run.sh <evidence-file> -- <command> [args...]" >&2
    exit 2
}
[ $# -ge 1 ] && [ -n "$1" ] || usage "no evidence file"
[ "${2:-}" = "--" ] || usage "expected -- after the evidence file"
[ $# -ge 3 ] || usage "no command after --"

evidence=$1
shift 2

if [ $# -eq 1 ]; then
    shown=$1
    cmd=(bash -c "$1")
else
    shown=$(printf '%q ' "$@")
    shown=${shown% }
    cmd=("$@")
fi

mkdir -p "$(dirname "$evidence")" || exit 1
out=$(mktemp) || exit 1
trap 'rm -f "$out"' EXIT

evidence_failed() {
    echo "exercise-run: could not $1 $evidence" >&2
    exit 125
}

# Into a file, not a pipe: a background child holding the pipe open would keep
# the run waiting until it exits.
"${cmd[@]}" >"$out" 2>&1
rc=$?
cat "$out"

n=1
if [ -e "$evidence" ]; then
    count=$(grep -cE '^## Entry [0-9]+$' "$evidence")
    [ $? -le 1 ] || evidence_failed read
    n=$((count + 1))
fi

{
    echo "## Entry $n"
    echo "when: $(date -Iseconds)"
    echo "cwd: $PWD"
    # A multi-line command keeps its continuation lines indented, off column 0.
    printf 'command: %s\n' "$shown" | sed '2,$s/^/    /'
    sed 's/^/    /' "$out"
    # Output without a final newline would run into the exit line.
    [ -s "$out" ] && [ -n "$(tail -c1 "$out")" ] && echo
    echo "exit: $rc"
    echo
} >>"$evidence" || evidence_failed "append to"

echo "exercise-run: entry $n" >&2
exit "$rc"
