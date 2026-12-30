#!/usr/bin/env bash
# Unit tests for lab-lib.sh — the derivations every lab script shares: names,
# heads, truncation, project resolution, task lookup. Also checks lab-view-lib.sh's
# caller backend.
#
# Self-contained: temp checkouts and a temp lab.conf, no docker, coder or tmux.
# Usage: test-lab-lib.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the lab-lib.sh unit tests."
    echo "Usage: test-lab-lib.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

# The working tree's find-project.sh, not whatever the installer last linked.
export PATH="$SCRIPT_DIR/../scripts:$PATH"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/one" "$TMP/two"
cat > "$TMP/lab.conf" <<CONF
LAB_ONE_CHECKOUT=$TMP/one/Proj
LAB_ONE_CONTAINER_PREFIX=one-
LAB_ONE_PROVISIONER=$TMP/provision.sh
LAB_ONE_BACKEND=docker
LAB_TWO_CHECKOUT=$TMP/two/Two
LAB_TWO_CONTAINER_PREFIX=two-
LAB_THREE_CHECKOUT=$TMP/three/Three
LAB_THREE_PROVISIONER=$TMP/provision.sh
CONF

export LAB_CONF="$TMP/lab.conf"
export LAB_TASKS_ROOT="$TMP/tasks"
export TMUX_TMPDIR="$TMP/tmux" XDG_RUNTIME_DIR="$TMP/run"
mkdir -p "$TMUX_TMPDIR" "$XDG_RUNTIME_DIR"
unset TMUX LAB_PROJECT_OVERRIDE

source "$SCRIPT_DIR/../scripts/lab-lib.sh"

# --- backends ---------------------------------------------------------------
ok "backend h" "$(lab_backend hlab-tmp1)" host
ok "backend d" "$(lab_backend dlab-238-x)" docker
ok "backend c" "$(lab_backend cwt3)" coder
ok "backend word passthrough" "$(lab_backend docker)" docker
fails lab_backend zzz
ok "letter" "$(lab_backend_letter coder)" c

# --- names ------------------------------------------------------------------
ok "head of claimed" "$(lab_head dlab-238-fix-the-nasty-bug)" dlab-238
ok "head of anonymous" "$(lab_head dlab-tmp1)" dlab-tmp1
ok "head of fixture" "$(lab_head dwt1)" dwt1
ok "task id" "$(lab_task_id clab-039-settle)" 039
ok "task id of anonymous" "$(lab_task_id clab-tmp2)" ""

lab_is_lab dlab-238-x; ok "is_lab claimed" "$?" 0
lab_is_lab hlab-tmp9; ok "is_lab anonymous" "$?" 0
lab_is_lab dwt1; ok "is_lab fixture" "$?" 1
lab_is_anonymous dlab-tmp1; ok "is_anonymous" "$?" 0
lab_is_anonymous dlab-238-x; ok "is_anonymous claimed" "$?" 1

# The whole workspace name has to fit Coder's 32-character cap, and the prefix
# and id eat into it before the slug does.
n=$(lab_claimed_name docker 238 fix-the-nasty-bug widget-)
ok "claimed name truncates" "$n" dlab-238-fix-the-nasty-bu
ok "claimed name fits the cap" "$((${#n} + 7))" 32
# A cut landing on a separator would leave a name Coder rejects.
ok "no trailing hyphen" "$(lab_claimed_name docker 238 three-word-slug-here widget-)" dlab-238-three-word-slug
ok "short slug untouched" "$(lab_claimed_name host 001 ab widget-)" hlab-001-ab
# A prefix long enough to leave no room drops the slug rather than overflowing.
ok "no budget leaves the head" "$(lab_claimed_name coder 001 anything averyveryverylongprefix-)" clab-001

ok "project key" "$(lab_project_key my-proj.x)" MY_PROJ_X
lab_project_key my-proj.x out_key
ok "project key into a variable" "$out_key" MY_PROJ_X
ok "project key maps a multibyte char byte-wise, as tr does" "$(lab_project_key café)" CAF__
ok "strip prefix" "$(lab_strip_prefix two-clab-001-x)" clab-001-x
ok "strip prefix leaves unknown" "$(lab_strip_prefix zz-clab-001-x)" zz-clab-001-x

# --- claude -----------------------------------------------------------------
ok "claude cmd" "$(lab_claude_cmd dlab-238)" "CLAUDE_LABEL=dlab-238 claude --effort medium"
ok "claude cmd no auto memory" "$(lab_claude_cmd --no-auto-memory dwt1 --continue)" \
    "CLAUDE_LABEL=dwt1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 claude --effort medium --continue"
ok "claude cmd quotes what needs it" "$(lab_claude_cmd x '/plan-task 039')" \
    "CLAUDE_LABEL=x claude --effort medium '/plan-task 039'"
ok "claude cmd skips empty args" "$(lab_claude_cmd x '')" "CLAUDE_LABEL=x claude --effort medium"
ok "claude cmd takes the caller's effort" "$(lab_claude_cmd x --model fable --effort medium)" \
    "CLAUDE_LABEL=x claude --model fable --effort medium"
