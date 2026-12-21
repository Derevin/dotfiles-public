#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Compare the test runs Codex claimed with the commands in its event log."
    echo "Usage: codex-claims.sh <run-id>"
    exit 0
fi

die() { echo "codex-claims.sh: $1" >&2; exit 1; }

[ "$#" -eq 1 ] || die "usage: codex-claims.sh <run-id>"
entry="${FORK_REGISTRY_ROOT:-$HOME/.claude/forks}/$1"
meta="$entry/meta.json"
events="$entry/scratch/events.jsonl"
[ -f "$meta" ] || die "unknown run: $1"
[ -r "$events" ] || die "cannot read event log: $events"
output=$(jq -er '.output | strings | select(length > 0)' "$meta" 2>/dev/null) \
    || die "cannot read final message path from $meta"
[ -r "$output" ] || die "cannot read final message: $output"
jq -es 'length == 1' "$output" >/dev/null 2>&1 || die "final message is not JSON: $output"

jq -nRr --slurpfile final "$output" '
    ($final[0].tests_run? // []) as $claims
    | [inputs | fromjson?
       | select(.type? == "item.completed" and .item.type? == "command_execution")
       | .item | {command, exit_code}] as $commands
    | if $claims == [] then "no test runs claimed"
      else $claims[] as $claim
        | (last($commands[] | select($claim.command != "" and (.command | contains($claim.command)))) // null) as $match
        | ($claim.command | gsub("\r"; "\\r") | gsub("\n"; "\\n")) as $command
        | if $match == null then "not in log: \($command)"
          elif $match.exit_code == $claim.exit_code then
            "confirmed: \($command) (exit \($match.exit_code))"
          else "exit differs: \($command) (claimed \($claim.exit_code), log \($match.exit_code))"
          end
      end
' "$events"
