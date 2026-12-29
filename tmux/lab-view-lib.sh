#!/usr/bin/env bash
# Shared functions for lab views. Source this file.

if [ "${BASH_SOURCE[0]}" = "$0" ] && [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  echo "Define shared functions for lab views."
  echo "Usage: source lab-view-lib.sh"
  exit 0
fi

# Installed scripts share a directory. The repository keeps the libraries apart.
lab_view_dir=.
if [[ ${BASH_SOURCE[0]} == */* ]]; then
  lab_view_dir=${BASH_SOURCE[0]%/*}
  lab_view_dir=${lab_view_dir:-/}
fi
for lab_lib_dir in "$lab_view_dir" "$lab_view_dir/../scripts" "$lab_view_dir/../public/scripts"; do
  [ -f "$lab_lib_dir/lab-lib.sh" ] && { source "$lab_lib_dir/lab-lib.sh"; break; }
done
unset lab_view_dir lab_lib_dir
if ! declare -F lab_resolve >/dev/null; then
  echo "lab-view-lib.sh: cannot find lab-lib.sh" >&2
  return 1
fi

# Session tools need no pane identity.
LAB_SESSION_BLANK_ENV="TMUX TMUX_PANE LAB_PANE_ID JUST_CALLER_PANE"

lab_just_caller() {
  if [ -n "${JUST_CALLER_PANE:-}" ]; then
    printf '%s' "$JUST_CALLER_PANE"
  else
    tmux show-environment -g JUST_CALLER 2>/dev/null | sed -n 's/^JUST_CALLER=//p'
  fi
}

# Task recipes prefer the popup's caller, with a fallback for direct runs.
lab_recipe_caller() {
  local pane
  pane=$(lab_just_caller) || true
  printf '%s' "${pane:-${TMUX_PANE:-}}"
}

lab_pane_backend() {
  [ -n "$1" ] || return 0
  tmux show-options -pvt "$1" @backend 2>/dev/null || true
}

# lab_cleanup_pane <lab> <pane> <checkout> — detach cleanup in the tagged project.
# An unresolvable checkout skips it: the bare name could reap another project's
# namesake.
lab_cleanup_pane() (
  local project
  if [ -n "$3" ]; then
    cd -- "$3" 2>/dev/null || return 0
    lab_project_from_cwd project || return 0
    export LAB_PROJECT_OVERRIDE="$project"
  fi
  setsid lab-cleanup.sh "$1" "$2" </dev/null >/dev/null 2>&1 &
)

# lab_checkout_matches <a> <b> — an unknown (empty) checkout matches any.
lab_checkout_matches() {
  [[ -z "$1" || -z "$2" || "$1" == "$2" || "$1" -ef "$2" ]]
}

# lab_panes_showing <lab> <checkout> — main-server panes tagged with both.
# A pane without a checkout tag matches by name.
lab_panes_showing() {
  local pane lab checkout
  command -v tmux >/dev/null 2>&1 || return 0
  while read -r pane lab checkout; do
    if [ "$lab" = "$1" ] && lab_checkout_matches "$checkout" "$2"; then
      printf '%s\n' "$pane"
    fi
  done < <(TMUX= tmux list-panes -a -F '#{pane_id} #{@lab} #{@lab_checkout}' 2>/dev/null)
}

# lab_caller_pane <self-socket> — which pane a script that takes over a pane
# should act on. Call it after clearing TMUX, passing the socket field TMUX held
# before ($TMUX is "<socket>,<pid>,<session>"), because the answer depends on
# where we were started from. JUST_CALLER_PANE, which popup recipes carry, wins.
# Else our own pane when active, as a hand-typed command's is; just.sh's dispatch
# splits open detached, so they aren't. Else the global JUST_CALLER.
lab_caller_pane() {
  local self_socket="$1"
  if [ -n "${JUST_CALLER_PANE:-}" ]; then
    lab_just_caller
    return
  fi
  if [ -n "${TMUX_PANE:-}" ] &&
     [ "$self_socket" = "$(tmux display-message -p '#{socket_path}' 2>/dev/null)" ] &&
     [ "$(tmux display-message -t "$TMUX_PANE" -p '#{pane_active}' 2>/dev/null)" = 1 ]; then
    printf '%s' "$TMUX_PANE"
    return 0
  fi
  lab_just_caller
}