ok "caller's effort beats the recorded one" "$(lab_claude_cmd --recorded-effort x --effort high --continue)" \
    "CLAUDE_LABEL=x claude --effort high --continue"
# A background session takes the daemon's environment, not its launcher's, so the
# label goes in through --settings and the view's pane variables are blanked there.
ok "claude bg cmd" "$(cd "$TMP" && LAB_SESSION_BLANK_ENV='PA PB' &&
    lab_claude_cmd --bg Proj-hlab-tmp1 "$(lab_session_settings x)" x '/plan-task 039')" \
    "env -u CLAUDE_LABEL -u LAB_PROJECT_OVERRIDE -u PA -u PB claude --bg --name Proj-hlab-tmp1 --settings '{\"env\":{\"CLAUDE_LABEL\":\"x\",\"PA\":\"\",\"PB\":\"\"}}' --effort medium '/plan-task 039'"

CLAUDE_ENV_BIN="$TMP/claude-env-bin"
mkdir -p "$CLAUDE_ENV_BIN"
cat > "$CLAUDE_ENV_BIN/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "$1" "${LAB_PROJECT_OVERRIDE-unset}"
STUB
chmod +x "$CLAUDE_ENV_BIN/claude"
ok "claude --bg strips the project override" \
    "$(PATH="$CLAUDE_ENV_BIN:$PATH" LAB_PROJECT_OVERRIDE=ONE \
        bash -c "$(lab_claude_cmd --bg Proj-hlab-tmp1 '{}' x)")" "--bg|unset"
for verb in agents stop respawn; do
    ok "claude $verb strips the project override" \
        "$(PATH="$CLAUDE_ENV_BIN:$PATH" LAB_PROJECT_OVERRIDE=ONE lab_session_claude "" "$verb")" "$verb|unset"
done

# The lookup runs in the command's own shell, so these eval it from the worktree.
# Writing the record via statusline.sh pins writer and reader to the same file.
RW="$TMP/relaunch/Proj-hlab-067-x"
RH="$TMP/relaunch-home"
mkdir -p "$RW" "$RH"
relaunch() {
    (cd "$RW" && export HOME="$RH" && claude() { printf '%s' "$*"; } \
        && eval "$(lab_claude_cmd --recorded-effort x "$@")")
}
ok "relaunch without a record stays at medium" "$(relaunch --continue)" "--effort medium --continue"
RP=$(HOME=$RH lab_claude_project_dir "$RW")
mkdir -p "$RP" && touch "$RP/s.jsonl"
printf '{"effort":{"level":"high"},"transcript_path":"%s"}' "$RP/s.jsonl" \
    | HOME=$RH "$SCRIPT_DIR/../claude/statusline.sh" >/dev/null
ok "relaunch resumes the recorded effort" "$(relaunch --continue)" "--effort high --continue"
ok "docker relaunch reads the record with auto memory off" \
    "$(cd "$RW" && HOME=$RH && claude() { printf '%s %s' "${CLAUDE_CODE_DISABLE_AUTO_MEMORY:-}" "$*"; } \
        && eval "$(lab_claude_cmd --recorded-effort --no-auto-memory x --continue)")" \
    "1 --effort high --continue"

# Claude keys session state on this path, which is why the claim rename carries
# it. Only separators a checkout path actually contains are pinned here; how
# Claude encodes a dot or an underscore is unverified, and a wrong guess would
# make the claim's move a no-op rather than corrupt anything.
ok "project dir encoding" "$(lab_claude_project_dir /home/u/repos/p/Proj-dlab-238-x)" \
    "$HOME/.claude/projects/-home-u-repos-p-Proj-dlab-238-x"

# --- project resolution -----------------------------------------------------
mkdir -p "$TMP/one/Proj-dlab-238-x"
lab_resolve dlab-238-x
ok "resolve picks the project owning the worktree" "$LAB_PROJECT_KEY" ONE
ok "resolve worktree" "$LAB_WORKTREE" "$TMP/one/Proj-dlab-238-x"
ok "resolve container" "$LAB_CONTAINER" "one-dlab-238-x"
ok "resolve backend" "$LAB_BACKEND" docker
ok "resolve provisioner" "$LAB_PROVISIONER" "$TMP/provision.sh"

LAB_PROJECT_OVERRIDE=two lab_resolve hlab-tmp1
ok "override wins" "$LAB_WORKTREE" "$TMP/two/Two-hlab-tmp1"

# No local evidence: the cwd decides, because a launchpad stands in its project's
# main checkout. This is also what keeps a coder lab — which has neither a
# worktree nor a container — off the network on the common path.
mkdir -p "$TMP/two/Two"
(cd "$TMP/two/Two" && git init -q .) 2>/dev/null
ok "cwd decides when nothing local says" \
    "$(cd "$TMP/two/Two" && lab_resolve clab-007-y && echo "$LAB_CONTAINER")" two-clab-007-y
ok "resolving away from a checkout finds the project with the workspace" \
    "$(cd "$TMP" && unset LAB_WORKSPACES && \
        coder() { printf '%s\n' '[{"name":"two-clab-007-y"}]'; } && \
        lab_resolve clab-007-y && echo "$LAB_PROJECT_KEY|$LAB_CONTAINER")" \
    "TWO|two-clab-007-y"
