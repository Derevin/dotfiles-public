#!/usr/bin/env bash
# Shared functions for the lab scripts. Source, don't execute.
#
# A lab is a provisioned place for one piece of work, in one of three backends
# carried by the name's first letter: hlab (host worktree), dlab (docker over a
# worktree), clab (coder workspace). Anonymous labs are <b>lab-tmp<N>; claiming
# one renames it to <b>lab-<id>-<slug>. The name is the path, so every derivation
# below is a pure function of it plus the project's five config keys.

LAB_CONF="${LAB_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/lab.conf}"

# Coder rejects a workspace name over 32 characters (codersdk NameValid), and
# the workspace is <container-prefix><lab-name>. Truncating the slug on every
# backend rather than only on coder keeps one name per (backend, task).
LAB_NAME_CAP=32

# Single-quote a value for safe embedding in a shell command line.
lab_sq() { printf "'%s'" "${1//\'/\'\\\'\'}"; }

# Same, but left bare when nothing in it needs quoting — these strings end up in
# send-keys, where the pane shows the user what it typed.
lab_arg() {
  case "$1" in
    ''|*[!A-Za-z0-9_/.:=-]*) lab_sq "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# --- config -----------------------------------------------------------------

# lab_conf_load — source lab.conf and set LAB_PROJECTS to the declared projects.
# Idempotent; every entry point calls it.
lab_conf_load() {
  [ -n "${LAB_PROJECTS+x}" ] && return 0
  # shellcheck disable=SC1090
  [ -f "$LAB_CONF" ] && . "$LAB_CONF"
  LAB_PROJECTS=""
  local v
  for v in $(compgen -v LAB_ 2>/dev/null); do
    case "$v" in
      LAB_*_CHECKOUT) v=${v#LAB_}; LAB_PROJECTS+="${v%_CHECKOUT} " ;;
    esac
  done
  LAB_PROJECTS=${LAB_PROJECTS% }
}

# lab_conf_key <PROJECT_KEY> <SUFFIX> [out-var] — read one config value.
lab_conf_key() {
  local var="LAB_${1}_${2}" value
  value=${!var:-}
  if [ "$#" -eq 3 ]; then
    # Match the trailing-newline trimming of command substitution.
    printf -v "$3" '%s' "${value%"${value##*[!$'\n']}"}"
  else
    printf '%s' "$value"
  fi
}

# lab_project_key <project> [out-var] — the config-key spelling of a project name:
# uppercased with non-alphanumerics mapped to _, since find-project.sh output is
# not guaranteed to be a shell identifier.
lab_project_key() {
  local LC_ALL=C project_key=${1}
  project_key=${project_key^^}
  project_key=${project_key//[!A-Z0-9]/_}
  if [ "$#" -eq 2 ]; then
    printf -v "$2" '%s' "$project_key"
  else
    printf '%s' "$project_key"
  fi
}

# lab_project_load <PROJECT_KEY> [cwd-project] — set a project's values:
#   LAB_PROJECT_KEY LAB_CHECKOUT LAB_PREFIX LAB_PROVISIONER LAB_BASE_OVERRIDE
#   LAB_DEFAULT_BACKEND
# A project lab.conf does not list is still a project: the repo the cwd is in,
# with nothing to provision and no prefix. cwd-project is find-project.sh's
# answer for the cwd, when the caller already has it.
lab_project_load() {
  local key=$1
  lab_conf_load
  LAB_PROJECT_KEY=$key
  lab_conf_key "$key" CHECKOUT LAB_CHECKOUT
  lab_conf_key "$key" CONTAINER_PREFIX LAB_PREFIX
  lab_conf_key "$key" PROVISIONER LAB_PROVISIONER
  lab_conf_key "$key" BASE LAB_BASE_OVERRIDE
  lab_conf_key "$key" BACKEND LAB_DEFAULT_BACKEND
  if [ -z "$LAB_CHECKOUT" ]; then
    LAB_CHECKOUT=$(lab_cwd_checkout "$key" "${2:-}") || {
      echo "lab: '$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')' is not in $LAB_CONF, and its checkout cannot be found from $PWD" >&2
      return 1
    }
  fi
  # Host is the one backend lab_provision builds without a provisioner, so
  # without one it is the only answer there is, not a guess.
  [ -n "$LAB_DEFAULT_BACKEND" ] || [ -n "$LAB_PROVISIONER" ] || LAB_DEFAULT_BACKEND=host
}

# lab_cwd_checkout <PROJECT_KEY> [cwd-project] — the main checkout of the repo
# the cwd is in, when that repo is the project. Through git's common dir rather
# than the toplevel: inside a lab the toplevel is the lab, and a lab made from
# there has to land beside the repo, not beside the lab.
lab_cwd_checkout() {
  local here=${2:-} key
  [ -n "$here" ] || here=$(lab_project_from_cwd) || return 1
  lab_project_key "$here" key
  [ "$key" = "$1" ] || return 1
  lab_here_checkout
}

# lab_here_checkout — the main checkout of whatever repo the cwd is in.
lab_here_checkout() {
  local common
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [[ "$common" == */.git ]] || return 1
  printf '%s' "${common%/.git}"
}

# --- name derivation --------------------------------------------------------

# lab_backend <name> — host | docker | coder, from the name's first letter.
# Also accepts a bare backend word, so callers can pass either.
lab_backend() {
  case "$1" in
    host|docker|coder) printf '%s' "$1"; return 0 ;;
  esac
  case "${1:0:1}" in
    h) printf 'host' ;;
    d) printf 'docker' ;;
    c) printf 'coder' ;;
    *) return 1 ;;
  esac
}

