#!/usr/bin/env bash
# Print the project name for the current git repo.
# A .find-project.conf in $PWD or any ancestor overrides everything; otherwise
# looks up ~/repos/dotfiles/projects.conf, falling back to lowercase basename.
# Lab suffixes -{h,d,c}lab-<name> and the legacy -hwt<N>/-dwt<N>/-cwt<N> are
# stripped before lookup.

set -euo pipefail

if [[ ${1:-} == "--help" || ${1:-} == "-h" ]]; then
  cat <<'EOF'
find-project.sh — print the project name for the current git repo.

Usage:
  find-project.sh

Override: a .find-project.conf in $PWD or any ancestor wins over the
basename/projects.conf guessing (first match walking up from $PWD). Use it
when the checkout path carries no useful name, e.g. a repo mounted at
/workspace in a container. Content: a `project = NAME` line, or a bare name;
'#' comments allowed.
EOF
  exit 0
fi

PROJECTS_CONF=~/repos/dotfiles/projects.conf
OVERRIDE_FILE=.find-project.conf

toplevel=$(git rev-parse --show-toplevel 2>/dev/null) || {
  echo "error: not in a git repo" >&2; exit 1
}

# Override file walks up from $PWD; first match wins. A `project = NAME` line
# takes precedence, else the first non-comment line is used as a bare name.
# An empty/nameless file falls through to the usual guessing below.
dir=$PWD
while [[ -n "$dir" && "$dir" != / ]]; do
  if [[ -f "$dir/$OVERRIDE_FILE" ]]; then
    override_name= bare=
    while IFS= read -r line || [[ -n "$line" ]]; do
      line=${line#"${line%%[![:space:]]*}"}
      [[ -n "$line" && "$line" != \#* ]] || continue
      : "${bare:=$line}"
      if [[ "$line" =~ ^project[[:space:]]*= ]]; then
        override_name=${line##*=}
        override_name=${override_name#"${override_name%%[![:space:]]*}"}
        break
      fi
    done < "$dir/$OVERRIDE_FILE" || true
    override_name=${override_name:-$bare}
    override_name=${override_name%"${override_name##*[![:space:]]}"}
    if [[ -n "$override_name" ]]; then
      echo "$override_name"
      exit 0
    fi
    break
  fi
  dir=${dir%/*}
done

# Prefer a symlinked ancestor of $PWD when one resolves to $toplevel, so names
# like 'myrepo-hwt4' survive across symlinked checkouts.
logical_top=$PWD
while [[ "$PWD" != "$toplevel" && -n "$logical_top" && "$logical_top" != / &&
         "$(readlink -f -- "$logical_top" 2>/dev/null)" != "$toplevel" ]]; do
  logical_top=${logical_top%/*}
done
[[ -z "$logical_top" || "$logical_top" == / ]] && logical_top=$toplevel

while [[ "$logical_top" == */ && "$logical_top" != / ]]; do
  logical_top=${logical_top%/}
done
basename=${logical_top##*/}
basename=${basename:-/}
basename=${basename%"${basename##*[!$'\n']}"}
stripped=${basename%%-hwt[0-9]*}
stripped=${stripped%%-dwt*}
stripped=${stripped%%-cwt*}
stripped=${stripped%%-hlab-*}
stripped=${stripped%%-dlab-*}
stripped=${stripped%%-clab-*}

read_project_map() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" != \#* ]] || continue
    [[ "$1" == filtered || "$line" == "$stripped"*(' ')=* ]] || continue
    project_name=${line##*=}
    project_name=${project_name#"${project_name%%[! ]*}"}
    break
  done
}

project_name=
if [[ -f "$PROJECTS_CONF" ]]; then
  # Names containing BRE metacharacters retain grep's pattern semantics.
  if [[ "$stripped" == *['.*[$^\']* ]]; then
    read_project_map filtered < <(grep "^${stripped} *= *" "$PROJECTS_CONF")
  else
    read_project_map literal < "$PROJECTS_CONF" || true
  fi
fi

if [[ -z "$project_name" ]]; then
  # tr's case conversion is byte-based. Keep the same ASCII folding.
  LC_ALL=C
  stripped=$(echo "$stripped")
  project_name=${stripped,,}
fi
echo "$project_name"