# A cwd outside any repo is just a shell that happens to be elsewhere, not an
# answer.
fails bash -c 'cd /tmp && source "'"$SCRIPT_DIR"'/../scripts/lab-lib.sh" && lab_resolve hlab-tmp9'

# The backend a project's labs land in when nothing else says. Without a
# provisioner host is the only backend that can be built, so it is the default
# rather than a guess. A project that could build another and declares none gets
# none invented for it — creation asks there instead.
lab_project_paths one
ok "project default backend" "$LAB_DEFAULT_BACKEND" docker
lab_project_paths two
ok "no provisioner defaults to host" "$LAB_DEFAULT_BACKEND" host
lab_project_paths three
ok "a provisioner and no default declared" "$LAB_DEFAULT_BACKEND" ""

# --- undeclared projects ------------------------------------------------------
# A repo lab.conf does not list still gets labs: host ones, beside its main
# checkout, which only a cwd inside the repo can locate.
G="$TMP/repos/gadget"
mkdir -p "$G/src"
git -C "$G" init -q
git -C "$G" -c user.email=t@t -c user.name=T commit -q --allow-empty -m init
git -C "$G" worktree add -q --detach "$G-hlab-tmp1" 2>/dev/null
ok "undeclared: checkout, default backend, nothing to provision" \
    "$(cd "$G/src" && lab_project_paths gadget && echo "$LAB_CHECKOUT|$LAB_DEFAULT_BACKEND|$LAB_PROVISIONER")" \
    "$G|host|"
# From inside one of its labs the checkout is still the repo's own, or a lab made
# there would land beside the lab instead of beside the repo.
ok "undeclared: a lab answers with the main checkout" \
    "$(cd "$G-hlab-tmp1" && lab_project_paths gadget && echo "$LAB_CHECKOUT")" "$G"
fails bash -c 'cd "'"$TMP/two/Two"'" && source "'"$SCRIPT_DIR"'/../scripts/lab-lib.sh" && lab_project_paths gadget'

mkdir -p "$TMP/bin"
cat > "$TMP/bin/find-project.sh" <<'STUB'
#!/usr/bin/env bash
printf 'lookup\n' >> "$PROJECT_LOG"
printf 'gadget\n'
STUB
chmod +x "$TMP/bin/find-project.sh"
backends=$(cd "$G-hlab-tmp1" && PATH="$TMP/bin:$PATH" PROJECT_LOG="$TMP/project-log" \
    bash "$SCRIPT_DIR/../tmux/lab-backends.sh")
ok "backend chooser resolves an undeclared project with one lookup" \
    "$backends|$(wc -l < "$TMP/project-log")" "host|1"

ok "undeclared: resolve from the repo" \
    "$(cd "$G" && lab_resolve hlab-tmp1 && echo "$LAB_PROJECT|$LAB_WORKTREE|$LAB_BACKEND")" \
    "gadget|$G-hlab-tmp1|host"
ok "undeclared: resolve from inside the lab" \
    "$(cd "$G-hlab-tmp1" && lab_resolve hlab-tmp1 && echo "$LAB_WORKTREE")" "$G-hlab-tmp1"
# Tmp indexes and task ids are per project, so a name can exist in two. The one
# beside the caller's own checkout is the one meant; elsewhere the declared
# project still answers.
mkdir -p "$TMP/one/Proj-hlab-tmp1"
ok "shared name: the cwd's undeclared repo wins" \
    "$(cd "$G" && lab_resolve hlab-tmp1 && echo "$LAB_PROJECT|$LAB_WORKTREE")" "gadget|$G-hlab-tmp1"
ok "shared name: away from the repo the declared project answers" \
    "$(cd /tmp && lab_resolve hlab-tmp1 && echo "$LAB_PROJECT_KEY")" ONE
mkdir -p "$TMP/two/Two-dlab-238-x"
ok "shared name: the cwd's declared project wins" \
    "$(cd "$TMP/two/Two" && lab_resolve dlab-238-x && echo "$LAB_PROJECT_KEY")" TWO
rmdir "$TMP/one/Proj-hlab-tmp1" "$TMP/two/Two-dlab-238-x"

# A picker resolves every lab from one cwd, so git answers for that cwd once. A cd
# asks again.
mkdir -p "$G-hlab-tmp7" "$TMP/two/Two-hlab-tmp7"
ok "resolving many labs asks git once per cwd" \
    "$(cd "$G" && git() { echo x >> "$TMP/git-log"; command git "$@"; }
       lab_resolve hlab-tmp7 && lab_resolve hlab-tmp7 && echo "$LAB_WORKTREE|$(wc -l < "$TMP/git-log")")" \
    "$G-hlab-tmp7|1"
ok "and looks up an undeclared project once" \
    "$(cd "$G" && export PATH="$TMP/bin:$PATH" PROJECT_LOG="$TMP/project-log2"
       lab_resolve hlab-tmp7 && lab_resolve hlab-tmp7 && echo "$LAB_PROJECT|$(wc -l < "$PROJECT_LOG")")" \
    "gadget|1"