# lab_backend_letter <backend> — the h/d/c letter for a backend word.
lab_backend_letter() {
  case "$1" in
    host) printf 'h' ;;
    docker) printf 'd' ;;
    coder) printf 'c' ;;
    *) return 1 ;;
  esac
}

# lab_head <name> — the Claude label: <b>lab-<id> for a claimed lab, the whole
# name for an anonymous one. Legacy fixtures are already heads.
lab_head() {
  local name=$1
  if [[ "$name" =~ ^([hdc]lab-[0-9]{3})- ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "$name"
  fi
}

# lab_is_lab <name> — true for a name this tooling creates, false for a legacy
# fixture (dwt1, hwt4, cwt2), which carries no task and so cannot be claimed.
lab_is_lab() { [[ "$1" =~ ^[hdc]lab-(tmp[0-9]+|[0-9]{3}-.+)$ ]]; }

# lab_is_anonymous <name> — true for <b>lab-tmp<N>.
lab_is_anonymous() { [[ "$1" =~ ^[hdc]lab-tmp[0-9]+$ ]]; }

# lab_task_id <name> — the 3-digit task id of a claimed lab, empty otherwise.
lab_task_id() {
  [[ "$1" =~ ^[hdc]lab-([0-9]{3})- ]] && printf '%s' "${BASH_REMATCH[1]}"
}

# lab_read_id <token> — the three-digit task id read out of anything it can be
# found in: the id alone, an id-slug, a task filename or path (priority letter or
# not), or a chooser line whose first field is one of those. Empty and non-zero
# when there is none, so a caller under set -e stops rather than minting a lab for
# a misread id.
lab_read_id() {
  local s=${1%%[[:space:]]*}   # first field — a chooser line annotates past it
  s=${s##*/}                   # a path → its basename
  s=${s%.md}                   # a task filename → drop the suffix
  s=${s#[A-Z]}                 # the priority letter is not identity
  s=${s%%-*}                   # id-slug → the id
  [[ "$s" =~ ^[0-9]{3}$ ]] || return 1
  printf '%s' "$s"
}

# lab_claimed_name <backend> <id> <slug> <container-prefix> — the claimed name,
# slug truncated to what LAB_NAME_CAP leaves after the prefix and the id. Cutting
# mid-word can leave a trailing hyphen, which coder rejects, so strip it.
lab_claimed_name() {
  local letter budget head
  letter=$(lab_backend_letter "$(lab_backend "$1")") || return 1
  head="${letter}lab-${2}"
  budget=$(( LAB_NAME_CAP - ${#4} - ${#head} - 1 ))
  if [ "$budget" -lt 1 ]; then
    printf '%s' "$head"
    return 0
  fi
  local slug="${3:0:$budget}"
  while [[ "$slug" == *- ]]; do slug="${slug%-}"; done
  [ -n "$slug" ] && printf '%s-%s' "$head" "$slug" || printf '%s' "$head"
}

# --- project resolution -----------------------------------------------------

# lab_strip_prefix <container-or-workspace-name> — the lab name inside it. Which
# project's prefix it carries is exactly what a bare container name does not say,
# so every declared prefix is tried.
lab_strip_prefix() {
  local p prefix
  lab_conf_load
  for p in $LAB_PROJECTS; do
    prefix=$(lab_conf_key "$p" CONTAINER_PREFIX)
    [ -n "$prefix" ] || continue
    case "$1" in "$prefix"*) printf '%s' "${1#"$prefix"}"; return 0 ;; esac
  done
  printf '%s' "$1"
}

# lab_current — the lab the caller is standing in, or nothing: the whole name,
# which is what lab-drop.sh and lab-attach.sh take.
lab_current() {
  if [ -n "${CODER_WORKSPACE_NAME:-}" ]; then lab_strip_prefix "$CODER_WORKSPACE_NAME"; return 0; fi
  if [ -n "${LAB_NAME:-}" ]; then printf '%s' "$LAB_NAME"; return 0; fi
  # A host lab has no env marker: the worktree dir is the name. Walk up rather
  # than resolving the toplevel, so a symlinked checkout keeps its own spelling.
  local dir=$PWD base
  while [ "$dir" != "/" ]; do
    base=${dir##*/}
    if [[ "$base" =~ -([hdc](lab-(tmp[0-9]+|[0-9]{3}(-.+)?)|wt[0-9]+))$ ]]; then
      printf '%s' "${BASH_REMATCH[1]}"; return 0
    fi
    dir=$(dirname -- "$dir")
  done
  return 1
}

# lab_project_from_cwd — the project of $PWD. A launchpad stands in the
# project's main checkout, so the cwd is the project selector.
lab_project_from_cwd() { find-project.sh 2>/dev/null; }

# lab_resolve <name> — set every derived path for a lab or legacy fixture:
#   LAB_PROJECT LAB_PROJECT_KEY LAB_CHECKOUT LAB_PREFIX LAB_PROVISIONER
#   LAB_BASE_OVERRIDE LAB_DEFAULT_BACKEND LAB_BACKEND LAB_WORKTREE LAB_CONTAINER
#
# LAB_BACKEND is this lab's, read off its name; LAB_DEFAULT_BACKEND is the
# project's, and only the creation paths have any use for it.
#
# The name carries the backend but not the project, so the project comes from
# whichever one owns it: a worktree dir beside the caller's own checkout, then a
# declared project's worktree dir or container (both local checks), else the
# caller's cwd — which is also the only thing that can name an undeclared repo —
# and a coder lab, which has neither on the host, falls back to the declared
# projects' workspaces.
lab_resolve() {
  local name=$1 p key checkout prefix here from_cwd=""
  lab_conf_load
  LAB_BACKEND=$(lab_backend "$name") || { echo "lab: unknown backend for '$name'" >&2; return 1; }

  key="${LAB_PROJECT_OVERRIDE:-}"
  [ -n "$key" ] && key=$(lab_project_key "$key")

  set -- $LAB_PROJECTS

  # Tmp indexes and task ids are per project, so one name can sit beside two
  # checkouts, and the one beside the caller's own is the one meant. A declared
  # project is matched by its checkout; an undeclared repo can only have host
  # labs.
  if [ -z "$key" ] && [ "$LAB_BACKEND" != coder ] && here=$(lab_here_checkout) && [ -d "${here}-${name}" ]; then
    for p in "$@"; do
      checkout=$(lab_conf_key "$p" CHECKOUT)
      [ -n "$checkout" ] && [ "$checkout" -ef "$here" ] && { key=$p; break; }
    done
    if [ -z "$key" ] && [ "$LAB_BACKEND" = host ] && from_cwd=$(lab_project_from_cwd); then
      p=$(lab_project_key "$from_cwd")
      if [ -z "$(lab_conf_key "$p" CHECKOUT)" ]; then key=$p; else from_cwd=""; fi
    fi
  fi

  # Local evidence: the worktree dir, then the container. The backend gates both
  # — a coder lab has no worktree, only docker has a container — so nothing asks
  # the docker daemon about a name that could never name a container.
  if [ -z "$key" ]; then
    for p in "$@"; do
      checkout=$(lab_conf_key "$p" CHECKOUT)
      prefix=$(lab_conf_key "$p" CONTAINER_PREFIX)
      if { [ "$LAB_BACKEND" != coder ] && [ -n "$checkout" ] && [ -d "${checkout}-${name}" ]; } ||
         { [ "$LAB_BACKEND" = docker ] && [ -n "$prefix" ] && lab_container_exists "${prefix}${name}"; }; then
        key=$p; break
      fi
    done
  fi

  # The caller's cwd: a launchpad stands in its project's main checkout, so the
  # cwd is the project selector. A declared project is trusted for any backend,
  # an undeclared repo only for host, the one backend it can have — otherwise
  # this is a shell that happens to be somewhere else.
  if [ -z "$key" ]; then
    from_cwd=$(lab_project_from_cwd) || from_cwd=""
    if [ -n "$from_cwd" ]; then
      p=$(lab_project_key "$from_cwd")
      if [ -n "$(lab_conf_key "$p" CHECKOUT)" ] || [ "$LAB_BACKEND" = host ]; then
        key=$p
      else
        from_cwd=""
      fi
    fi
  fi

  # An undeclared repo cannot have a coder lab, so a lone declared project owns
  # it with nothing left to ask.
  [ -z "$key" ] && [ "$LAB_BACKEND" = coder ] && [ $# -eq 1 ] && key=$1

  # Last resort. A coder lab has no worktree and no container, so when the cwd
  # could not answer either, the workspace list is the only thing left to ask —
  # one round-trip, cached for the process.
  if [ -z "$key" ] && [ "$LAB_BACKEND" = coder ]; then
    for p in "$@"; do
      prefix=$(lab_conf_key "$p" CONTAINER_PREFIX)
      [ -n "$prefix" ] && lab_workspace_exists "${prefix}${name}" && { key=$p; break; }
    done
  fi

  if [ -z "$key" ]; then
    echo "lab: cannot tell which project '$name' belongs to" >&2
    return 1
  fi

  lab_project_load "$key" "$from_cwd" || return 1
  # The project NAME (not the key) indexes ~/repos/tasks and the state file, and
  # the key is lossy — uppercased with separators flattened. Ask find-project.sh
  # in the checkout, which agrees with taskania inside the lab. It is
  # a pure function of the checkout, and it forks a bash per call on paths as hot
  # as every pane spawn and every popup keypress, so it is answered once — and
  # not at all when the cwd already gave it.
  local cached="LAB_PROJECT_CACHE_$key"
  if [ -n "${!cached+x}" ]; then
    LAB_PROJECT="${!cached}"
  else
    LAB_PROJECT=$from_cwd
    [ -n "$LAB_PROJECT" ] || LAB_PROJECT=$(cd "$LAB_CHECKOUT" 2>/dev/null && find-project.sh 2>/dev/null) || LAB_PROJECT=""
    [ -n "$LAB_PROJECT" ] || LAB_PROJECT=$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')
    printf -v "$cached" '%s' "$LAB_PROJECT"
  fi

  LAB_WORKTREE="${LAB_CHECKOUT}-${name}"
  LAB_CONTAINER="${LAB_PREFIX}${name}"
}

# lab_project_paths <project> [cwd-project] — load config by project name.
lab_project_paths() {
  local key
  LAB_PROJECT="$1"
  lab_project_key "$1" key
  lab_project_load "$key" "${2:-}"
}

# lab_backend_fallback [backend] — a supplied backend, else the project's
# default. Empty when neither is set. Resolve the project first.
lab_backend_fallback() {
  printf '%s' "${1:-${LAB_DEFAULT_BACKEND:-}}"
}

# --- existence --------------------------------------------------------------

# lab_container_exists <container> / lab_workspaces / lab_workspace_exists
lab_container_exists() { docker container inspect "$1" >/dev/null 2>&1; }
# lab_container_up <container> — start it unless running. Retried: runc refuses
# a single-file bind mount whose source is replaced mid-mount, which a host
# Claude does to ~/.claude.json on every write. Docker's last error goes to
# stderr.
lab_container_up() {
  local i err
  for i in 1 2 3; do
    err=$(docker start "$1" 2>&1 >/dev/null) && return 0
    [ "$i" -lt 3 ] && sleep 1
  done
  printf '%s\n' "$err" >&2
  return 1
}
# One round trip, cached for the process — the by-task lookup below reads the
# same list, and a coder call has no timeout to spend twice.
lab_workspaces() {
  [ -n "${LAB_WORKSPACES+x}" ] || LAB_WORKSPACES=$(coder list --output json 2>/dev/null | jq -r '.[].name' 2>/dev/null)
  printf '%s\n' "$LAB_WORKSPACES"
}
lab_workspace_exists() { lab_workspaces | grep -qxF "$1"; }

# lab_exists <name> — existence is always derived, never stored, so it cannot
# disagree with reality.
lab_exists() {
  lab_resolve "$1" || return 1
  case "$LAB_BACKEND" in
    coder) lab_workspace_exists "$LAB_CONTAINER" ;;
    docker) lab_container_exists "$LAB_CONTAINER" ;;
    *) [ -d "$LAB_WORKTREE" ] ;;
  esac
}

# lab_task_lab <backend> <id> — the lab that exists for a (backend, task), found
# by id alone. Needs the project resolved first (LAB_CHECKOUT, LAB_PREFIX).
#
# This is the probe that "one lab per (backend, task)" needs. The id identifies
# a lab and the slug only describes it, so a task retitled between its grooming
# claim and its implementation claim derives a different name for the same lab —
# and a caller that asks lab_exists about that derived name is told no, and mints
# a second lab beside the one holding the work.
#
# Prints the name, or nothing. Returns 2 for more than one and names them on
# stderr: that is the state this exists to prevent, and choosing between them is
# the guess lab_task_find refuses to make in the other direction. Matched against
# what lab_claimed_name emits — <head>-<slug>, or the bare head where the cap
# left no room for a slug.
lab_task_lab() {
  local backend head n hits=()
  backend=$(lab_backend "$1") || return 1
  head="$(lab_backend_letter "$backend")lab-${2}"
  # Every caller resolves the project first, and a checkout is the one key a
  # project cannot leave out — so an empty one is a caller that skipped it, not a
  # configuration. Said out loud, because the callers read this in an assignment
  # under set -e, where a bare non-zero return ends them with nothing printed.
  [ -n "${LAB_CHECKOUT:-}" ] || { echo "lab: lab_task_lab needs the project resolved first" >&2; return 1; }

  # Whichever registry lab_exists would ask for this backend, so the two can
  # never disagree about what exists.
  if [ "$backend" = host ]; then
    local d base="${LAB_CHECKOUT##*/}"
    for d in "$LAB_CHECKOUT-$head" "$LAB_CHECKOUT-$head"-*; do
      [ -d "$d" ] || continue
      n="${d##*/}"
      hits+=("${n#"$base"-}")
    done
  else
    local names
    case "$backend" in
      coder) names=$(lab_workspaces) ;;
      docker) names=$(docker ps -a --format '{{.Names}}' 2>/dev/null) ;;
    esac
    while read -r n; do
      n=${n#"${LAB_PREFIX:-}"}
      case "$n" in "$head"|"$head"-*) hits+=("$n") ;; esac
    done <<< "$names"
  fi

  [ "${#hits[@]}" -gt 0 ] || return 0
  if [ "${#hits[@]}" -gt 1 ]; then
    echo "lab: task $2 has more than one $backend lab:" >&2
    printf '  %s\n' "${hits[@]}" >&2
    return 2
  fi
  printf '%s' "${hits[0]}"
}

# --- git --------------------------------------------------------------------

# lab_base_branch <repo> — the base to create labs off: the project's override,
# else origin/HEAD, else master, else main.
lab_base_branch() {
  local repo=$1 base
  if [ -n "${LAB_BASE_OVERRIDE:-}" ]; then printf '%s' "$LAB_BASE_OVERRIDE"; return 0; fi
  base=$(git -C "$repo" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||') || true
  if [ -z "$base" ]; then
    local c
    for c in master main; do
      git -C "$repo" rev-parse --verify "origin/$c" >/dev/null 2>&1 && { base=$c; break; }
    done
  fi
  [ -n "$base" ] || { echo "lab: cannot detect base branch in $repo" >&2; return 1; }
  printf '%s' "$base"
}

# lab_provision <backend> <name> — bring a lab's backing store up under an exact
# name: a detached worktree off the base branch (host and docker), then the
# project's provisioner (docker and coder, and host when one is configured).
# Rolls both back on a provisioner failure, so a half-built lab never holds the
# name against every retry while being unusable itself. Needs the project resolved
# first (LAB_CHECKOUT, LAB_PREFIX, LAB_PROVISIONER); the worktree is
# ${LAB_CHECKOUT}-<name>. Shared by lab-new (anonymous) and lab-reconstruct (a
# recovered name), so the one definition decides what provisioning means.
lab_provision() {
  local backend=$1 name=$2 worktree="${LAB_CHECKOUT}-$2" base
  if [ "$backend" != coder ]; then
    [ -d "$LAB_CHECKOUT" ] || { echo "lab: no checkout at $LAB_CHECKOUT" >&2; return 1; }
    base=$(lab_base_branch "$LAB_CHECKOUT") || return 1
    git -C "$LAB_CHECKOUT" fetch --quiet origin "$base" || { echo "lab: fetch failed" >&2; return 1; }
    # Detached: no script invents a branch name. Branch creation stays with
    # whoever starts committing.
    git -C "$LAB_CHECKOUT" worktree add --detach "$worktree" "origin/$base" >&2
  fi
  if [ -n "$LAB_PROVISIONER" ]; then
    [ -x "$LAB_PROVISIONER" ] || { echo "lab: provisioner not executable: $LAB_PROVISIONER" >&2; return 1; }
    if ! "$LAB_PROVISIONER" "$backend" "$name" "$worktree" >&2; then
      echo "lab: provisioning failed — rolling back $name" >&2
      case "$backend" in
        docker) docker rm -f "$LAB_PREFIX$name" >/dev/null 2>&1 || true ;;
        coder)  coder delete "$LAB_PREFIX$name" -y >/dev/null 2>&1 || true ;;
      esac
      [ "$backend" != coder ] && git -C "$LAB_CHECKOUT" worktree remove --force "$worktree" >/dev/null 2>&1
      return 1
    fi
  elif [ "$backend" != host ]; then
    echo "lab: no provisioner configured — $backend needs one (see $LAB_CONF)" >&2
    return 1
  fi
  # Wire the project's git hooks so commits get checked. Worktrees share the
  # common hooks dir and pre-commit bakes the installing env's interpreter into
  # the hook, so install from the main checkout — its .venv outlives the labs
  # (a lab's is dropped with it). Self-gating and best-effort: only when a
  # pre-commit config and a runner (prek or pre-commit) are reachable through uv.
  # Never fails lab creation.
  if [ "$backend" != coder ] && [ -f "$LAB_CHECKOUT/.pre-commit-config.yaml" ] && command -v uv >/dev/null 2>&1; then
    for runner in prek pre-commit; do
      if ( cd "$LAB_CHECKOUT" && uv run "$runner" install ) >/dev/null 2>&1; then
        echo "lab: wired $runner git hooks (shared across worktrees)" >&2
        break
      fi
    done
  fi
}

# --- claude -----------------------------------------------------------------

# lab_claude_project_dir <path> — where Claude keeps the session state for a cwd.
# It keys on the encoded path, which is why the claim rename has to carry this
# directory along with the worktree. lab_claude_cmd --recorded-effort spells the
# same expansion inline; change both together.
lab_claude_project_dir() {
  printf '%s/.claude/projects/%s' "$HOME" "${1//[^a-zA-Z0-9]/-}"
}

# lab_history_dirs <checkout> <letter> <id> — the ~/.claude/projects dirs a
# (checkout, backend, task) has left behind, dropped labs included: a drop keeps
# the conversation, keyed on the worktree path, which the name and so the id
# determine. A task retitled across claims leaves one dir per slug. Newest first,
# nothing when none — what lab-reconstruct rebuilds from.
lab_history_dirs() {
  local checkout=$1 letter=$2 id=$3 prefix d hits=()
  prefix=$(lab_claude_project_dir "${checkout}-${letter}lab-${id}")
  for d in "$prefix" "$prefix"-*; do
    [ -d "$d" ] && hits+=("$d")
  done
  [ "${#hits[@]}" -gt 0 ] || return 0
  ls -1dt "${hits[@]}"
}

# lab_history_scan <checkout> — one row per surviving conversation dir of a
# project, as <mtime>\t<letter>\t<id>\t<slug>. The chooser groups these by
# (letter, id) to offer only the tasks a rebuild can recover. Slug characters pass
# through the path encoding unchanged, so the row carries them back verbatim.
lab_history_scan() {
  local checkout=$1 base encck d bn rest mt
  base="$HOME/.claude/projects"
  [ -d "$base" ] || return 0
  encck=$(lab_claude_project_dir "$checkout"); encck=${encck##*/}
  for d in "$base/${encck}-"?lab-*; do
    [ -d "$d" ] || continue
    bn=${d##*/}
    rest=${bn#"${encck}-"}
    [[ "$rest" =~ ^([hdc])lab-([0-9]{3})(-(.*))?$ ]] || continue
    mt=$(stat -c %Y "$d" 2>/dev/null || echo 0)
    printf '%s\t%s\t%s\t%s\n' "$mt" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[4]}"
  done
}

# lab_claude_cmd [--bg <session-name> <settings>] [--no-auto-memory] [--recorded-effort]
# <label> [claude-arg...] — the one definition of how Claude is launched. Every
# workspace and lab script goes through it, so "the normal command plus
# --continue" means something. Effort is xhigh unless a claude-arg sets it.
# --recorded-effort makes the default the level statusline.sh last recorded in
# the cwd's project dir, still xhigh without one. The lookup runs where the
# command runs: on a docker or coder lab, that shell is the only one that sees
# the project dir.
#
# --bg launches a lab session with the supplied per-session settings.
lab_claude_cmd() {
  local prefix="" effort=" --effort xhigh" args="" label a bg="" memory="" settings
  while [ $# -gt 0 ]; do
    case "$1" in
      --bg) bg=$2; settings=$3; shift 3 ;;
      --no-auto-memory) memory=1; shift ;;
      # Same encoding as lab_claude_project_dir, spelled inline to run in the pane.
      --recorded-effort)
        effort=' --effort "$(cat ~/.claude/projects/${PWD//[^a-zA-Z0-9]/-}/.effort 2>/dev/null || echo xhigh)"'
        shift ;;
      *) break ;;
    esac
  done
  label=$1
  shift
  for a in "$@"; do
    [ "$a" = --effort ] && effort=""
    [ -n "$a" ] && args+=" $(lab_arg "$a")"
  done
  if [ -z "$bg" ]; then
    [ -z "$memory" ] || prefix="CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 "
    printf '%s' "CLAUDE_LABEL=$(lab_arg "$label") ${prefix}claude${effort}${args}"
    return
  fi
  printf '%s' "env $(lab_session_unset)claude --bg --name $(lab_arg "$bg") --settings $(lab_sq "$settings")${effort}${args}"
}

# --- lab session ------------------------------------------------------------
# A lab owns one Claude Code background session, and its views run
# `claude attach` on it: releasing a view leaves the work running, dropping the
# lab stops it. "Running" is listed by `claude agents --json`; "stopped" only
# with --all. Never `claude rm`: its help says it deletes the session's
# worktree.

# Seconds to wait for a launched session to appear, or a stopped one to go.
LAB_SESSION_WAIT="${LAB_SESSION_WAIT:-10}"

# These belong to the view, so blank them in session settings and unset them
# on any command that could start the daemon.
LAB_SESSION_BLANK_ENV="${LAB_SESSION_BLANK_ENV:-}"

# lab_session_unset — env's -u options for a lab session's launch: the label it
# gets through --settings, and the blanks.
lab_session_unset() {
  local v
  for v in CLAUDE_LABEL $LAB_SESSION_BLANK_ENV; do printf -- '-u %s ' "$v"; done
}

# An empty lab runs locally. Parse JSON on the host so the backend needs no jq.
lab_session_run() {
  local lab=$1
  shift
  if [ -z "$lab" ]; then
    "$@" 9>&-
  else
    LAB_PROJECT_OVERRIDE="$LAB_PROJECT_KEY" lab-run "$lab" --untagged -- \
      bash -c 'export PATH="$HOME/.local/bin:$PATH"; exec "$@"' _ "$@" </dev/null 9>&-
  fi
}

lab_session_claude() {
  local lab=$1
  shift
  # shellcheck disable=SC2046
  lab_session_run "$lab" env $(lab_session_unset) claude "$@"
}

lab_session_docker_isolated() {
  lab_session_run "$1" bash -c '
    config=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
    for dir in daemon jobs sessions; do
      mountpoint -q "$config/$dir" || exit 1
    done
  '
}

# One daemon serves every lab on its backend. Settings carry the lab's .envrc
# and override the identity inherited from the daemon.
lab_session_settings() {
  local label=$1 lab=${2:-} env='{}' de
  if de=$(lab_session_run "$lab" bash -c 'if [ -f .envrc ] && command -v direnv >/dev/null; then direnv export json; fi' 2>/dev/null) && [ -n "$de" ]; then
    env=$(jq -c 'with_entries(select(.value != null))' <<<"$de") || env='{}'
  fi
  jq -cn --argjson e "$env" --arg l "$label" --arg blank "$LAB_SESSION_BLANK_ENV" \
    --arg lab "$lab" \
    '{env: ($e + {CLAUDE_LABEL: $l} + ($blank | split(" ") | map(select(. != "")) | map({(.): ""}) | add // {})
        + (if $lab == "" then {} else {CLAUDE_CODE_DISABLE_AUTO_MEMORY: "1"} end))}'
}

