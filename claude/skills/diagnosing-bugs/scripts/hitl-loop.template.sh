#!/usr/bin/env bash
# Human-in-the-loop reproduction.
# The agent copies and edits this template. The user runs the resulting script
# in their own shell and pastes back the redacted --- Captured --- block.
#
# Usage: bash hitl-loop.template.sh
#
# step "<instruction>"       prompts for an action and waits for Enter.
# capture VAR "<question>"   saves the answer to print in the captured block.
#
# Use step for sign-in.

set -euo pipefail

step() {
  printf '\n>>> %s\n' "$1"
  read -r -p "    [Enter when done] " _
}

capture() {
  local var="$1" question="$2" answer
  printf '\n>>> %s\n' "$question"
  IFS= read -r -p "    > " answer
  printf -v "$var" '%s' "$answer"
}

# Example steps to replace.
step "Open the app at http://localhost:3000 and sign in."

capture ERRORED "Click Export. Did it throw an error? (y/n)"
capture ERROR_MSG "Enter the redacted error message (or 'none')."

printf '\n--- Captured ---\n'
printf 'ERRORED=%s\n' "$ERRORED"
printf 'ERROR_MSG=%s\n' "$ERROR_MSG"