ok "a cd resolves beside the new checkout" \
    "$(cd "$G" && lab_resolve hlab-tmp7 && cd "$TMP/two/Two" && lab_resolve hlab-tmp7 && echo "$LAB_WORKTREE")" \
    "$TMP/two/Two-hlab-tmp7"
rmdir "$G-hlab-tmp7" "$TMP/two/Two-hlab-tmp7"

# Host is the only backend an undeclared repo can have, so standing in one says
# nothing about another project's coder lab.
fails bash -c 'cd "'"$G"'" && source "'"$SCRIPT_DIR"'/../scripts/lab-lib.sh" && LAB_WORKSPACES= lab_resolve clab-007-y'

# A lone declared project answers only for a coder lab, which has no local
# evidence and which an undeclared repo cannot have.
printf 'LAB_ONE_CHECKOUT=%s\nLAB_ONE_CONTAINER_PREFIX=one-\n' "$TMP/one/Proj" > "$TMP/one-only.conf"
ok "one declared project leaves an undeclared lab alone" \
    "$(cd "$G" && LAB_CONF="$TMP/one-only.conf" bash -c 'source "'"$SCRIPT_DIR"'/../scripts/lab-lib.sh" && lab_resolve hlab-tmp1 && echo "$LAB_PROJECT"')" \
    gadget
ok "one declared project still answers for a coder lab" \
    "$(cd /tmp && LAB_CONF="$TMP/one-only.conf" bash -c 'source "'"$SCRIPT_DIR"'/../scripts/lab-lib.sh" && lab_resolve clab-001-x && echo "$LAB_CONTAINER"')" \
    one-clab-001-x

lab_project_paths one
ok "supplied backend answers before the project" "$(lab_backend_fallback coder)" coder
ok "no supplied backend leaves the project's" "$(lab_backend_fallback)" docker
lab_project_paths three
ok "neither answers" "$(lab_backend_fallback '')" ""

# --- view lib ---------------------------------------------------------------
source "$SCRIPT_DIR/../tmux/lab-view-lib.sh"

# The caller pane's lab answers before the project: standing in one backend and
# asking for a task is not a request to leave it. Stubbed rather than served.
tmux() { [ "$*" = "show-options -pvt %9 @backend" ] && printf 'coder\n'; }
lab_project_paths one
ok "caller pane's backend answers before the project" "$(lab_backend_fallback "$(lab_pane_backend %9)")" coder
ok "no caller pane leaves the project's" "$(lab_backend_fallback "$(lab_pane_backend '')")" docker
unset -f tmux

# --- tasks ------------------------------------------------------------------
mkdir -p "$TMP/tasks/proj"/{todo,planning,planned,active}
touch "$TMP/tasks/proj/planned/N039-settle-agent-environment-flow.md"
ok "task found by bare id" "$(lab_task_find proj 039)" \
    "$TMP/tasks/proj/planned/N039-settle-agent-environment-flow.md"
fails lab_task_find proj 111
# The letter is priority and taskania reprioritize rewrites it, so two files can
# share an id only by mistake — and guessing between them would bind the lab to
# the wrong task.
touch "$TMP/tasks/proj/todo/A039-other.md"
fails lab_task_find proj 039
rm "$TMP/tasks/proj/todo/A039-other.md"
ok "task found in an explicit dir" "$(lab_task_find proj 039 planned)" \
    "$TMP/tasks/proj/planned/N039-settle-agent-environment-flow.md"
fails lab_task_find proj 039 todo

# --- view window names -------------------------------------------------------
touch "$TMP/tasks/proj/planned/N276-redesign-the-nexus.md"
ok "window name takes whole words from the task" \
    "$(lab_window_name proj hlab-276-redesign-th)" 276-redesign-the
mkdir -p "$TMP/tasks/proj/done"
mv "$TMP/tasks/proj/planned/N276-redesign-the-nexus.md" "$TMP/tasks/proj/done/"
ok "window name of a finished task" "$(lab_window_name proj dlab-276-redesign-th)" 276-redesign-the
rm "$TMP/tasks/proj/done/N276-redesign-the-nexus.md"
ok "window name without a task file" "$(lab_window_name proj hlab-276-redesign-th)" 276-redesign-th
ok "window name of a one-word slug" "$(lab_window_name proj hlab-276-nexus)" 276-nexus
ok "window name of an anonymous lab" "$(lab_window_name proj hlab-tmp1)" hlab-tmp1
ok "window name of a fixture" "$(lab_window_name proj dwt1)" dwt1

# --- the lab of a task ------------------------------------------------------
# The id identifies a lab and the slug is decoration, so this lookup takes no
# slug at all. A task renamed between grooming and implementation derives a
# different name for the same lab, and a probe on the whole derived name misses
# the lab already holding the work and mints a second one beside it.
lab_project_paths one
mkdir -p "$TMP/one/Proj-hlab-041-the-old-title"
ok "lab found by task id alone" "$(lab_task_lab host 041)" hlab-041-the-old-title
ok "no lab for the task" "$(lab_task_lab host 900)" ""