# lab_session_rows <cwd> <lab-or-empty> [--all] — background sessions as JSON
# lines, newest first. A session belongs to a lab by exact cwd: `--cwd` matches
# a prefix, and a pane's own Claude is listed as well.
lab_session_rows() {
  local wt=$1 lab=$2 phys=$1 json
  shift 2
  if [ -z "$lab" ]; then phys=$(cd "$wt" 2>/dev/null && pwd -P) || phys=$wt; fi
  json=$(lab_session_claude "$lab" agents --json "$@" 2>/dev/null) || return 1
  jq -c --arg a "$wt" --arg b "$phys" \
    '[.[] | select(.kind == "background" and (.cwd == $a or .cwd == $b))] | sort_by(-.startedAt) | .[]' <<<"$json"
}

# lab_session_running <cwd> [lab] — the short ids of the lab's running sessions,
# newest first. Non-zero when Claude cannot be asked.
lab_session_running() {
  local rows
  rows=$(lab_session_rows "$1" "${2:-}") || return 1
  jq -r 'select(.pid != null) | .id' <<<"$rows"
}

# lab_session_stop <cwd> [lab] — stop and wait for every running session of a
# lab. Without Claude installed there is none.
lab_session_stop() {
  local wt=$1 lab=${2:-} ids id deadline has_claude
  has_claude=$(lab_session_run "$lab" bash -c 'command -v claude || true') || return 1
  [ -n "$has_claude" ] || return 0
  ids=$(lab_session_running "$wt" "$lab") || { echo "lab: cannot list Claude sessions" >&2; return 1; }
  [ -n "$ids" ] || return 0
  for id in $ids; do lab_session_claude "$lab" stop "$id" >/dev/null 2>&1 || true; done
  deadline=$((SECONDS + LAB_SESSION_WAIT))
  while (( SECONDS <= deadline )); do
    ids=$(lab_session_running "$wt" "$lab") || { echo "lab: cannot list Claude sessions" >&2; return 1; }
    [ -n "$ids" ] || return 0
    sleep 0.25
  done
  echo "lab: Claude session ${ids//$'\n'/ } of $wt is still running" >&2
  return 1
}