# Per backend: worktree dirs for host, those and the container list for docker,
# the workspace list for coder. The prefix is one project's, so another project's
# lab cannot answer for this one.
docker() { [ "$*" = "ps -a --format {{.Names}}" ] && printf 'one-dlab-041-other-slug\ntwo-dlab-041-elsewhere\nunrelated\n'; }
ok "docker reads the container list" "$(lab_task_lab docker 041)" dlab-041-other-slug
ok "host reads the worktrees" "$(lab_task_lab host 041)" hlab-041-the-old-title
mkdir -p "$TMP/one/Proj-dlab-041-other-slug" "$TMP/one/Proj-dlab-042-pruned"
ok "a container and its worktree are one docker lab" "$(lab_task_lab docker 041)" dlab-041-other-slug
ok "docker reads a worktree with no container" "$(lab_task_lab docker 042)" dlab-042-pruned
mkdir -p "$TMP/one/Proj-dlab-041-third"
fails lab_task_lab docker 041
rmdir "$TMP/one/Proj-dlab-"*
unset -f docker

# --- starting a container ---------------------------------------------------
# runc refuses a bind mount whose source file is replaced mid-mount, and a host
# Claude replaces ~/.claude.json on every write, so a start can lose a race that
# the next attempt wins. One that keeps failing passes docker's error up.
# Counted in a file: the call runs in a command substitution, so a variable
# decremented there would not survive to the next attempt.
docker() {
  [ "$1" = start ] || return 1
  printf '%s\n' "$2" >> "$TMP/starts"
  [ "$(wc -l < "$TMP/starts")" -gt "$START_FAILS" ] && return 0
  echo "mountpoint was moved" >&2
  return 1
}
sleep() { :; }
START_FAILS=1
: > "$TMP/starts"
lab_container_up box 2>/dev/null; ok "a start that loses one race succeeds" "$?" 0
ok "the lost race is retried" "$(wc -l < "$TMP/starts")" 2
START_FAILS=99
: > "$TMP/starts"
ok "a start that keeps failing passes docker's error up" \
    "$(lab_container_up box 2>&1; echo "rc=$?")" "$(printf 'mountpoint was moved\nrc=1')"
ok "a start that keeps failing gives up after three" "$(wc -l < "$TMP/starts")" 3
unset -f docker sleep

unset LAB_WORKSPACES
coder() { printf '%s\n' '[{"name":"one-clab-041-x"}]'; }
lab_workspace_exists one-clab-041-x
ok "a listed workspace exists" "$?" 0
lab_workspace_exists one-clab-041
ok "a partial workspace name does not exist" "$?" 1
unset LAB_WORKSPACES
coder() { echo "coder's own error" >&2; return 1; }
(
  set -euo pipefail
  lab_workspace_exists one-clab-041-x || printf 'exists rc=%s\n' "$?" >&2
  lab_task_lab coder 041
  exit 99
) > "$TMP/strict.out" 2> "$TMP/strict.err"
ok "strict shell survives a failed existence probe and reports a failed task lookup" \
    "$?|$(cat "$TMP/strict.out")|$(cat "$TMP/strict.err")" \
    "$(printf '1||exists rc=1\nlab: coder could not be reached')"
unset -f coder

coder() {
  printf 'list\n' >> "$TMP/workspace-calls"
  [ -n "$CODER_LIST" ] || return 1
  printf '%s\n' "$CODER_LIST"
}
CODER_LIST='[{"name":"one-clab-041-x"},{"name":"two-clab-007-y"}]'
: > "$TMP/workspace-calls"
(
  unset LAB_WORKSPACES
  lab_workspace_exists one-clab-041-x &&
      lab_workspace_exists two-clab-007-y &&
      ! lab_workspace_exists one-clab-041
)
ok "three existence probes share one workspace list" "$?|$(wc -l < "$TMP/workspace-calls")" "0|1"

: > "$TMP/workspace-calls"
(
  cd "$TMP" && unset LAB_WORKSPACES && lab_resolve clab-007-y
)
ok "last-resort project resolution shares the list across projects" "$?|$(wc -l < "$TMP/workspace-calls")" "0|1"

: > "$TMP/workspace-calls"
(
  unset LAB_WORKSPACES
  lab_task_lab coder 041 > "$TMP/task-lab.out" && lab_workspace_exists two-clab-007-y
)
ok "a task lookup fills the cache for the next probe" \
    "$?|$(cat "$TMP/task-lab.out")|$(wc -l < "$TMP/workspace-calls")" "0|clab-041-x|1"

: > "$TMP/workspace-calls"
states=$(
  unset LAB_WORKSPACES
  CODER_LIST=
  lab_workspaces_load > "$TMP/load.out"
  printf '%s|%s|%s\n' "$?" "${LAB_WORKSPACES+set}" "$(cat "$TMP/load.out")"
  lab_workspaces > "$TMP/workspaces"
  printf '%s|%s|%s\n' "$?" "${LAB_WORKSPACES+set}" "$(cat "$TMP/workspaces")"
  lab_workspace_exists one-clab-041-x
  printf '%s|%s\n' "$?" "${LAB_WORKSPACES+set}"
  CODER_LIST='[]'
  lab_workspaces_load
  printf '%s|%s|%s\n' "$?" "${LAB_WORKSPACES+set}" "${LAB_WORKSPACES-}"
  lab_workspace_exists one-clab-041-x
  printf '%s' "$?"
)
ok "failed reads retry until Coder answers with an empty list" \
    "$states|$(wc -l < "$TMP/workspace-calls")" "$(printf '1||\n1||\n1|\n0|set|\n1|4')"
unset -f coder

# A preset empty list keeps this lookup off the network.
LAB_WORKSPACES=''
ok "a backend with no lab for it" "$(lab_task_lab coder 041)" ""
coder() { echo asked >> "$TMP/coder-calls"; }
ok "a preset workspace list, even an empty one, is not asked for again" \
    "$(lab_workspaces; echo "rc=$?")|$(cat "$TMP/coder-calls" 2>/dev/null)" "$(printf '\nrc=0|')"

# lookup <backend> — how the lookup of task 041 ends: stdout|status|stderr.
lookup() {
  local out rc=0
  out=$(lab_task_lab "$1" 041 2>"$TMP/lookup.err") || rc=$?
  printf '%s|%s|%s' "$out" "$rc" "$(cat "$TMP/lookup.err")"
}

# A backend that cannot be asked is not one that has no lab: read as none, the
# task gets a second lab beside the one it could not see.
unset LAB_WORKSPACES
coder() { echo "coder's own error" >&2; return 1; }
ok "an unreachable coder is not a missing lab" "$(lookup coder)" "|1|lab: coder could not be reached"
# In this shell, not a substitution, where a cached failure would be lost anyway.
lab_workspaces > "$TMP/workspaces"
ok "a failed workspace listing says so" "$?|$(cat "$TMP/workspaces")" "1|"
coder() { echo '[{"name":"one-clab-041-x"},{"name":"two-clab-041-y"}]'; }
lab_workspaces > "$TMP/workspaces"
ok "a failed workspace listing is not cached" "$?|$(cat "$TMP/workspaces")" \
    "$(printf '0|one-clab-041-x\ntwo-clab-041-y')"
unset LAB_WORKSPACES
ok "coder reads the workspace list" "$(lookup coder)" "clab-041-x|0|"
coder() { echo '[{"name":"one-clab-041-x"},{"name":"one-clab-041-y"}]'; }
ok "two labs are refused by name" "$(lookup coder)" \
    "$(printf '|2|lab: task 041 has more than one coder lab:\n  clab-041-x\n  clab-041-y')"
# An empty list is an answer: a user with no workspaces still gets a first lab.
coder() { printf '%s' "$CODER_LIST"; }
for CODER_LIST in '[]' null; do
  ok "coder list printing '$CODER_LIST' is no lab" "$(lookup coder)" "|0|"
done
for CODER_LIST in '' '{}' false 'not json' '[] []'; do
  ok "coder list printing '$CODER_LIST' is a failure" "$(lookup coder)" "|1|lab: coder could not be reached"
done
unset -f coder
LAB_WORKSPACES=''

docker() { echo "docker's own error" >&2; return 1; }
ok "an unreachable docker is not a missing lab" "$(lookup docker)" "|1|lab: docker could not be reached"
mkdir -p "$TMP/one/Proj-dlab-041-kept"
ok "nor does a worktree answer for it" "$(lookup docker)" "|1|lab: docker could not be reached"
rmdir "$TMP/one/Proj-dlab-041-kept"
unset -f docker

# Two labs for one task is the state this lookup exists to prevent, and picking
# one is the guess lab_task_find refuses to make in the other direction.
mkdir -p "$TMP/one/Proj-hlab-041-the-new-title"
fails lab_task_lab host 041
rmdir "$TMP/one/Proj-hlab-041-the-new-title"

# --- current lab ------------------------------------------------------------
ok "current from coder" "$(CODER_WORKSPACE_NAME=two-clab-001-x lab_current)" clab-001-x
ok "current from docker" "$(LAB_NAME=dlab-238-x lab_current)" dlab-238-x
# A host lab has no env marker: the worktree dir is the name, from anywhere inside it.
mkdir -p "$TMP/one/Proj-hlab-tmp4/modules/gui"
ok "current from a host lab subdir" \
    "$(cd "$TMP/one/Proj-hlab-tmp4/modules/gui" && lab_current)" hlab-tmp4
ok "current outside a lab" "$(cd "$TMP/one" && lab_current; echo)" ""

# --- reading a task id out of anything --------------------------------------
# A chooser shows a readable N238-slug, not three bare digits, so the id has to
# be read back out of a filename, a path, a bare id, or an annotated chooser line.
ok "read id bare" "$(lab_read_id 238)" 238
ok "read id from id-slug" "$(lab_read_id 238-fix-the-bug)" 238
ok "read id from a task filename" "$(lab_read_id N238-fix-the-bug.md)" 238
ok "read id from a path" "$(lab_read_id /a/b/A238-x.md)" 238
ok "read id from a chooser line" "$(lab_read_id $'238-fix-the-bug\t(2 saved · docker)')" 238
fails lab_read_id notanid
fails lab_read_id 23