lab_session_stop_backend() {
  local wt
  wt=$(lab_session_run "$1" bash -c 'pwd -P') || return 1
  lab_session_stop "$wt" "$1"
}

# lab_session_inside <worktree> — true when stopping the lab's session would take
# this process down with it. The stop kills the session's shells and what shares
# their terminal session, but not a setsid descendant, so: a running session is
# an ancestor, and this process is in the same session as the shell it spawned.
lab_session_inside() {
  command -v claude >/dev/null 2>&1 || return 1
  local pids p=$BASHPID prev="" stat mine=""
  pids=" $(lab_session_rows "$1" "" | jq -r 'select(.pid != null) | .pid' | tr '\n' ' ') "
  [ -n "${pids// }" ] || return 1
  while [ "$p" -gt 1 ] 2>/dev/null; do
    stat=$(cat "/proc/$p/stat" 2>/dev/null) || return 1
    # Fields after the parenthesised command name: state ppid pgrp session.
    # shellcheck disable=SC2086
    set -- ${stat##*) }
    [ -n "$mine" ] || mine=$4
    if [[ "$pids" == *" $p "* ]]; then
      [ -z "$prev" ] || [ "$prev" = "$mine" ]
      return
    fi
    prev=$4
    p=$2
  done
  return 1
}

# lab_session_settle <worktree> <label> [claude-arg...] — find or start a lab's
# session and print its short id, for a view to attach to. Under a per-worktree
# lock, so two views attaching at once cannot both launch.
#
# With --continue (a relaunch): the running session; else the newest stopped one
# whose transcript is still in the project dir, reopened under its own id; else
# a copy of the latest conversation there; else a clean start. --continue only
# reaches claude for the copy: with no conversation the session crash-loops.
# Without it: stop what runs and start a new session with the args.
lab_session_settle() {
  local wt=$1 label=$2
  shift 2
  [ -d "$wt" ] || { echo "lab: no worktree at $wt" >&2; return 1; }
  (cd "$wt" && lab_session_lock "$wt" lab_session_settle_locked "$wt" "$label" "${wt##*/}" "" "$@")
}

lab_session_settle_backend() {
  local lab=$1 label=$2
  shift 2
  lab_session_lock "$LAB_BACKEND/$LAB_CONTAINER" \
    lab_session_settle_locked "" "$label" "${LAB_WORKTREE##*/}" "$lab" "$@"
}

# lab_session_open <lab> [claude-arg...] — after lab_resolve: start the lab's
# container if it has one, then settle its session (above) and print the id.
# Returns 3 for a docker container without the private session mounts, whose
# Claude has to be owned by a pane.
lab_session_open() {
  local lab=$1 label
  shift
  if [ "$LAB_BACKEND" = docker ]; then
    lab_container_up "$LAB_CONTAINER" \
      || { echo "lab: cannot start container $LAB_CONTAINER" >&2; return 1; }
  fi
  label=$(lab_head "$lab")
  if [ "$LAB_BACKEND" = host ]; then
    lab_session_settle "$LAB_WORKTREE" "$label" "$@"
  elif [ "$LAB_BACKEND" = coder ] || lab_session_docker_isolated "$lab"; then
    lab_session_settle_backend "$lab" "$label" "$@"
  else
    return 3
  fi
}

lab_session_lock() {
  local key=$1 lock
  shift
  lock="${XDG_RUNTIME_DIR:-/tmp}/lab-session-${key//[^a-zA-Z0-9]/-}.lock"
  (
    flock -w 60 9 || { echo "lab: another attach of $key holds $lock" >&2; exit 1; }
    "$@"
  ) 9>"$lock"
}

lab_session_history() {
  local dir short full
  dir=$(lab_claude_project_dir "$PWD")
  while read -r short full; do
    if [ -n "$short" ] && [ -f "$dir/$full.jsonl" ]; then
      printf '%s' "$short"
      return
    fi
  done <<<"$1"
  if compgen -G "$dir/*.jsonl" >/dev/null; then printf '%s' --continue; fi
}

lab_session_settle_locked() {
  local wt=$1 label=$2 name=$3 lab=$4
  local a resume=0 args=() id="" rows candidates reopen_name="" cmd settings out deadline opts=()
  shift 4
  if [ -n "$lab" ]; then wt=$(lab_session_run "$lab" bash -c 'pwd -P') || return 1; fi
  for a in "$@"; do
    if [ "$a" = --continue ]; then resume=1; else args+=("$a"); fi
  done
  if [ "$resume" = 1 ]; then
    id=$(lab_session_running "$wt" "$lab") || { echo "lab: cannot list Claude sessions" >&2; return 1; }
    id=${id%%$'\n'*}
    [ -z "$id" ] || { printf '%s' "$id"; return 0; }
    rows=$(lab_session_rows "$wt" "$lab" --all) || { echo "lab: cannot list Claude sessions" >&2; return 1; }
    # A Coder claim keeps /workspace. Reopening its old row would restore the old label.
    if [ -n "$lab" ] && [ "$LAB_BACKEND" = coder ]; then reopen_name=$name; fi
    candidates=$(jq -r --arg name "$reopen_name" \
      'select(.pid == null and ($name == "" or .name == $name)) | "\(.id) \(.sessionId)"' <<<"$rows") || return 1
    if [ -z "$lab" ]; then
      id=$(lab_session_history "$candidates")
    else
      id=$(lab_session_run "$lab" bash -c "$(declare -f lab_claude_project_dir lab_session_history)
        lab_session_history \"\$1\"" _ "$candidates") || return 1
    fi
    opts=(--recorded-effort)
    if [ "$id" = --continue ]; then args+=(--continue); id=""; fi
  else
    if [ -z "$lab" ] && lab_session_inside "$wt"; then
      echo "lab: runs inside the Claude session of $wt, which a fresh start stops — run it from another shell" >&2
      return 1
    fi
    lab_session_stop "$wt" "$lab" || return 1
  fi

  # Reopened by respawn, not left to the view's `claude attach`, so it runs
  # before the lock drops and a second view finds it. Either call may start the
  # daemon, which keeps the environment it was started with.
  if [ -n "$id" ]; then
    out=$(lab_session_claude "$lab" respawn "$id" 2>&1) \
      || { echo "lab: cannot reopen Claude session $id: $out" >&2; return 1; }
  else
    settings=$(lab_session_settings "$label" "$lab") || return 1
    cmd=$(lab_claude_cmd --bg "$name" "$settings" ${opts[@]+"${opts[@]}"} "$label" ${args[@]+"${args[@]}"})
    out=$(lab_session_run "$lab" bash -c "$cmd" 2>&1 </dev/null) || { echo "lab: claude --bg failed: $out" >&2; return 1; }
  fi
  deadline=$((SECONDS + LAB_SESSION_WAIT))
  while (( SECONDS <= deadline )); do
    a=$(lab_session_running "$wt" "$lab") || { echo "lab: cannot list Claude sessions" >&2; return 1; }
    a=${a%%$'\n'*}
    if [ -n "$a" ]; then printf '%s' "$a"; return 0; fi
    sleep 0.25
  done
  echo "lab: no Claude session for $wt ${LAB_SESSION_WAIT}s after starting it${out:+: $out}" >&2
  return 1
}

# --- tasks ------------------------------------------------------------------

# Through TASKS_ROOT, so relocating the queue moves lab_task_find and taskania
# together — two roots that can disagree would name a lab after a task taskania
# does not see.
LAB_TASKS_ROOT="${LAB_TASKS_ROOT:-${TASKS_ROOT:-$HOME/repos/tasks}}"

# lab_task_find <project> <id> [dir...] — the task path for a bare 3-digit id.
# Ids repeat across projects and the letter prefix is priority
# (taskania reprioritize rewrites it), so the glob matches on the digits alone.
# More than one hit is an error: nothing here may guess which task a lab is for.
# Exits 1 for "none" and 2 for "ambiguous" — a caller that treats a missing task
# as permission to proceed must not read an unresolved one the same way.
lab_task_find() {
  local project=$1 id=$2 dir f hits=()
  shift 2
  [ $# -gt 0 ] || set -- todo planning planned active stale
  for dir in "$@"; do
    for f in "$LAB_TASKS_ROOT/$project/$dir/"?"$id"-*.md; do
      [ -e "$f" ] && hits+=("$f")
    done
  done
  if [ "${#hits[@]}" -eq 0 ]; then
    echo "lab: no task $id in $LAB_TASKS_ROOT/$project" >&2; return 1
  fi
  if [ "${#hits[@]}" -gt 1 ]; then
    echo "lab: task id $id is ambiguous:" >&2
    printf '  %s\n' "${hits[@]}" >&2
    return 2
  fi
  printf '%s' "${hits[0]}"
}