# --- surviving conversations ------------------------------------------------
# A drop keeps ~/.claude/projects/<encoded> — the conversation, keyed on the
# worktree path, which the name and so the id determine. These find what is left
# to rebuild from. HOME is overridden per call so the real one is never touched.
H="$TMP/home"
proj() { printf '%s' "$H/.claude/projects/$(printf '%s' "$1" | sed 's/[^a-zA-Z0-9]/-/g')"; }
d_missin=$(proj "$TMP/one/Proj-dlab-265-selftest-missin")
d_constr=$(proj "$TMP/one/Proj-dlab-265-selftest-constr")
d_other=$(proj "$TMP/one/Proj-dlab-100-unrelated")
d_host=$(proj "$TMP/one/Proj-hlab-265-host-side")
mkdir -p "$d_missin" "$d_constr" "$d_other" "$d_host"
touch -d '2020-01-01' "$d_missin"
touch -d '2020-01-02' "$d_constr"

# Every slug a retitled task left, newest first — and only this id, this backend.
ok "finds both slugs of one id, newest first" \
    "$(HOME=$H lab_history_dirs "$TMP/one/Proj" d 265 | tr '\n' '|')" \
    "$d_constr|$d_missin|"
ok "nothing for an id with no conversation" \
    "$(HOME=$H lab_history_dirs "$TMP/one/Proj" d 999)" ""
ok "a different id is not matched" \
    "$(HOME=$H lab_history_dirs "$TMP/one/Proj" d 100 | tr '\n' '|')" "$d_other|"

# The scan the chooser groups: one row per surviving dir, backend letter, id, slug.
ok "scan reports backend, id and slug for each dir" \
    "$(HOME=$H lab_history_scan "$TMP/one/Proj" | cut -f2-4 | tr '\t' ' ' | sort | tr '\n' ';')" \
    "d 100 unrelated;d 265 selftest-constr;d 265 selftest-missin;h 265 host-side;"

# --- lab session ------------------------------------------------------------
# The stub keeps a roster the way the daemon does, so lookup, launch and stop
# run without a real Claude.
mkdir -p "$TMP/bin" "$TMP/stub"
stub_chrt "$TMP/bin"
ln -s "$SCRIPT_DIR/claude-stub.sh" "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH" CLAUDE_STUB_DIR="$TMP/stub"
SH="$TMP/session-home"
SW="$TMP/one/Proj-hlab-tmp4"
SO="$TMP/one/Proj-hlab-tmp4x"
mkdir -p "$SW" "$SO" "$SH"
SP=$(HOME=$SH lab_claude_project_dir "$SW")
LAB_SESSION_WAIT=1
LOGF="$CLAUDE_STUB_DIR/claude.log"

row() { jq -r --arg id "$1" ".[] | select(.id == \$id) | $2" "$CLAUDE_STUB_DIR/roster.json"; }
running_in() {
    jq -r --arg cwd "$1" '[.[] | select(.cwd == $cwd and .kind == "background" and .pid != null) | .id] | join(" ")' \
        "$CLAUDE_STUB_DIR/roster.json"
}
launches() { grep -c '^x|' "$LOGF"; }
settle() { HOME=$SH lab_session_settle "$SW" x "$@"; }
stop_all() { HOME=$SH lab_session_stop "$SW"; }
plant() {
    jq --argjson r "$1" '. + [$r]' "$CLAUDE_STUB_DIR/roster.json" > "$TMP/r.json" \
        && mv "$TMP/r.json" "$CLAUDE_STUB_DIR/roster.json"
}

# A view's pane must not leak into the session: the launch runs without the
# pane variables, and the session's env blanks them over the daemon's.
S1=$(TMUX=/sock,1,0 TMUX_PANE=%3 LAB_PANE_ID=%3 JUST_CALLER_PANE=%3 CLAUDE_LABEL=stale settle '/plan-task 238')
ok "a fresh start launches one session" "$(running_in "$SW")" "${S1:-no session}"
ok "the session is named after the worktree" "$(row "$S1" .name)" Proj-hlab-tmp4
ok "a fresh start passes the prompt" "$(tail -1 "$LOGF")" "x|--effort medium /plan-task 238"
ok "the launch runs without the pane variables" "$(row "$S1" '.leaked | tojson')" '""'
ok "the session's env carries the label and no pane" "$(row "$S1" '.settings.env | tojson')" \
    '{"CLAUDE_LABEL":"x","TMUX":"","TMUX_PANE":"","LAB_PANE_ID":"","JUST_CALLER_PANE":""}'

ok "resume from an idle shell takes the running session" "$(TEST_POLICY=SCHED_IDLE settle --continue)" "${S1:-no session}"
ok "resume starts no second session" \
    "$(jq --arg cwd "$SW" '[.[] | select(.cwd == $cwd and .kind == "background")] | length' "$CLAUDE_STUB_DIR/roster.json")" 1

before=$(cat "$LOGF")
refusal=$(TEST_POLICY=SCHED_IDLE settle 2>&1); rc=$?
ok "idle-class fresh start refuses without stopping or replacing the running session" \
    "$rc|$refusal|$(running_in "$SW")|$(cat "$LOGF")" \
    "1|lab: starting a Claude daemon here would make it idle-class. Rerun the whole command as IDLE_RUN=0 <command>.|$S1|$before"

S2=$(settle)
ok "a fresh start stops the running session" "$(row "$S1" .state)" stopped
ok "and starts its own" "$(running_in "$SW")" "${S2:-no session}"

# Only a background session whose cwd is exactly the worktree belongs to the lab:
# --cwd alone would match a prefix, and a pane's own Claude is listed too.
plant '{"id":"0000beef","sessionId":"0000beef-x","cwd":"'"$SO"'","kind":"background","pid":1,"startedAt":900}'
plant '{"id":"0000cafe","sessionId":"0000cafe-x","cwd":"'"$SW"'","kind":"interactive","pid":1,"startedAt":901}'
ok "stop leaves the lab nothing running" "$(stop_all && echo "left: $(running_in "$SW")")" "left: "
ok "stop leaves a prefix-sharing lab running" "$(running_in "$SO")" "0000beef"
ok "stop leaves the lab's interactive Claude alone" "$(row 0000cafe .pid)" 1

# No transcript anywhere: --continue would crash-loop the session, so none.
S3=$(settle --continue)
ok "resume with no conversation starts clean" "$(tail -1 "$LOGF")" "x|--effort medium"
ok "resume takes a background session of its own" "$(row "$S3" .kind)" background
stop_all

# A stopped session whose transcript survives is reopened under its own id,
# before any view attaches to it.
mkdir -p "$SP" && touch "$SP/$(row "$S3" .sessionId).jsonl"
ok "resume reopens the stopped session" "$(settle --continue)" "${S3:-no session}"
ok "the reopen respawns it" "$(tail -1 "$LOGF")" "respawn|$S3"
stop_all

# A transcript without its session (a claim moved the lab) is continued as a
# copy, at the effort it last ran at.
rm "$SP/$(row "$S3" .sessionId).jsonl"
touch "$SP/moved.jsonl"
printf 'high\n' > "$SP/.effort"
S4=$(settle --continue)
ok "resume copies a conversation with no session" "$(tail -1 "$LOGF")" "x|--effort high --continue"
ok "the copy runs under a new id" "$([ -n "$S4" ] && [ "$S4" != "$S3" ] && echo new)" new

ok "a failing claude agents fails the settle" "$(CLAUDE_STUB_AGENTS_FAIL=1 settle 2>&1 >/dev/null || echo "exit $?")" \
    "$(printf '%s\n' "lab: cannot list Claude sessions" "exit 1")"
N0=$(launches)
ok "a session that never appears fails the settle" "$(CLAUDE_STUB_BG_DIES=1 settle 2>&1 >/dev/null || echo "exit $?")" \
    "$(printf '%s\n' "lab: no Claude session for $SW 1s after starting it" "exit 1")"
ok "after launching it once" "$(launches)" "$((N0 + 1))"

S5=$(settle)
ok "a session that will not stop fails the stop" \
    "$(CLAUDE_STUB_STOP_IGNORED=1 stop_all 2>&1 || echo "exit $?")" \
    "$(printf '%s\n' "lab: Claude session ${S5:-none} of $SW is still running" "exit 1")"

# Inside: the stop would take this process down with the session. A setsid
# child of the session's shell escapes it. The subshell stands in for the
# session, the first bash for the shell it runs a command in. IN_WT is the lab
# asked about.
inside() {
    (
        jq --arg id "$S5" --argjson pid "$BASHPID" 'map(if .id == $id then .pid = $pid else . end)' \
            "$CLAUDE_STUB_DIR/roster.json" > "$TMP/r.json" && mv "$TMP/r.json" "$CLAUDE_STUB_DIR/roster.json"
        bash -c '"$@"; true' _ "$@" bash -c 'source "$1"; lab_session_inside "$2"; echo $?' _ \
            "$SCRIPT_DIR/../scripts/lab-lib.sh" "${IN_WT:-$SW}"
        true    # or bash would exec the line above and stand in for the session
    )
}
ok "a shell under the lab's session is inside it" "$(inside env)" 0
ok "a setsid shell under it is not" "$(inside setsid)" 1
ok "another lab's session is not this one" "$(IN_WT=$SO inside env)" 1

# A pane-launched Claude gets the lab's .envrc from the pane's shell; a
# background session, through --settings. Its unsets have nothing to
# clear in a fresh env, and it cannot relabel the lab.
DW="$TMP/direnv-lab"
mkdir -p "$DW" && touch "$DW/.envrc"
printf '#!/usr/bin/env bash\necho %s\n' "'{\"FOO\":\"bar\",\"GONE\":null,\"CLAUDE_LABEL\":\"other\"}'" > "$TMP/bin/direnv"
chmod +x "$TMP/bin/direnv"
ok "the lab's .envrc reaches the session" "$(cd "$DW" && LAB_SESSION_BLANK_ENV= lab_session_settings x)" \
    '{"env":{"FOO":"bar","CLAUDE_LABEL":"x"}}'
ok "no .envrc, nothing from direnv" "$(cd "$SW" && LAB_SESSION_BLANK_ENV= lab_session_settings x)" \
    '{"env":{"CLAUDE_LABEL":"x"}}'

report
