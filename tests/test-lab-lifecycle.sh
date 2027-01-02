#!/usr/bin/env bash
# End-to-end test of the lab lifecycle: create anonymous, claim it to a task,
# drop it. Host runs for real. Docker and coder run against stubs, for a lost
# container, a backend that does not answer and a claim that fails partway.
#
# Self-contained: a throwaway project with its own origin, a throwaway tasks repo,
# a stub provisioner, stub docker and coder, and a tmux socket dir of its own.
# Touches ~/.claude/projects only under paths derived from the temp dir, and
# removes them.
#
# Usage: test-lab-lifecycle.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the end-to-end lab lifecycle test (create, claim, drop)."
    echo "Usage: test-lab-lifecycle.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

# The working tree, not whatever the installer last linked: the scripts call each
# other by bare name, so they have to be found through PATH either way.
export PATH="$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"

TMP=$(mktemp -d)
CLEAN_PROJ_DIRS=()
cleanup() {
    if [ -n "${popup_socket:-}" ]; then
        tmux -S "$popup_socket" kill-server >/dev/null 2>&1 || true
    fi
    tmux kill-server >/dev/null 2>&1 || true
    rm -rf "$TMP"
    [ "${#CLEAN_PROJ_DIRS[@]}" -gt 0 ] && rm -rf "${CLEAN_PROJ_DIRS[@]}"
}
trap cleanup EXIT

q() { git "$@" >/dev/null 2>&1; }

# The user's real tmux server is not a test fixture. lab-claim.sh's last step
# walks every pane on whatever server answers and respawns any whose @lab is the
# name being claimed, unless @lab_checkout names another checkout — and the names
# here, hlab-tmp1 and friends, are exactly the ones lab-new.sh hands out for real.
# Use a scratch socket directory.
export TMUX_TMPDIR="$TMP/tmux" XDG_STATE_HOME="$TMP/state"
mkdir -p "$TMUX_TMPDIR"
unset TMUX TMUX_PANE LAB_PROJECT_OVERRIDE

# Docker and coder are stubbed so the run is hermetic: coder list is a network
# round trip that can hang with no timeout. uv too:
# lab creation installs a repo's git hooks through it, and the log is how the
# undeclared-repo section below tells whether it tried.
#
# The stub provisioner makes a file per container or workspace.
# CODER_LIST overrides the workspace listing for fixtures with build status.
mkdir -p "$TMP/bin" "$TMP/containers" "$TMP/workspaces" "$TMP/docker-clients" "$TMP/docker-home"
for stub in docker coder uv; do
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "%s" "$*" >> "%s/stub.log"\n' \
        "$stub" "$TMP" > "$TMP/bin/$stub"
    chmod +x "$TMP/bin/$stub"
done
echo 'exit 1' >> "$TMP/bin/uv"
cat >> "$TMP/bin/docker" <<'STUB'
cd "$(dirname "$0")/../containers" || exit 1
[ -z "${DOCKER_DOWN:-}" ] || exit 1
case "$1 $2" in
    "ps -a") ls ;;
    "container inspect") [ -z "${DOCKER_INSPECT_FAIL:-}" ] && [ -e "$3" ] ;;
    "rm -f")
        for client in ../docker-clients/"$3".*; do
            [ -f "$client" ] || continue
            read -r pid pane < "$client"
            kill -KILL "$pid" 2>/dev/null
            for _ in {1..100}; do
                [ "$(tmux display-message -p -t "$pane" '#{pane_dead}' 2>/dev/null)" = 0 ] || break
                sleep 0.02
            done
            rm "$client"
        done
        rm "$3" 2>/dev/null ;;
    "exec -it")
        shift 2
        while [ "$1" = -e ]; do
            case "$2" in LAB_PANE_ID=*) pane=${2#*=} ;; esac
            shift 2
        done
        [ -f "$3" ] && [ -n "${pane:-}" ] || exit 1
        printf '%s %s\n' "$$" "$pane" > "../docker-clients/$3.${pane#%}"
        cd "$2" && exec bash --noprofile --norc -i ;;
    "exec -i")
        shift 2
        while [ "$1" = -e ]; do shift 2; done
        [ "$1" = -w ] && [ -f "$3" ] || exit 1
        backend_home="$PWD/../docker-home"
        cd "$2" && shift 3 && exec env -u CLAUDE_CONFIG_DIR HOME="$backend_home" "$@" ;;
    start\ *) [ -f "$2" ] ;;
    *) exit 1 ;;
esac
STUB
cat >> "$TMP/bin/coder" <<'STUB'
cd "$(dirname "$0")/../workspaces" || exit 1
shopt -s nullglob
workspaces=(*)
case "$1" in
    list)
        if [ -n "${CODER_LIST:-}" ]; then
            printf '%s\n' "$CODER_LIST"
        else
            jq -cn '$ARGS.positional | map({name: .})' --args -- "${workspaces[@]}"
        fi
        [ -z "${CODER_LIST_FAIL:-}" ]
        ;;
    delete)
        for workspace in "${workspaces[@]}"; do
            [[ "${workspace,,}" != "${2,,}" ]] || { rm -- "$workspace"; exit "$?"; }
        done
        [ -n "${CODER_LIST:-}" ]
        ;;
    rename)
        mv -- "$2" "$3" || exit 1
        # The workspace's ssh clients end with its old name.
        [ -z "${CODER_CLIENT:-}" ] || {
            touch ../coder-renamed
            until [ "$(tmux display-message -pt "$CODER_CLIENT" '#{pane_dead}')" != 0 ]; do sleep 0.02; done
        } ;;
    ssh) [ -f ../coder-renamed ] && exec sleep 300 ;;
    *) exit 1 ;;
esac
STUB
export PATH="$TMP/bin:$PATH"

# Claude as well: a host lab's claim and drop stop its session, and the real one
# would be asked about the real daemon. A session is started by hand where a
# view would attach one.
mkdir -p "$TMP/claude"
stub_chrt "$TMP/bin"
ln -s "$SCRIPT_DIR/claude-stub.sh" "$TMP/bin/claude"
export CLAUDE_STUB_DIR="$TMP/claude" LAB_SESSION_WAIT=1
start_session() { (cd "$TMP/Widget-$1" && claude --bg --name "$1" >/dev/null); }
# The newest session's state: lab names are reused once claimed or dropped.
session_state() {
    jq -r --arg cwd "$TMP/Widget-$1" '[.[] | select(.cwd == $cwd)] | max_by(.startedAt) | .state // ""' \
        "$CLAUDE_STUB_DIR/roster.json"
}
# worker.sh <worktree> <out> <cmd...> — run cmd as if typed with ! in the lab's
# own Claude: this process takes the place of the session's, and cmd runs in a
# shell below it. Run under setsid with WORKER_KILLABLE=true, the stub's stop
# kills its process group the way the real stop kills the session's.
cat > "$TMP/worker.sh" <<'WORKER'
#!/usr/bin/env bash
wt=$1 out=$2
shift 2
jq --arg cwd "$wt" --argjson pid $$ --argjson kill "${WORKER_KILLABLE:-false}" \
    'map(if .cwd == $cwd and .pid != null then .pid = $pid | .stub_kill = $kill else . end)' \
    "$CLAUDE_STUB_DIR/roster.json" > "$CLAUDE_STUB_DIR/worker.json" \
    && mv "$CLAUDE_STUB_DIR/worker.json" "$CLAUDE_STUB_DIR/roster.json"
bash -c '"$@"; exit $?' _ "$@" > "$out" 2>&1
rc=$?
sleep "${WORKER_LINGER:-0}"
exit $rc
WORKER
chmod +x "$TMP/worker.sh"
wait_for() {
    local i
    for i in $(seq 1 100); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}

# A throwaway project with an origin to detach from.
git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/Widget" 2>/dev/null
q -C "$TMP/Widget" config user.email t@t
q -C "$TMP/Widget" config user.name T
echo hi > "$TMP/Widget/README.md"
q -C "$TMP/Widget" add -A
q -C "$TMP/Widget" commit -m init
q -C "$TMP/Widget" branch -M main
q -C "$TMP/Widget" push -u origin main

# A throwaway tasks repo with an origin, shaped like the real one.
git init -q --bare "$TMP/tasks-origin.git"
git clone -q "$TMP/tasks-origin.git" "$TMP/tasks" 2>/dev/null
q -C "$TMP/tasks" config user.email t@t
q -C "$TMP/tasks" config user.name T
mkdir -p "$TMP/tasks/widget"/{todo,planning,planned,active,done,canceled}
TASK="$TMP/tasks/widget/active/N238-make-the-build-faster.md"
# A Worker: line, which some task files carry: inert body text.
printf '# Make the build faster\nWorker: main\n\nbody\n' > "$TASK"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m init
q -C "$TMP/tasks" branch -M main
q -C "$TMP/tasks" push -u origin main

cat > "$TMP/lab.conf" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/Widget
LAB_WIDGET_CONTAINER_PREFIX=widget-
LAB_WIDGET_PROVISIONER=$TMP/provision.sh
LAB_WIDGET_BACKEND=host
CONF
cat > "$TMP/provision.sh" <<'PROV'
#!/usr/bin/env bash
cd "$(dirname "$0")" || exit 1
printf '%s %s %s\n' "$1" "$2" "$3" >> provision.log
if [ -n "${PROVISION_HOLD:-}" ]; then
    sleep 60 </dev/null >/dev/null 2>&1 &
    echo "$!" > provision-child
    for _ in {1..200}; do
        [ ! -e provision-release ] || break
        sleep 0.1
    done
    [ -e provision-release ] || exit 1
fi
[ "$1" != docker ] || touch "containers/widget-$2"
if [ "$1" = coder ]; then
    workspace_name="${PROVISION_PREFIX:-widget-}$2"
    for workspace in workspaces/*; do
        [[ "${workspace,,}" != "workspaces/${workspace_name,,}" ]] || exit 1
    done
    (set -o noclobber; : > "workspaces/$workspace_name") || exit 1
fi
[ -z "${PROVISION_FAIL:-}" ] || exit 1
PROV
chmod +x "$TMP/provision.sh"

export LAB_CONF="$TMP/lab.conf"
export LAB_TASKS_ROOT="$TMP/tasks" TASKS_ROOT="$TMP/tasks"
export XDG_RUNTIME_DIR="$TMP/runtime"
mkdir -p "$XDG_RUNTIME_DIR"
cd "$TMP/Widget"

# --- create ------------------------------------------------------------------
N=$(lab-new.sh host 2>/dev/null)
# Only the name reaches stdout; lab-start.sh and the claim read it back.
ok "new prints the name alone" "$N" hlab-tmp1
ok "new creates the worktree" "$([ -d "$TMP/Widget-$N" ] && echo y)" y
# Detached at origin/<base>: no script invents a branch name.
ok "new detaches" "$(git -C "$TMP/Widget-$N" symbolic-ref -q HEAD || echo detached)" detached
ok "new lands on origin/main" "$(git -C "$TMP/Widget-$N" rev-parse HEAD)" \
    "$(git -C "$TMP/Widget" rev-parse origin/main)"
ok "new calls the provisioner" "$(cat "$TMP/provision.log")" "host $N $TMP/Widget-$N"

N2=$(lab-new.sh host 2>/dev/null)
ok "new takes the lowest free index" "$N2" hlab-tmp2

CODER_TAKEN='[{"name":"widget-clab-tmp1"},{"name":"widget-clab-tmp2"}]'
: > "$TMP/stub.log"
N_CODER=$(CODER_LIST="$CODER_TAKEN" lab-new.sh coder 2>/dev/null)
ok "new skips occupied Coder workspace indexes" \
    "$N_CODER|$(tail -1 "$TMP/provision.log")" "clab-tmp3|coder clab-tmp3 $TMP/Widget-clab-tmp3"
ok "new asks once across occupied Coder workspace indexes" "$(grep -c '^coder list ' "$TMP/stub.log")" 1
rm "$TMP/workspaces/widget-clab-tmp3"

# --- claim -------------------------------------------------------------------
PINS="$XDG_STATE_HOME/lab-pins/widget"
mkdir -p "$PINS"
touch "$PINS/$N" "$PINS/$N2"
enc() { printf '%s' "$1" | sed 's/[^a-zA-Z0-9]/-/g'; }
PROJ_OLD="$HOME/.claude/projects/$(enc "$TMP/Widget-$N")"
CLEAN_PROJ_DIRS+=("$PROJ_OLD")
mkdir -p "$PROJ_OLD"
echo session > "$PROJ_OLD/x.jsonl"

# The claim stops the lab's session before the worktree moves out from under it.
# One that will not stop holds the whole claim.
start_session "$N"
fails env CLAUDE_STUB_STOP_IGNORED=1 lab-claim.sh "$N" 238
ok "a session that will not stop holds the claim" "$([ -d "$TMP/Widget-$N" ] && echo y)" y
# Typed in the lab's own Claude, the rename would die with the session it stops.
fails "$TMP/worker.sh" "$TMP/Widget-$N" /dev/null lab-rename.sh "$N" 238
ok "a rename inside the lab's session moves and stops nothing" \
    "$([ -d "$TMP/Widget-$N" ] && echo kept) $(session_state "$N")" "kept working"

TASKS_STATE=$(git -C "$TMP/tasks" rev-parse HEAD)
NEW=$(lab-claim.sh "$N" 238 2>/dev/null)
PROJ_NEW="$HOME/.claude/projects/$(enc "$TMP/Widget-$NEW")"
CLEAN_PROJ_DIRS+=("$PROJ_NEW")

# The slug truncates so <prefix><name> fits Coder's cap, on every backend.
ok "claim renames to id and slug" "$NEW" hlab-238-make-the-build-f
ok "claimed name fits the cap" "$((${#NEW} + 7))" 32
ok "claim moves the worktree" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" y
ok "claim leaves no old worktree" "$([ -d "$TMP/Widget-$N" ] && echo y)" ""
ok "claim moves its pin" "$([ -f "$PINS/$NEW" ] && [ ! -e "$PINS/$N" ] && echo moved)" moved
# Without this the conversation the claim exists to preserve is stranded.
ok "claim carries the claude session dir" "$([ -f "$PROJ_NEW/x.jsonl" ] && echo y)" y
# A moved session cannot continue under its own id; the next attach copies it.
ok "claim stops the lab's session, and starts none at the new path" \
    "$(session_state "$N")|$(session_state "$NEW")" "stopped|"
# The lab's name is all that ties it to the task: the queue, the Worker: line
# included, is not touched.
ok "claim leaves the tasks repo alone" \
    "$(git -C "$TMP/tasks" status --porcelain; git -C "$TMP/tasks" rev-parse HEAD)" "$TASKS_STATE"

# Inside the lab, every identity question agrees.
ok "project inside the lab" "$(cd "$TMP/Widget-$NEW" && find-project.sh)" widget
ok "lab-current inside the lab" "$(cd "$TMP/Widget-$NEW" && lab-current.sh)" "$NEW"

ok "list is derived from the filesystem" "$(lab-list.sh | tr '\n' ' ')" "$NEW $N2 "

# A second claim of the same task on the same backend would need a suffix, and
# then the id would no longer identify the lab.
fails lab-claim.sh "$N2" 238
fails lab-claim.sh "$NEW" 238
# Same rule, one rename later. Grooming and implementation are separate claims,
# and a task groomed into a different title between them derives a different
# name now — which the whole-name checks above would wave through, leaving two
# labs for one id and the implementation beside the plan instead of on top of it.
mv "$TASK" "$TMP/tasks/widget/active/N238-make-the-build-quicker.md"
TASK="$TMP/tasks/widget/active/N238-make-the-build-quicker.md"
fails lab-claim.sh "$N2" 238
ok "the renamed task grew no second lab" "$(lab-list.sh | tr '\n' ' ')" "$NEW $N2 "

# --- putting a renamed task in front of you ----------------------------------
# What the refusal above is the backstop for: lab-start.sh has to reuse the lab
# the id already names, under the name it was claimed with. Re-slugging it would
# destroy and recreate the backend under whatever is attached to it, and the
# stale slug costs nothing — the id is what identifies a lab.
#
# lab-attach.sh is the one step here that needs a tmux server, which this suite
# deliberately starts none of, so it is stubbed to report the lab it was handed.
cat > "$TMP/bin/lab-attach.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$TMP_ATTACH_LOG"
STUB
chmod +x "$TMP/bin/lab-attach.sh"
export TMP_ATTACH_LOG="$TMP/attach.log"
# No server answers on this socket dir, so the caller pane cannot come from
# JUST_CALLER and the backend cannot come from the pane — both fall back, which
# is the path a launchpad takes anyway.
TMUX_PANE=%9 lab-start.sh 238 '/implement-task 238' >/dev/null 2>&1
ok "start reuses the lab the id names" "$(cat "$TMP/attach.log")" \
    "--pane %9 $NEW /implement-task 238"
ok "start minted no second lab" "$(lab-list.sh | tr '\n' ' ')" "$NEW $N2 "
TMUX_PANE=%9 lab-start.sh 238 '/plan-task 238' '' --model fable >/dev/null 2>&1
ok "start hands claude args to the attach, ahead of the prompt" "$(cat "$TMP/attach.log")" \
    "--pane %9 $NEW --model fable /plan-task 238"
rm "$TMP/bin/lab-attach.sh"


# --- drop guards -------------------------------------------------------------
# --check is the dry run the picker resolves each lab through: the same verdict a
# real drop would reach, its reason on stdout, but destroying nothing.
fails lab-drop.sh "$NEW"                      # attached task is in active/
fails lab-drop.sh --check "$NEW"
ok "check reports the active task" "$(lab-drop.sh --check "$NEW" 2>/dev/null)" \
    "is attached to a task in active/"
ok "destroy checks an active task without a caller pane" \
    "$(lab-destroy.sh --check "$NEW" 2>/dev/null)" "is attached to a task in active/"
echo dirt > "$TMP/Widget-$N2/dirt"
fails lab-drop.sh "$N2"                       # dirty worktree
ok "check reports a dirty worktree" "$(lab-drop.sh --check "$N2" 2>/dev/null)" \
    "has uncommitted changes"
ok "drop refusal speaks as lab-drop" "$(lab-drop.sh "$N2" 2>&1 >/dev/null)" \
    "lab-drop: $N2 has uncommitted changes — use --force to drop anyway"
ok "refusing a drop keeps the pin" "$([ -f "$PINS/$N2" ] && echo kept)" kept
rm "$TMP/Widget-$N2/dirt"
q -C "$TMP/Widget-$N2" config user.email t@t
q -C "$TMP/Widget-$N2" config user.name T
echo more >> "$TMP/Widget-$N2/README.md"
q -C "$TMP/Widget-$N2" commit -am local
fails lab-drop.sh "$N2"                       # HEAD no remote ref can reach
ok "check reports an unreachable HEAD" "$(lab-drop.sh --check "$N2" 2>/dev/null)" \
    "has commits no remote ref can reach"
# --force overrides every guard, an unreachable HEAD included.
lab-drop.sh --force "$N2" >/dev/null
ok "force drops past the guards" "$([ -d "$TMP/Widget-$N2" ] && echo y)" ""

# --finished wants the task done or canceled, so what a plain drop lets through
# (no task, a todo or groomed one, a deleted one) is refused.
N3=$(lab-new.sh host 2>/dev/null)
ok "reusing a claimed tmp name starts unpinned" "$N3|$([ -e "$PINS/$N3" ] && echo pinned)" "$N|"
REUSED=$(lab-new.sh host 2>/dev/null)
ok "reusing a dropped tmp name starts unpinned" "$REUSED|$([ -e "$PINS/$REUSED" ] && echo pinned)" "$N2|"
lab-destroy.sh --force "$REUSED" >/dev/null
ok "a plain check passes an anonymous lab" "$(lab-drop.sh --check "$N3" >/dev/null 2>&1 && echo ok)" ok
ok "finished refuses an anonymous lab" "$(lab-drop.sh --finished "$N3" 2>&1 >/dev/null)" \
    "lab-drop: $N3 has no task"
lab-drop.sh "$N3" >/dev/null
ok "finished refuses an active task" "$(lab-drop.sh --finished "$NEW" 2>&1 >/dev/null)" \
    "lab-drop: $NEW is attached to a task in active/"
mv "$TASK" "$TMP/tasks/widget/planned/"
ok "a plain check passes a groomed task" "$(lab-drop.sh --check "$NEW" >/dev/null 2>&1 && echo ok)" ok
ok "finished refuses a groomed task" "$(lab-drop.sh --finished "$NEW" 2>&1 >/dev/null)" \
    "lab-drop: $NEW is attached to a task in planned/"
mkdir -p "$TMP/tasks/widget/todo"
mv "$TMP/tasks/widget/planned/${TASK##*/}" "$TMP/tasks/widget/todo/"
ok "a plain check passes a todo task" "$(lab-drop.sh --check "$NEW" >/dev/null 2>&1 && echo ok)" ok
ok "finished refuses a todo task" "$(lab-drop.sh --finished "$NEW" 2>&1 >/dev/null)" \
    "lab-drop: $NEW is attached to a task in todo/"
mv "$TMP/tasks/widget/todo/${TASK##*/}" "$TMP/elsewhere.md"
ok "finished refuses a deleted task" "$(lab-drop.sh --finished "$NEW" 2>&1 >/dev/null)" \
    "lab-drop: $NEW is attached to task 238, which cannot be found"
mv "$TMP/elsewhere.md" "$TASK"
fails lab-drop.sh --finished --force "$NEW"
ok "finished refusals drop nothing" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" y

mv "$TASK" "$TMP/tasks/widget/done/"
echo dirt > "$TMP/Widget-$NEW/dirt"
ok "finished keeps the work guards" "$(lab-drop.sh --finished "$NEW" 2>&1 >/dev/null)" \
    "lab-drop: $NEW has uncommitted changes"
rm "$TMP/Widget-$NEW/dirt"
ok "finished check passes a done task" "$(lab-drop.sh --finished --check "$NEW" >/dev/null 2>&1 && echo ok)" ok
start_session "$NEW"
# The picker only ever offers a lab whose check has passed, and the check leaves
# it standing for the real drop that follows.
ok "check passes a droppable lab" "$(lab-drop.sh --check "$NEW" >/dev/null 2>&1 && echo ok)" ok
ok "check drops nothing" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" y
ok "checking a drop keeps the pin" "$([ -f "$PINS/$NEW" ] && echo kept)" kept
AFTER_CHECK=$(session_state "$NEW")
# No worktree goes away under a live session, --force or not.
ok "a teardown failure is not a guard refusal" \
    "$(CLAUDE_STUB_STOP_IGNORED=1 lab-drop.sh "$NEW" >/dev/null 2>&1; echo "$?")" 4
ok "a session that will not stop holds the drop" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" y
ok "a failed drop keeps the pin" "$([ -f "$PINS/$NEW" ] && echo kept)" kept
fails "$TMP/worker.sh" "$TMP/Widget-$NEW" /dev/null lab-destroy.sh --force "$NEW"
ok "a destroy inside the lab's session drops nothing" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" y
lab-drop.sh "$NEW" >/dev/null
ok "drop allows a finished task" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" ""
ok "only the real drop stops the lab's session" "$AFTER_CHECK -> $(session_state "$NEW")" "working -> stopped"
ok "the real drop removes the claimed lab's pin" "$([ -e "$PINS/$NEW" ] && echo pinned)" ""
# Conversation history is small text and is wanted after the lab is gone.
ok "drop keeps the claude session dir" "$([ -d "$PROJ_NEW" ] && echo y)" y

# A canceled task is finished with, the same as done: the lab has nothing left.
printf '# Abandoned\n\nbody\n' > "$TMP/tasks/widget/active/N241-abandoned.md"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m add-241
q -C "$TMP/tasks" push
# Refusals come before anything is created.
fails lab-start.sh 241 '/plan-task 241'      # no caller pane
fails lab-for-task.sh 777                     # no such task
ok "refused starts create nothing" "$(lab-list.sh)" ""
# A backend that cannot be reached may well hold the task's lab.
PROVISIONED=$(cat "$TMP/provision.log")
for b in docker coder; do
    : > "$TMP/stub.log"
    ERR=$(DOCKER_DOWN=1 CODER_LIST_FAIL=1 lab-for-task.sh 241 "$b" 2>&1 >/dev/null); RC=$?
    ok "for-task stops when $b cannot be reached" "$RC|$ERR" "1|lab: $b could not be reached"
done
# Nothing here reads the list after lab_task_lab, so loading it first only adds a
# second call when Coder is down.
ok "for-task asks an unreachable Coder once" "$(grep -c '^coder list ' "$TMP/stub.log")" 1
ok "and creates nothing" "$(lab-list.sh)|$(cat "$TMP/provision.log")" "|$PROVISIONED"
ERR=$(CODER_LIST_FAIL=1 lab-rename.sh clab-tmp1 241 2>&1 >/dev/null); RC=$?
ok "nor does a claim skip its duplicate check" "$RC|$ERR" "1|lab: coder could not be reached"
: > "$TMP/stub.log"
ERR=$(CODER_LIST='[{"name":"widget-clab-tmp1"},{"name":"widget-clab-241-abandoned"}]' \
    lab-rename.sh clab-tmp1 241 2>&1 >/dev/null); RC=$?
ok "a Coder claim refuses a taken name, on one listing" \
    "$RC|$ERR|$(grep -c '^coder list ' "$TMP/stub.log")" \
    "1|lab-rename: workspace widget-clab-241-abandoned already exists|1"
: > "$TMP/stub.log"
OUT=$(CODER_LIST='[{"name":"widget-clab-241-abandoned"}]' lab-for-task.sh 241 coder 2>/dev/null)
ok "for-task finds a Coder lab on one listing" \
    "$OUT|$(grep -c '^coder list ' "$TMP/stub.log")" "clab-241-abandoned|1"
NEWC=$(lab-for-task.sh N241-abandoned 2>/dev/null)
ok "for-task claims a new lab without a caller pane" \
    "$NEWC|$(lab-list.sh)" "hlab-241-abandoned|hlab-241-abandoned"
ok "for-task reuses the lab without a caller pane" \
    "$(lab-for-task.sh 241 2>/dev/null)|$(lab-list.sh)" "$NEWC|hlab-241-abandoned"
mv "$TMP/tasks/widget/active/"?241-*.md "$TMP/tasks/widget/canceled/"
ok "finished drops a canceled task without a caller pane" \
    "$(lab-destroy.sh --finished "$NEWC" 2>/dev/null)|$(lab-list.sh)" "dropped hlab-241-abandoned|"

# --- starting a task with no view --------------------------------------------
# --detach starts the session a view would attach to, and leaves it unshown for a
# later attach. Nothing takes a pane over, so no caller pane is needed.
printf '# Unattended\n\nbody\n' > "$TMP/tasks/widget/todo/N250-unattended.md"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m add-250
q -C "$TMP/tasks" push
cat > "$TMP/bin/lab-attach.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$TMP_ATTACH_LOG"
STUB
chmod +x "$TMP/bin/lab-attach.sh"
rm -f "$TMP_ATTACH_LOG"
ok "detach starts a new lab without a caller pane" \
    "$(lab-start.sh --detach 250 '/yolo-task 250' '' --effort high 2>/dev/null)" "started hlab-250-unattended"
ok "detach attaches no view" "$([ -e "$TMP_ATTACH_LOG" ] && echo attached)" ""
ok "detach runs the prompt in the lab's session" \
    "$(session_state hlab-250-unattended)|$(tail -1 "$CLAUDE_STUB_DIR/claude.log")" \
    "working|hlab-250|--effort high /yolo-task 250"
rm "$TMP/bin/lab-attach.sh"
lab-destroy.sh --force hlab-250-unattended >/dev/null 2>&1

# --- dropping the lab a -bg recipe was launched from --------------------------
# A finished lab is where the next tasks get launched, and it can be dropped
# while the recipe is still working through them. The stand-in drops it after the
# first task.
if command -v just >/dev/null; then
    for id in 251 252; do printf '# Batch\n\nbody\n' > "$TMP/tasks/widget/todo/N$id-batch.md"; done
    q -C "$TMP/tasks" add -A
    q -C "$TMP/tasks" commit -m add-batch
    q -C "$TMP/tasks" push
    for recipe in plan-task-bg implement-task-bg yolo-task-bg; do
        FROM=$(lab-new.sh host 2>/dev/null)
        cat > "$TMP/bin/lab-start.sh" <<STUB
#!/usr/bin/env bash
"$SCRIPT_DIR/../tmux/lab-start.sh" "\$@"
rc=\$?
cd "$TMP/Widget" && lab-destroy.sh --force "$FROM" >/dev/null 2>&1
exit "\$rc"
STUB
        chmod +x "$TMP/bin/lab-start.sh"
        OUT=$(just --justfile "$SCRIPT_DIR/../just/justfile" --working-directory "$TMP/Widget-$FROM" \
            "$recipe" '251 252' host 2>/dev/null)
        ok "$recipe starts every task after its launching lab is dropped" \
            "$?|$OUT|$([ -d "$TMP/Widget-$FROM" ] && echo kept)" \
            $'0|started hlab-251-batch\nstarted hlab-252-batch|'
        rm "$TMP/bin/lab-start.sh"
        for id in 251 252; do lab-destroy.sh --force "hlab-$id-batch" >/dev/null 2>&1; done
    done
else
    echo "just not installed — skipping the -bg recipes"
fi

ok "nothing left to list" "$(lab-list.sh)" ""

# --- claiming from outside the checkout --------------------------------------
# The lab is identified by its worktree, not by where the claim was invoked, so
# every project-keyed step has to be pinned the same way.
TASK239="$TMP/tasks/widget/active/N239-tidy-the-logs.md"
printf '# Tidy the logs\n\nbody\n' > "$TASK239"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m add-239
q -C "$TMP/tasks" push
N3=$(lab-new.sh host 2>/dev/null)
OUT=$(cd "$TMP" && lab-claim.sh "$N3" 239 2>/dev/null)
ok "claim works from outside the checkout" "$OUT" hlab-239-tidy-the-logs

mv "$TASK239" "$TMP/tasks/widget/done/"
lab-drop.sh "$OUT" >/dev/null

# --- typed in the lab's own Claude --------------------------------------------
# A claim or drop typed with ! there stops the session it runs in, so the view
# verb hands itself to a setsid copy that the stop cannot reach, and says so.
TASK242="$TMP/tasks/widget/active/N242-mind-the-gap.md"
printf '# Mind the gap\n\nbody\n' > "$TASK242"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m add-242
q -C "$TMP/tasks" push
L=$(lab-new.sh host 2>/dev/null)
start_session "$L"
refusal=$(TEST_POLICY=SCHED_IDLE lab-claim.sh "$L" 242 2>&1); rc=$?
ok "an idle-class claim refuses before it stops the session or moves the worktree" \
    "$rc|$(grep -c 'IDLE_RUN=0 <command>' <<<"$refusal")|$(session_state "$L")|$([ -d "$TMP/Widget-$L" ] && echo y)" "1|1|working|y"
WORKER_KILLABLE=true WORKER_LINGER=30 setsid "$TMP/worker.sh" "$TMP/Widget-$L" "$TMP/claim.out" \
    lab-claim.sh "$L" 242 </dev/null >/dev/null 2>&1 &
WPID=$!
wait_for test -d "$TMP/Widget-hlab-242-mind-the-gap"
# The copy runs on past the move; the next section must not race it.
wait_for bash -c '! pgrep -f "lab-(claim|rename)\.sh $1"' _ "$L"
ok "a claim in the lab's Claude says it went, and claims" \
    "$(cat "$TMP/claim.out")|$([ -d "$TMP/Widget-hlab-242-mind-the-gap" ] && echo y)" "claiming $L|y"
ok "and stops the session it was typed in" "$(session_state "$L")" stopped
gone_pid() { ! kill -0 "$1" 2>/dev/null; }
ok "taking down the shell it was typed in" "$(wait_for gone_pid "$WPID" && echo y)" y

L=hlab-242-mind-the-gap
mv "$TASK242" "$TMP/tasks/widget/done/"
start_session "$L"
WORKER_KILLABLE=true WORKER_LINGER=30 setsid "$TMP/worker.sh" "$TMP/Widget-$L" "$TMP/drop.out" \
    lab-drop.sh "$L" </dev/null >/dev/null 2>&1 &
WPID=$!
wait_for test ! -d "$TMP/Widget-$L"
wait_for bash -c '! pgrep -f "lab-(drop|destroy)\.sh( --force)? $1"' _ "$L"
ok "a drop in the lab's Claude says it went, and drops" \
    "$(cat "$TMP/drop.out")|$([ -d "$TMP/Widget-$L" ] && echo y)" "dropping $L|"
ok "and stops the session it was typed in" "$(session_state "$L")" stopped
ok "taking down the shell it was typed in" "$(wait_for gone_pid "$WPID" && echo y)" y

# --- claiming a task that is still in todo/ ----------------------------------
# The claim may not move queue state: a task still in todo/ stays there, for the
# slash command to claim from inside the lab.
TASK240="$TMP/tasks/widget/todo/N240-read-the-manual.md"
printf '# Read the manual\n\nbody\n' > "$TASK240"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m add-240
q -C "$TMP/tasks" push
HEAD_BEFORE=$(git -C "$TMP/tasks" rev-parse HEAD)
N4=$(lab-new.sh host 2>/dev/null)
OUT4=$(lab-rename.sh "$N4" 240 2>/dev/null)
ok "rename claims a task in todo/ without a caller pane" \
    "$OUT4|$(lab-list.sh)" "hlab-240-read-the-manual|hlab-240-read-the-manual"
ok "an unpinned tmp lab stays unpinned when claimed" "$([ -e "$PINS/$OUT4" ] && echo pinned)" ""
ok "claim leaves a todo/ task in todo/" "$([ -f "$TASK240" ] && echo y)" y
ok "and reaches no commit" "$(git -C "$TMP/tasks" rev-parse HEAD)" "$HEAD_BEFORE"

mv "$TASK240" "$TMP/tasks/widget/done/"
lab-drop.sh "$OUT4" >/dev/null

# --- provisioning that fails rolls the whole lab back ------------------------
# Bringing the backend up is the provisioner's first step and seeding it the
# last, so a failure usually leaves one standing. Left there it holds the name
# against every retry while being unusable itself — the free-index scan reads it
# as a lab that exists.
: > "$TMP/stub.log"
PROVISION_FAIL=1 lab-new.sh docker >/dev/null 2>&1
ok "a failed provision leaves no worktree" "$([ -d "$TMP/Widget-dlab-tmp1" ] && echo y)" ""
ok "a failed provision destroys the container" \
    "$(grep -c '^docker rm -f widget-dlab-tmp1$' "$TMP/stub.log")" 1

ok "and a later one can take the name" "$(lab-new.sh docker 2>/dev/null)" dlab-tmp1
lab-drop.sh --force dlab-tmp1 >/dev/null
ok "a docker drop takes the container and the worktree" \
    "$(ls "$TMP/containers")$([ -d "$TMP/Widget-dlab-tmp1" ] && echo y)" ""

: > "$TMP/stub.log"
OUT=$(PROVISION_FAIL=1 lab-new.sh coder 2>/dev/null); RC=$?
ok "a failed Coder provision deletes its workspace and frees the index" \
    "$RC|$OUT|$(grep -c '^coder delete widget-clab-tmp1 -y$' "$TMP/stub.log")|$(ls "$TMP/workspaces")|$(lab-new.sh coder 2>/dev/null)" \
    "1||1||clab-tmp1"
rm "$TMP/workspaces/widget-clab-tmp1"

# A provisioner that cannot run is found out before anything is created.
sed 's|^LAB_WIDGET_PROVISIONER=.*|LAB_WIDGET_PROVISIONER=|' "$TMP/lab.conf" > "$TMP/lab-noprov.conf"
sed "s|^LAB_WIDGET_PROVISIONER=.*|LAB_WIDGET_PROVISIONER=$TMP/lab.conf|" "$TMP/lab.conf" > "$TMP/lab-noexec.conf"
fails env LAB_CONF="$TMP/lab-noprov.conf" lab-new.sh docker
fails env LAB_CONF="$TMP/lab-noexec.conf" lab-new.sh docker
fails env LAB_CONF="$TMP/lab-noexec.conf" lab-new.sh host
ok "a missing or non-executable provisioner leaves no worktree" \
    "$(git -C "$TMP/Widget" worktree list | wc -l)" 1

# The rollback is for the worktree the call made. One already there under the
# name fails the call, and the work in it stays.
q -C "$TMP/Widget" worktree add --detach "$TMP/Widget-dlab-tmp7" origin/main
echo work > "$TMP/Widget-dlab-tmp7/work"
provision() { (source "$SCRIPT_DIR/../scripts/lab-lib.sh" && lab_project_paths widget && lab_provision "$@" || exit 1); }
: > "$TMP/provision.log"
PROVISION_FAIL=1 fails provision docker dlab-tmp7
ok "provisioning over an existing worktree leaves it alone" \
    "$(cat "$TMP/Widget-dlab-tmp7/work" 2>/dev/null)|$(cat "$TMP/provision.log")" "work|"
q -C "$TMP/Widget" worktree remove --force "$TMP/Widget-dlab-tmp7"

# --- provision under a name the backend says is free -------------------------
echo existing > "$TMP/workspaces/widget-clab-tmp1"
: > "$TMP/stub.log"
OUT=$(CODER_LIST_FAIL=1 PROVISION_FAIL=1 lab-new.sh coder 2>"$TMP/err"); RC=$?
ok "new refuses an unreachable Coder on one listing and keeps the workspace" \
    "$RC|$OUT|$(cat "$TMP/err")|$(cat "$TMP/provision.log")|$(grep -c '^coder list ' "$TMP/stub.log")|$(grep -c '^coder delete ' "$TMP/stub.log")|$(cat "$TMP/workspaces/widget-clab-tmp1" 2>/dev/null)" \
    "1||lab-new: coder could not be reached||1|0|existing"
rm -f "$TMP/workspaces/widget-clab-tmp1"

: > "$TMP/provision.log"
OUT=$(DOCKER_DOWN=1 lab-new.sh docker 2>"$TMP/err"); RC=$?
ok "new refuses an unreachable docker without creating a lab" \
    "$RC|$OUT|$(cat "$TMP/err")|$(cat "$TMP/provision.log")|$(git worktree list | wc -l)" \
    "1||lab-new: docker could not be reached||1"
q -C "$TMP/Widget" worktree remove --force "$TMP/Widget-dlab-tmp1"
rm -f "$TMP/containers/widget-dlab-tmp1"

# A refusal's reason is the only `lab:` line: a "provisioning failed" beside it
# would blame a provisioner that never ran.
for b in docker coder; do
    : > "$TMP/provision.log"
    : > "$TMP/stub.log"
    ERR=$(DOCKER_DOWN=1 CODER_LIST_FAIL=1 PROVISION_FAIL=1 provision "$b" "${b:0:1}lab-tmp7" 2>&1); RC=$?
    ok "provision refuses an unreachable $b without running or rolling back the provisioner" \
        "$RC|$(grep '^lab: ' <<<"$ERR")|$(cat "$TMP/provision.log")|$(grep -cE '^docker rm |^coder delete ' "$TMP/stub.log")|$(git worktree list | wc -l)" \
        "1|lab: $b could not be reached||0|1"
done

for workspace in widget-clab-tmp7 Widget-clab-tmp7; do
    echo existing > "$TMP/workspaces/$workspace"
    : > "$TMP/provision.log"
    : > "$TMP/stub.log"
    ERR=$(PROVISION_FAIL=1 provision coder clab-tmp7 2>&1); RC=$?
    ok "provision refuses the listed Coder workspace $workspace" \
        "$RC|$(grep '^lab: ' <<<"$ERR")|$(cat "$TMP/provision.log")|$(grep -c '^coder delete ' "$TMP/stub.log")|$(cat "$TMP/workspaces/$workspace" 2>/dev/null)" \
        "1|lab: coder already has widget-clab-tmp7 — not provisioning over it||0|existing"
    rm -f "$TMP/workspaces/$workspace"
done

echo existing > "$TMP/containers/widget-dlab-tmp7"
: > "$TMP/provision.log"
ERR=$(PROVISION_FAIL=1 provision docker dlab-tmp7 2>&1); RC=$?
ok "provision refuses a listed docker container and removes its new worktree" \
    "$RC|$(grep '^lab: ' <<<"$ERR")|$(cat "$TMP/provision.log")|$(cat "$TMP/containers/widget-dlab-tmp7" 2>/dev/null)|$(git worktree list | wc -l)" \
    "1|lab: docker already has widget-dlab-tmp7 — not provisioning over it||existing|1"
rm -f "$TMP/containers/widget-dlab-tmp7"

touch "$TMP/workspaces/"{Widget-clab-tmp1,widget-clab-tmp2-extra}
OUT=$(lab-new.sh coder 2>/dev/null)
ok "new skips mixed-case Coder names and compares the whole name" "$OUT" clab-tmp2
rm -f "$TMP/workspaces/"{Widget-clab-tmp1,widget-clab-tmp2-extra,"widget-$OUT"}

touch "$TMP/containers/"{widget-dlab-tmp1,Widget-dlab-tmp2,widget-dlab-tmp2-extra}
OUT=$(DOCKER_INSPECT_FAIL=1 lab-new.sh docker 2>/dev/null)
ok "new scans docker's listing for exact container names" "$OUT" dlab-tmp2
[ -z "$OUT" ] || lab-drop.sh --force "$OUT" >/dev/null 2>&1
rm -f "$TMP/containers/"{widget-dlab-tmp1,Widget-dlab-tmp2,widget-dlab-tmp2-extra}

# Report when the second caller has actually tried to take the lock.
mkdir "$TMP/lock-bin"
cat > "$TMP/lock-bin/flock" <<'STUB'
#!/usr/bin/env bash
"$REAL_FLOCK" -n "$@" && exit 0
[ -z "${LOCK_TRY_ONLY:-}" ] || exit 1
touch "$LOCK_WAITING"
exec "$REAL_FLOCK" "$@"
STUB
chmod +x "$TMP/lock-bin/flock"
second_started() { [ -e "$TMP/lock-waiting" ] || [ -s "$TMP/second.status" ]; }
with_lock_probe() {
    REAL_FLOCK=$(command -v flock) LOCK_WAITING="$TMP/lock-waiting" PATH="$TMP/lock-bin:$PATH" "$@"
}

: > "$TMP/stub.log"
: > "$TMP/provision.log"
(PROVISION_HOLD=1 lab-new.sh coder >"$TMP/first.out" 2>"$TMP/first.err"; echo "$?" >"$TMP/first.status") &
first_pid=$!
PAUSED=$(wait_for test -s "$TMP/provision-child" && echo y)
(with_lock_probe lab-new.sh coder >"$TMP/second.out" 2>"$TMP/second.err"; echo "$?" >"$TMP/second.status") &
second_pid=$!
QUEUED=$(wait_for second_started && [ -e "$TMP/lock-waiting" ] \
    && [ "$(grep -c '^coder list ' "$TMP/stub.log")" = 1 ] \
    && [ "$(wc -l < "$TMP/provision.log")" = 1 ] && echo y)

cat "$TMP/lab.conf" - > "$TMP/lab-lock.conf" <<CONF
LAB_ZETA_CHECKOUT=$TMP/Zeta
LAB_ZETA_CONTAINER_PREFIX=zeta-
LAB_ZETA_PROVISIONER=$TMP/provision.sh
CONF
OTHER_PROJECT=$(LAB_CONF="$TMP/lab-lock.conf" LAB_PROJECT_OVERRIDE=zeta PROVISION_PREFIX=zeta- \
    LOCK_TRY_ONLY=1 with_lock_probe lab-new.sh coder 2>/dev/null)
OTHER_BACKEND=$(LOCK_TRY_ONLY=1 with_lock_probe lab-new.sh host 2>/dev/null)
touch "$TMP/provision-release"
wait "$first_pid"
child_pid=$(cat "$TMP/provision-child" 2>/dev/null)
RELEASED=$(wait_for test -s "$TMP/second.status" && kill -0 "$child_pid" 2>/dev/null && echo y)
[ -z "$child_pid" ] || kill "$child_pid" 2>/dev/null
wait "$second_pid"
ok "Coder creation queues by project and backend, and releases while the provisioner's child lives" \
    "$PAUSED|$QUEUED|$RELEASED|$OTHER_PROJECT|$OTHER_BACKEND|$(cat "$TMP/first.status" "$TMP/first.out" "$TMP/second.status" "$TMP/second.out" | tr '\n' ' ')|$(ls "$TMP/workspaces" | tr '\n' ' ')|$(grep -c '^coder delete ' "$TMP/stub.log")" \
    "y|y|y|clab-tmp1|hlab-tmp1|0 clab-tmp1 0 clab-tmp2 |widget-clab-tmp1 widget-clab-tmp2 zeta-clab-tmp1 |0"
ok "only a creation that has to queue says it is waiting" \
    "$(grep -c '^lab-new: waiting for ' "$TMP/first.err")|$(grep '^lab-new: ' "$TMP/second.err")" \
    "0|lab-new: waiting for another coder lab of widget to be created"
rm -f "$TMP/workspaces/"{widget-clab-tmp1,widget-clab-tmp2,zeta-clab-tmp1}
[ -z "$OTHER_BACKEND" ] || q -C "$TMP/Widget" worktree remove --force "$TMP/Widget-$OTHER_BACKEND"

# --- a docker lab whose container is gone ------------------------------------
# A prune takes the container and leaves the worktree, which holds the work: the
# lab still exists for its task, and starting that task brings the container back.
task_file() {
    printf '# A task\n\nbody\n' > "$TMP/tasks/widget/active/$1.md"
    q -C "$TMP/tasks" add -A
    q -C "$TMP/tasks" commit -m "add $1"
    q -C "$TMP/tasks" push
}
labs() { lab-list.sh | tr '\n' ' '; }
provisioned() { grep -cx "docker $1 $TMP/Widget-$1" "$TMP/provision.log"; }
task_file N260-prune-me
D=$(lab-for-task.sh 260 docker 2>/dev/null)
ok "for-task makes a docker lab" "$D|$(ls "$TMP/containers")" "dlab-260-prune-me|widget-dlab-260-prune-me"
: > "$TMP/provision.log"
ok "for-task leaves a lab that has its container alone" \
    "$(lab-for-task.sh 260 docker 2>/dev/null)|$(provisioned "$D")" "$D|0"
echo work > "$TMP/Widget-$D/work"
rm "$TMP/containers/widget-$D"
mv "$TMP/tasks/widget/active/N260-prune-me.md" "$TMP/tasks/widget/active/N260-retitled.md"
OUT=$(PROVISION_FAIL=1 lab-for-task.sh 260 docker 2>/dev/null)
ok "a failed rebuild of the container fails the call" "$?|$OUT" "1|"
ok "and leaves the worktree and no container" \
    "$(cat "$TMP/Widget-$D/work")|$(ls "$TMP/containers")|$(labs)" "work||$D "
fails env DOCKER_DOWN=1 lab-for-task.sh 260 docker
ok "nothing is provisioned while docker is down" "$(provisioned "$D")" 1
ok "for-task gives a pruned lab its container back" \
    "$(lab-for-task.sh 260 docker 2>/dev/null)|$(ls "$TMP/containers")|$(provisioned "$D")" "$D|widget-$D|2"
ok "over the worktree it had, minting no other lab" "$(cat "$TMP/Widget-$D/work")|$(labs)" "work|$D "

# A rebuild provisions from scratch, so it is not for a lab whose worktree stands.
rm "$TMP/containers/widget-$D"
PROJ_D="$HOME/.claude/projects/$(enc "$TMP/Widget-$D")"
CLEAN_PROJ_DIRS+=("$PROJ_D")
mkdir -p "$PROJ_D"; echo session > "$PROJ_D/x.jsonl"
ok "rebuild refuses a lab that lost only its container" \
    "$(PROVISION_FAIL=1 lab-rebuild.sh 260 docker 2>&1 | grep -c "already has the docker lab $D.*lab-for-task.sh 260 docker")" 1
ok "and leaves its worktree alone" "$(cat "$TMP/Widget-$D/work" 2>/dev/null)" work
rm -rf "$PROJ_D"

# --- a backend that cannot be asked -------------------------------------------
# "No container" and "no answer" are different: dropping on the second would leave
# a container with no worktree. --force is for the work guards, not for this.
: > "$TMP/stub.log"
for mode in "" --force --finished --check "--force --check"; do
    # shellcheck disable=SC2086
    OUT=$(DOCKER_DOWN=1 lab-destroy.sh $mode "$D" 2>"$TMP/err")
    ok "destroy ${mode:-plain} stops when docker is down" "$?|$OUT|$(cat "$TMP/err")" \
        "3||lab-destroy: $D not dropped: docker could not be reached"
    # shellcheck disable=SC2086
    OUT=$(CODER_LIST_FAIL=1 lab-destroy.sh $mode clab-tmp1 2>"$TMP/err")
    ok "destroy ${mode:-plain} stops when Coder does not answer" "$?|$OUT|$(cat "$TMP/err")" \
        "3||lab-destroy: clab-tmp1 not dropped: coder could not be reached"
done
ok "unreachable Coder leaves workspaces alone" "$(grep -c '^coder delete ' "$TMP/stub.log")" 0
for mode in "" --force; do
    # shellcheck disable=SC2086
    OUT=$(DOCKER_DOWN=1 lab-drop.sh $mode "$D" 2>"$TMP/err")
    ok "drop ${mode:-plain} says docker is down" "$?|$OUT|$(cat "$TMP/err")" \
        "3||lab-destroy: $D not dropped: docker could not be reached"
done
ok "nothing was dropped" "$(cat "$TMP/Widget-$D/work" 2>/dev/null)" work
# Asked and absent still drops.
touch "$PINS/$D"
ok "destroy drops a lab whose container is gone" \
    "$(lab-destroy.sh --force "$D" 2>/dev/null)|$([ -d "$TMP/Widget-$D" ] && echo y)|$([ -e "$PINS/$D" ] && echo pinned)" \
    "dropped $D||"
: > "$TMP/stub.log"
ok "destroy drops a workspace Coder does not list" \
    "$(CODER_LIST='[]' lab-destroy.sh --force clab-tmp1 2>/dev/null)|$(grep -c '^coder delete' "$TMP/stub.log")" \
    "dropped clab-tmp1|0"
ok "and deletes one it does" \
    "$(CODER_LIST='[{"name":"widget-clab-tmp1"}]' lab-destroy.sh --force clab-tmp1 2>/dev/null)|$(grep -c '^coder delete widget-clab-tmp1 -y$' "$TMP/stub.log")" \
    "dropped clab-tmp1|1"

# --- a docker claim that fails at the container -------------------------------
# By then the worktree has moved. The same claim run again picks it up from there.
task_file N261-try-twice
L=$(lab-new.sh docker 2>/dev/null)
touch "$PINS/$L"
OUT=$(PROVISION_FAIL=1 lab-rename.sh "$L" 261 2>/dev/null)
ok "a docker claim whose provisioner fails fails" "$?|$OUT|$(labs)" "1||dlab-261-try-twice "
ok "and leaves no container" "$(ls "$TMP/containers")" ""
ok "the worktree move carries the pin before provisioning" \
    "$([ -f "$PINS/dlab-261-try-twice" ] && [ ! -e "$PINS/$L" ] && echo moved)" moved
# Recreate the state after an interruption between the worktree and pin moves.
rm -f -- "$PINS/dlab-261-try-twice"
touch "$PINS/$L"
mkdir "$PINS/dlab-261-try-twice"
OUT=$(lab-rename.sh "$L" 261 2>"$TMP/err")
ok "the same claim again finishes it" \
    "$?|$OUT|$(ls "$TMP/containers")" "0|dlab-261-try-twice|widget-dlab-261-try-twice"
ok "a failed pin move warns without breaking the claim" \
    "$(grep -c 'lab-rename: could not move pin' "$TMP/err")|$([ -f "$PINS/$L" ] && echo kept)" "1|kept"
OUT=$(lab-destroy.sh --force dlab-261-try-twice 2>"$TMP/err")
ok "a failed pin removal warns without breaking the drop" \
    "$?|$OUT|$(grep -c 'lab-destroy: could not remove pin' "$TMP/err")" "0|dropped dlab-261-try-twice|1"
rmdir "$PINS/dlab-261-try-twice"

# Retry with a pin still at the tmp name and a clear destination.
L=$(lab-new.sh docker 2>/dev/null)
fails env PROVISION_FAIL=1 lab-rename.sh "$L" 261
rm -f -- "$PINS/dlab-261-try-twice"
touch "$PINS/$L"
OUT=$(lab-rename.sh "$L" 261 2>/dev/null)
ok "resuming after the worktree move carries the pin" \
    "$?|$OUT|$([ -f "$PINS/$OUT" ] && [ ! -e "$PINS/$L" ] && echo moved)" "0|dlab-261-try-twice|moved"
lab-drop.sh --force "$OUT" >/dev/null

L=$(lab-new.sh docker 2>/dev/null)
touch "$PINS/$L"
chmod u-x "$XDG_STATE_HOME"
if [ ! -x "$XDG_STATE_HOME" ]; then
    OUT=$(lab-rename.sh "$L" 261 2>"$TMP/err")
    ok "an unsearchable state directory warns without breaking the claim" \
        "$?|$OUT|$(grep -c 'lab-rename: could not move pin' "$TMP/err")" "0|dlab-261-try-twice|1"
else
    OUT=$L
fi
chmod u+x "$XDG_STATE_HOME"
lab-drop.sh --force "${OUT:-$L}" >/dev/null
rm -f -- "$PINS/$L"

# --- the backend a project declares ------------------------------------------
# Creating the lab is the moment the backend is decided, and for a project that
# only ever uses one, deciding is a step with one answer.
N5=$(lab-new.sh 2>/dev/null)
ok "new with no backend takes the project's" "$N5" hlab-tmp1
lab-drop.sh "$N5" >/dev/null
# Nothing to fall back to is not permission to guess: a lab in the wrong backend
# is provisioned, named and claimed before anyone notices.
grep -v '_BACKEND=' "$TMP/lab.conf" > "$TMP/lab-nodefault.conf"
fails env LAB_CONF="$TMP/lab-nodefault.conf" lab-new.sh

# The chooser feeds the picker, whose first line is what Enter passes — so the
# project's backend leads, and the rest follow in case it is the exception.
ok "backends lead with the project's" "$(lab-backends.sh | tr '\n' ' ')" "host docker coder "
# Offering a backend the project cannot provision is offering a failure: the
# creation would stop at the missing provisioner.
grep -v '_PROVISIONER=' "$TMP/lab.conf" > "$TMP/lab-hostonly.conf"
ok "no provisioner leaves only host" \
    "$(LAB_CONF="$TMP/lab-hostonly.conf" lab-backends.sh)" host
# Nor does listing ask for labs that cannot exist: a missing docker or coder
# costs a search of the whole PATH, which on WSL includes slow Windows dirs.
backends_asked() {
    local log="$TMP/stub.log" before
    before=$(wc -l < "$log")
    LAB_CONF=$1 lab-list.sh >/dev/null
    tail -n "+$((before + 1))" "$log" | awk '{print $1}' | tr '\n' ' '
}
sed "s|^LAB_WIDGET_PROVISIONER=.*|LAB_WIDGET_PROVISIONER=$TMP/absent.sh|" "$TMP/lab.conf" > "$TMP/lab-absent.conf"
ok "list asks docker and coder where they can be provisioned" "$(backends_asked "$TMP/lab.conf")" "docker coder "
ok "list asks neither without a provisioner" "$(backends_asked "$TMP/lab-hostonly.conf")" ""
ok "list asks neither when the provisioner is not on this machine" "$(backends_asked "$TMP/lab-absent.conf")" ""
mkdir "$TMP/Zeta"
cp "$TMP/lab.conf" "$TMP/lab-two.conf"
cat >> "$TMP/lab-two.conf" <<CONF
LAB_ZETA_CHECKOUT=$TMP/Zeta
LAB_ZETA_CONTAINER_PREFIX=zeta-
LAB_ZETA_PROVISIONER=$TMP/provision.sh
CONF
TWO_WORKSPACES='[{"name":"widget-clab-tmp1","latest_build":{"status":"running"}},{"name":"zeta-clab-tmp2","latest_build":{"status":"stopped"}}]'
: > "$TMP/stub.log"
out=$(LAB_CONF="$TMP/lab-two.conf" CODER_LIST="$TWO_WORKSPACES" lab-list.sh)
ok "list asks Coder once for both provisioned projects" \
    "$out|$(grep -c '^coder list ' "$TMP/stub.log")" "$(printf 'clab-tmp1\nclab-tmp2|1')"
: > "$TMP/stub.log"
out=$(cd "$TMP" && LAB_CONF="$TMP/lab-two.conf" CODER_LIST="$TWO_WORKSPACES" lab-list.sh --long | awk '{print $1, $4}')
ok "long list shares the name scan and fetches build status" \
    "$out|$(grep -c '^coder list ' "$TMP/stub.log")" "$(printf 'clab-tmp1 running\nclab-tmp2 stopped|2')"
out=$(CODER_LIST="$TWO_WORKSPACES" CODER_LIST_FAIL=1 lab-list.sh 2>&1)
ok "list ignores names from a failed Coder listing" "$?|$out" "0|"
: > "$TMP/stub.log"
out=$(cd "$TMP" && LAB_CONF="$TMP/lab-two.conf" CODER_LIST="$TWO_WORKSPACES" lab-destroy.sh --force clab-tmp2)
ok "destroy reuses the Coder list from project resolution" \
    "$out|$(grep -c '^coder list ' "$TMP/stub.log")|$(grep -c '^coder delete zeta-clab-tmp2 -y$' "$TMP/stub.log")" \
    "dropped clab-tmp2|1|1"
# And with nothing declared either, host is still the one answer there is — so it
# is taken without asking.
grep -v '_PROVISIONER=\|_BACKEND=' "$TMP/lab.conf" > "$TMP/lab-bare.conf"
N6=$(LAB_CONF="$TMP/lab-bare.conf" lab-new.sh 2>/dev/null)
ok "no provisioner and no default takes host" "$N6" hlab-tmp1
ok "and the chooser leads with it" "$(LAB_CONF="$TMP/lab-bare.conf" lab-backends.sh)" host
[ -n "$N6" ] && lab-drop.sh --force "$N6" >/dev/null
# Nothing to lead with is nothing to offer: the recipes this feeds cannot run
# outside a configured project anyway.
ok "no default, no list" "$(LAB_CONF="$TMP/lab-nodefault.conf" lab-backends.sh)" ""

# --- reconstruct: rebuild a dropped lab around its surviving conversation ------
# NEW (hlab-238-make-the-build-f) was dropped far above, but a drop keeps its
# ~/.claude/projects dir. Reconstruct recovers the name from that dir, re-
# provisions, and resumes — no task needed, so one long gone to done/ is no
# obstacle. lab-attach.sh is stubbed again, as it was for lab-start above.
cat > "$TMP/bin/lab-attach.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$TMP_ATTACH_LOG"
STUB
chmod +x "$TMP/bin/lab-attach.sh"
export TMP_ATTACH_LOG="$TMP/attach.log"

ok "the dropped lab left its conversation behind" "$([ -d "$PROJ_NEW" ] && echo y)" y
ok "and its worktree is gone" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" ""

# A task retitled across claims leaves more than one. Add an older conversation
# under a different slug: the newest (PROJ_NEW) must name the rebuilt lab, and the
# older has to fold in beside it rather than be left stranded.
OLDER="$HOME/.claude/projects/$(enc "$TMP/Widget-hlab-238-earlier-title")"
CLEAN_PROJ_DIRS+=("$OLDER")
mkdir -p "$OLDER"; echo older > "$OLDER/old.jsonl"
touch -d '2020-01-01' "$OLDER"
touch "$PROJ_NEW"

refusal=$(TEST_POLICY=SCHED_IDLE TMUX_PANE=%9 lab-reconstruct.sh 238 2>&1 >/dev/null); rc=$?
ok "an idle-class reconstruct refuses before it makes the lab" \
    "$rc|$(grep -c 'IDLE_RUN=0 <command>' <<<"$refusal")|$([ -d "$TMP/Widget-$NEW" ] && echo y)" "1|1|"
TMUX_PANE=%9 lab-reconstruct.sh 238 >/dev/null 2>&1
ok "reconstruct recreates the worktree at the recovered name" "$([ -d "$TMP/Widget-$NEW" ] && echo y)" y
ok "reconstruct resumes the conversation in it" "$(cat "$TMP/attach.log")" "--pane %9 $NEW --continue"
ok "reconstruct keeps the newest conversation" "$([ -f "$PROJ_NEW/x.jsonl" ] && echo y)" y
ok "reconstruct folds an older conversation in beside it" "$([ -f "$PROJ_NEW/old.jsonl" ] && echo y)" y
# A live lab now holds the task: a second rebuild refuses rather than fork it.
fails env TMUX_PANE=%9 lab-reconstruct.sh 238
# No conversation for an id: refuse — plan-task/implement-task make a fresh lab.
fails env TMUX_PANE=%9 lab-reconstruct.sh 777
lab-drop.sh --force "$NEW" >/dev/null
# The fold's cp -a gave PROJ_NEW the older dir's mtime; make it newest again so
# --list shows its slug.
touch "$PROJ_NEW"
ok "rebuild lists the recoverable task without a caller pane" \
    "$(lab-rebuild.sh --list 2>/dev/null)" "$(printf '238-make-the-build-f\t(2 saved · host)')"
: > "$TMP/attach.log"
RECOVERED=$(lab-rebuild.sh 238 2>/dev/null)
ok "rebuild prints the name and provisions without attaching" \
    "$RECOVERED|$(lab-list.sh)|$(cat "$TMP/attach.log")" "$NEW|$NEW|"
[ -z "$RECOVERED" ] || lab-drop.sh --force "$RECOVERED" >/dev/null
mkdir "$TMP/Widget-hlab-238-one" "$TMP/Widget-hlab-238-two"
ERR=$(lab-rebuild.sh 238 2>&1 >/dev/null); RC=$?
ok "rebuild refuses a task that has two live labs" \
    "$RC|$(grep -c 'already has more than one host lab' <<<"$ERR")" "1|1"
rmdir "$TMP/Widget-hlab-238-one" "$TMP/Widget-hlab-238-two"
# An unreachable backend must not be reported as holding two labs.
for b in docker coder; do
    REMOTE="$HOME/.claude/projects/$(enc "$TMP/Widget-${b:0:1}lab-238-remote")"
    CLEAN_PROJ_DIRS+=("$REMOTE")
    mkdir -p "$REMOTE"; echo remote > "$REMOTE/x.jsonl"
    : > "$TMP/stub.log"
    ERR=$(DOCKER_DOWN=1 CODER_LIST_FAIL=1 lab-rebuild.sh 238 "$b" 2>&1 >/dev/null); RC=$?
    ok "rebuild stops when $b cannot be reached" "$RC|$ERR" "1|lab: $b could not be reached"
done
ok "rebuild asks an unreachable Coder once" "$(grep -c '^coder list ' "$TMP/stub.log")" 1
: > "$TMP/stub.log"
ERR=$(CODER_LIST='[{"name":"widget-clab-238-remote"}]' lab-rebuild.sh 238 coder 2>&1 >/dev/null); RC=$?
ok "rebuild refuses a live Coder lab on one listing" \
    "$RC|$(grep -c 'already has the coder lab clab-238-remote' <<<"$ERR")|$(grep -c '^coder list ' "$TMP/stub.log")" "1|1|1"
: > "$TMP/stub.log"
touch "$TMP/workspaces/Widget-clab-238-remote"
ERR=$(lab-rebuild.sh 238 coder 2>&1 >/dev/null); RC=$?
COLLISION="$RC|$(grep -cF 'lab: coder already has widget-clab-238-remote' <<<"$ERR")|$(grep -c '^coder list ' "$TMP/stub.log")|$(ls "$TMP/workspaces")"
rm -f "$TMP/workspaces/Widget-clab-238-remote"
: > "$TMP/stub.log"
OUT=$(lab-rebuild.sh 238 coder 2>/dev/null); RC=$?
ok "rebuild uses one Coder listing to refuse a case collision or provision a free name" \
    "$COLLISION|$RC|$OUT|$(grep -c '^coder list ' "$TMP/stub.log")|$(ls "$TMP/workspaces")" \
    "1|1|1|Widget-clab-238-remote|0|clab-238-remote|1|widget-clab-238-remote"
rm -f "$TMP/workspaces/widget-clab-238-remote"
rm "$TMP/bin/lab-attach.sh"

# --- host and docker lifecycle stays off Coder --------------------------------
task_file N262-local-only
for b in host docker; do
    expected="${b:0:1}lab-262-local-only"
    : > "$TMP/stub.log"
    local_tmp=$(lab-new.sh "$b" 2>/dev/null)
    ok "$b creation stays off Coder" "$?|$local_tmp|$(grep -c '^coder ' "$TMP/stub.log")" "0|${b:0:1}lab-tmp1|0"
    history="$HOME/.claude/projects/$(enc "$TMP/Widget-$expected")"
    CLEAN_PROJ_DIRS+=("$history")
    mkdir -p "$history"; echo session > "$history/x.jsonl"

    : > "$TMP/stub.log"
    out=$(lab-rename.sh "$local_tmp" 262 2>/dev/null)
    ok "$b claim stays off Coder" "$?|$out|$(grep -c '^coder ' "$TMP/stub.log")" "0|$expected|0"
    : > "$TMP/stub.log"
    out=$(lab-for-task.sh 262 "$b" 2>/dev/null)
    ok "$b task lookup stays off Coder" "$?|$out|$(grep -c '^coder ' "$TMP/stub.log")" "0|$expected|0"
    : > "$TMP/stub.log"
    out=$(lab-destroy.sh --force "$expected" 2>/dev/null)
    ok "$b destroy stays off Coder" "$?|$out|$(grep -c '^coder ' "$TMP/stub.log")" "0|dropped $expected|0"
    : > "$TMP/stub.log"
    out=$(lab-rebuild.sh 262 "$b" 2>/dev/null)
    ok "$b rebuild stays off Coder" "$?|$out|$(grep -c '^coder ' "$TMP/stub.log")" "0|$expected|0"
    lab-destroy.sh --force "$expected" >/dev/null 2>&1
done

# --- an undeclared repo -------------------------------------------------------
# A repo lab.conf does not list gets host labs beside its main checkout, from
# nothing more than standing in it.
git init -q --bare "$TMP/gadget-origin.git"
git clone -q "$TMP/gadget-origin.git" "$TMP/Gadget" 2>/dev/null
q -C "$TMP/Gadget" config user.email t@t
q -C "$TMP/Gadget" config user.name T
q -C "$TMP/Gadget" commit --allow-empty -m init
q -C "$TMP/Gadget" branch -M main
q -C "$TMP/Gadget" push -u origin main
mkdir -p "$TMP/tasks/gadget"/{todo,planning,planned,active,done,canceled}
printf '# Polish the knobs\n\nbody\n' > "$TMP/tasks/gadget/active/N301-polish-the-knobs.md"
q -C "$TMP/tasks" add -A
q -C "$TMP/tasks" commit -m gadget
q -C "$TMP/tasks" push

# A pre-commit config is the repo asking for its hooks, declared or not, so
# creation wires them here as it does for a declared project.
cd "$TMP/Gadget"
: > "$TMP/stub.log"
printf 'repos: []\n' > .pre-commit-config.yaml
U=$(lab-new.sh 2>/dev/null)
ok "undeclared: new takes host" "$U" hlab-tmp1
ok "undeclared: the lab sits beside the repo" "$([ -d "$TMP/Gadget-$U" ] && echo y)" y
ok "undeclared: hooks wired" "$(grep -c '^uv run prek install' "$TMP/stub.log")" 1
ok "undeclared: host is all there is to offer" "$(lab-backends.sh)" host

UC=$(lab-claim.sh "$U" 301 2>/dev/null)
ok "undeclared: claim renames" "$UC" hlab-301-polish-the-knobs
yn() { if "$@" >/dev/null 2>&1; then echo y; else echo n; fi; }
listed() { lab-list.sh | grep -qx "$1"; }
ok "undeclared: listed from the repo" "$(yn listed "$UC")" y
ok "undeclared: not listed from another project" "$(cd "$TMP/Widget" && yn listed "$UC")" n

# From inside a lab the repo is still its main checkout: the next lab lands
# beside the repo, not inside the first one.
U2=$(cd "$TMP/Gadget-$UC" && lab-new.sh 2>/dev/null)
ok "undeclared: new from inside a lab lands beside the repo" "$([ -d "$TMP/Gadget-$U2" ] && echo y)" y
ok "undeclared: listed from inside a lab" "$(cd "$TMP/Gadget-$UC" && yn listed "$U2")" y

lab-drop.sh --force "$U2" >/dev/null
lab-drop.sh --force "$UC" >/dev/null
ok "undeclared: drop removes the worktree" "$([ -d "$TMP/Gadget-$UC" ] && echo y)" ""

# Tmp indexes are per project, so each repo gets its own hlab-tmp1. --here lists
# only the cwd project's labs, and what it lists resolves to that project.
GT=$(lab-new.sh 2>/dev/null)
WT=$(cd "$TMP/Widget" && lab-new.sh host 2>/dev/null)
ok "shared name: one per project" "$GT $WT" "hlab-tmp1 hlab-tmp1"
WT2=$(cd "$TMP/Widget" && lab-new.sh host 2>/dev/null)
ok "here: only the cwd project" "$(lab-list.sh --here | tr '\n' ' ')" "$GT "
ok "here: the other project" "$(cd "$TMP/Widget" && lab-list.sh --here | tr '\n' ' ')" "$WT $WT2 "
ok "here: --long names the cwd project" "$(lab-list.sh --here --long | awk '{print $3}' | sort -u)" gadget
ok "here: outside any repo lists every project" \
    "$(cd "$TMP" && lab-list.sh --here | tr '\n' ' ')" "$WT $WT2 "

export HOME="$TMP/pane-home" XDG_CONFIG_HOME="$TMP/config" XDG_CACHE_HOME="$TMP/cache"
mkdir -p "$HOME"
SOCKET="$TMUX_TMPDIR/tmux-$(id -u)/default"
pane=$(tmux -S "$SOCKET" -f /dev/null new-session -d -P -F '#{pane_id}' -s widget -c "$TMP/Widget" 'bash --noprofile --norc -i')
pane_tags() { tmux -S "$SOCKET" display-message -t "$1" -p '#{@lab}|#{@lab_checkout}'; }
show_widget() {
    (cd "$TMP/Widget" && lab-attach.sh --pane "$pane" "$WT" >/dev/null)
}
mkdir "$TMP/tag-only"
printf '#!/bin/sh\nexec sleep 30\n' > "$TMP/tag-only/lab-shell"
chmod +x "$TMP/tag-only/lab-shell"
tmux set-environment -g PATH "$TMP/tag-only:$PATH"
show_widget
ok "attach tags the checkout alongside the lab name" "$(pane_tags "$pane")" "$WT|$TMP/Widget"
tmux set-environment -g PATH "$PATH"
cat > "$TMP/bin/lab-cleanup.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '%s|%s|%s|%s\n' "$PWD" "$LAB_PROJECT_OVERRIDE" "$1" "$2" >> "$HOME/cleanup"
STUB
chmod +x "$TMP/bin/lab-cleanup.sh"
LAB_PROJECT_OVERRIDE=gadget lab-release.sh --pane "$pane" >/dev/null
wait_for test -s "$HOME/cleanup"
ok "release from another project returns the pane to its own checkout" \
    "$(tmux display-message -pt "$pane" '#{pane_start_path}|#{@lab_checkout}')|$(cat "$HOME/cleanup")" \
    "$TMP/Widget||$TMP/Widget|WIDGET|$WT|$pane"

open_cleanup_view() {
    local view
    view=$(tmux -S "$SOCKET" split-window -P -F '#{pane_id}' -t "${3:-$pane}" 'bash --noprofile --norc -i') || return 1
    tmux set-option -pt "$view" @lab "$1"
    [ -z "$2" ] || tmux set-option -pt "$view" @lab_checkout "$2"
    printf '%s\n' "$view"
}
cleanup_log() {
    wait_for test -s "$HOME/cleanup"
    cat "$HOME/cleanup" 2>/dev/null
}
finish_cleanup() {
    # Keep the capture open until detached cleanup exits too.
    local rc
    rc=$("$@" 3>&1 >/dev/null; printf '%s' "$?")
    return "$rc"
}

tmux set-environment -g PATH "$TMP/tag-only:$PATH"
attach_replacing_widget() {
    local old_lab=$1 project=$2 checkout=$3 new_lab=$4 view rc
    view=$(open_cleanup_view "$old_lab" "$TMP/Widget")
    rm -f "$HOME/cleanup"
    LAB_PROJECT_OVERRIDE="$project" lab-attach.sh --pane "$view" "$new_lab" >/dev/null; rc=$?
    ok "attach $checkout/$new_lab over Widget/$old_lab reaps the old lab" \
        "$rc|$(pane_tags "$view")|$(cleanup_log)" \
        "0|$new_lab|$TMP/$checkout|$TMP/Widget|widget|$old_lab|$view"
    tmux kill-pane -t "$view"
}
attach_replacing_widget "$WT2" gadget Gadget "$GT"
attach_replacing_widget "$WT" gadget Gadget "$GT"
attach_replacing_widget "$WT" widget Widget "$WT2"

ln -s "$TMP/Widget" "$TMP/Widget-alias"
view=$(open_cleanup_view "$WT" "$TMP/Widget-alias")
rm -f "$HOME/cleanup"
LAB_PROJECT_OVERRIDE=widget finish_cleanup lab-attach.sh --pane "$view" "$WT"; rc=$?
ok "reattaching the same lab through a checkout alias skips cleanup" \
    "$rc|$(pane_tags "$view")|$(yn test -e "$HOME/cleanup")" "0|$WT|$TMP/Widget|n"
tmux kill-pane -t "$view"
tmux set-environment -g PATH "$PATH"

for checkout in "$TMP/Widget" "" "$TMP/missing-checkout" "$TMP"; do
    view=$(open_cleanup_view "$WT" "$checkout")
    rm -f "$HOME/cleanup"
    LAB_PROJECT_OVERRIDE=gadget finish_cleanup close-pane.sh; rc=$?
    case "$checkout" in
        "$TMP/Widget") reap=$(cleanup_log); expected="$TMP/Widget|widget|$WT|$view" ;;
        "") reap=$(cleanup_log); expected="$TMP/Gadget|gadget|$WT|$view" ;;
        *) reap=$(cat "$HOME/cleanup" 2>/dev/null); expected="" ;;
    esac
    ok "closing a lab pane with checkout '${checkout#"$TMP/"}' uses its own cleanup context" \
        "$rc|$(tmux list-panes -t "$pane" -F '#{pane_id}')|$reap" "0|$pane|$expected"
done

mkdir "$TMP/broken-view"
cp "$SCRIPT_DIR/../tmux/close-pane.sh" "$TMP/broken-view/"
cat > "$TMP/broken-view/lab-view-lib.sh" <<'STUB'
lab_cleanup_pane() { lab-cleanup.sh "$1" "$2"; }
return 1
STUB
view=$(open_cleanup_view "$WT" "$TMP/Widget")
rm -f "$HOME/cleanup"
finish_cleanup "$TMP/broken-view/close-pane.sh"; rc=$?
ok "closing still works when the view library fails to load" \
    "$rc|$(tmux list-panes -t "$pane" -F '#{pane_id}')|$(yn test -e "$HOME/cleanup")" "0|$pane|n"

# The detached cleanup has its own stdin redirect. Exercise stdin in the
# synchronous project lookup too.
real_find_project=$(command -v find-project.sh)
cat > "$TMP/bin/find-project.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exec "$REAL_FIND_PROJECT" "$@"
STUB
chmod +x "$TMP/bin/find-project.sh"
window=$(tmux new-window -P -F '#{window_id}' -n cleanup 'bash --noprofile --norc -i')
widget_view=$(open_cleanup_view dlab-tmp1 "$TMP/Widget" "$window")
open_cleanup_view dlab-tmp1 "$TMP" "$window" >/dev/null
gadget_view=$(open_cleanup_view dlab-tmp1 "$TMP/Gadget" "$window")
rm -f "$HOME/cleanup"
REAL_FIND_PROJECT="$real_find_project" LAB_PROJECT_OVERRIDE=widget finish_cleanup close-window.sh; rc=$?
rm "$TMP/bin/find-project.sh"
ok "closing a window reaps each resolvable lab pane in its own project" \
    "$rc|$(yn tmux list-panes -t "$window")|$(sort "$HOME/cleanup" 2>/dev/null)" \
    "0|n|$TMP/Gadget|gadget|dlab-tmp1|$gadget_view
$TMP/Widget|widget|dlab-tmp1|$widget_view"

cp "$SCRIPT_DIR/../tmux/close-window.sh" "$TMP/broken-view/"
window=$(tmux new-window -P -F '#{window_id}' -n cleanup 'bash --noprofile --norc -i')
open_cleanup_view dlab-tmp1 "$TMP/Widget" "$window" >/dev/null
rm -f "$HOME/cleanup"
finish_cleanup "$TMP/broken-view/close-window.sh"; rc=$?
ok "closing a window skips cleanup when the view library fails to load" \
    "$rc|$(yn tmux list-panes -t "$window")|$(yn test -e "$HOME/cleanup")" "0|n|n"

show_widget
before=$(tmux display-message -pt "$pane" '#{pane_pid}')
claim=$(lab-claim.sh "$GT" 301 2>/dev/null)
ok "claim leaves the other project's namesake view alone" \
    "$claim|$(tmux display-message -pt "$pane" '#{pane_pid} #{@lab}')" "hlab-301-polish-the-knobs|$before $WT"
lab-drop.sh --force "$claim" >/dev/null
GT=$(lab-new.sh host 2>/dev/null)
show_widget
before=$(tmux display-message -pt "$pane" '#{pane_pid}')
lab-drop.sh --force "$GT" >/dev/null
ok "drop leaves the other project's namesake view alone" \
    "$(tmux display-message -pt "$pane" '#{pane_pid} #{@lab}')" "$before $WT"
ok "shared name: drop takes the cwd's lab" "$([ -d "$TMP/Gadget-$GT" ] && echo y)" ""
ok "shared name: and leaves the other's" "$([ -d "$TMP/Widget-$WT" ] && echo y)" y
(cd "$TMP/Widget" && lab-drop.sh --force "$WT" >/dev/null && lab-drop.sh --force "$WT2" >/dev/null)
cd "$TMP/Widget"

# Reuse the index of a dropped lab whose stopped Claude still has a transcript.
L=$(lab-new.sh host 2>/dev/null)
old_history="$HOME/.claude/projects/$(enc "$TMP/Widget-$L")"
old_sid=$(cd "$TMP/Widget-$L" && claude --bg --name "$L" | awk '{print $3}')
mkdir -p "$old_history"
echo old > "$old_history/$old_sid-0000-4000-8000-000000000000.jsonl"
lab-drop.sh --force "$L" >/dev/null
next=$(lab-new.sh host 2>/dev/null)
: > "$CLAUDE_STUB_DIR/claude.log"
lab-attach.sh --pane "$pane" "$next" --continue >/dev/null
archive=$(find "$(dirname "$old_history")" -maxdepth 1 -name "${old_history##*/}-dropped-*" -type d)
CLEAN_PROJ_DIRS+=("$old_history" "$archive")
ok "reused tmp index opens a fresh session and keeps the old conversation" \
    "$next|$(grep -c "^respawn|$old_sid$" "$CLAUDE_STUB_DIR/claude.log")|$(cat "$archive/$old_sid-0000-4000-8000-000000000000.jsonl" 2>/dev/null)" \
    "$L|0|old"
lab-drop.sh --force "$next" >/dev/null

# All popup routes carry the pane that their command was launched from.
probe='printf "%s|%s|%s|%s" "${POPUP_CALLER_PANE-unset}" "${POPUP_CALLER_SOCKET-unset}" "${POPUP_CALLER_SOCKET_PANE-unset}" "$PWD"'
other=$(tmux -S "$SOCKET" split-window -d -P -F '#{pane_id}' -t "$pane" 'bash --noprofile --norc -i')
tmux set-environment -g DIFFVIEW_CALLER "$other"
ok "plain popup receives the resolved caller" \
    "$(lab-popup @DIFFVIEW_CALLER -- bash -c "$probe")" "$other|unset|unset|$TMP/Widget"

cat > "$TMP/bin/ssh" <<'STUB'
#!/usr/bin/env bash
log="$(dirname "$0")/../ssh.log"
printf '%s\n' "$*" >> "$log"
case "$1 $2" in
    '-O check') [[ "${SSH_MASTER_MISSING:-}" != yes ]]; exit ;;
    '-fN '*) exit 0 ;;
    '-O '*) exit 2 ;;
esac
while [[ "$1" != -- ]]; do shift; done
shift
case "$1" in
    'mkdir -p /tmp/tmux-1000 && chmod 700 /tmp/tmux-1000') [[ "${SSH_MKDIR_FAIL:-}" != yes ]]; exit ;;
    # Commands below run on this host, where these are your live tmux sockets.
    */tmp/tmux-*) exit 2 ;;
esac
command=${1/cd \/workspace/cd "$CODER_POPUP_CWD"}
env -u POPUP_CALLER_PANE -u POPUP_CALLER_SOCKET -u POPUP_CALLER_SOCKET_PANE bash -c "$command"
STUB
chmod +x "$TMP/bin/ssh"
mkdir "$TMP/remote"
tmux set-option -pt "$other" @lab clab-tmp1
ok "Coder popup receives the caller through lab-run's remote command" \
    "$(CODER_POPUP_CWD="$TMP/remote" lab-popup @DIFFVIEW_CALLER -- bash -c "$probe")" "$other|unset|unset|$TMP/remote"
tmux set-option -pu -t "$other" @lab

popup_socket="${SOCKET%/*}/popup"
popup_pane=$(tmux -S "$popup_socket" -f /dev/null new-session -d -P -F '#{pane_id}' -c "$TMP/Widget")
popup_tmux=$(tmux -S "$popup_socket" display-message -p '#{socket_path},#{pid},0')
ok "the main and popup servers share a pane id" "$popup_pane" "$pane"
ok "legacy popup uses the main server even from a popup server" \
    "$(TMUX="$popup_tmux" POPUP_CALLER_SOCKET="$popup_socket" POPUP_CALLER_SOCKET_PANE="$popup_pane" \
        lab-popup @DIFFVIEW_CALLER -- bash -c "$probe")" "$other|unset|unset|$TMP/Widget"
# The popup pane is tagged only when it runs micro in a Coder workspace.
# Its id also names a pane on the main server, which must stay untagged.
cat > "$TMP/bin/micro-session.sh" <<'STUB'
#!/bin/sh
echo opened
STUB
cp "$TMP/bin/micro-session.sh" "$TMP/bin/micro"
chmod +x "$TMP/bin/micro-session.sh" "$TMP/bin/micro"
tag_after() {
    local lab=$1 out
    shift
    tmux -S "$popup_socket" set-option -pqu -t "$popup_pane" @remote_micro
    tmux set-option -pqu -t "$popup_pane" @remote_micro
    tmux set-option -pt "$other" @lab "$lab"
    set -- @DIFFVIEW_CALLER -- "$@"
    out=$(TMUX="${OWN_SERVER-$popup_tmux}" TMUX_PANE="${OWN_PANE-$popup_pane}" CODER_POPUP_CWD="$TMP/remote" \
        lab-popup "$@" 2>&1)
    printf '%s|%s|%s' "$out" "$(tmux -S "$popup_socket" show-options -pqvt "$popup_pane" @remote_micro)" \
        "$(tmux show-options -pqvt "$popup_pane" @remote_micro)"
}
tag="widget-clab-tmp1.coder $HOME/.cache/lab-run-sshmux/widget-clab-tmp1.sock"
ok "micro from a main-server Coder pane tags the popup pane" "$(tag_after clab-tmp1 micro-session.sh)" "opened|$tag|"
: > "$TMP/ssh.log"
TMUX="$popup_tmux" save-editor.sh "$popup_pane"
ok "save-editor.sh reaches the workspace through the tag" "$(cat "$TMP/ssh.log")" \
    "-o ControlPath=${tag#* } -o ControlMaster=no -o ProxyCommand=false -o BatchMode=yes ${tag%% *} -- true"
ok "micro by path tags the pane" "$(tag_after clab-tmp1 "$TMP/bin/micro")" "opened|$tag|"
ok "another Coder tool leaves the pane untagged" "$(tag_after clab-tmp1 echo micro)" "micro||"
ok "micro in a host lab leaves the pane untagged" "$(tag_after hlab-tmp1 micro-session.sh)" "opened||"
ok "micro in a Docker lab without a worktree fails as lab-run does, untagged" \
    "$(tag_after dlab-tmp77 micro-session.sh)" \
    "$(lab-run dlab-tmp77 -- env "POPUP_CALLER_PANE=$other" micro-session.sh 2>&1)||"
ok "micro in an unresolvable Coder lab fails as lab-run does, untagged" \
    "$(LAB_PROJECT_OVERRIDE=nowhere tag_after clab-tmp1 micro-session.sh)" \
    "$(LAB_PROJECT_OVERRIDE=nowhere lab-run clab-tmp1 -- micro-session.sh 2>&1)||"
ok "micro outside a tmux pane opens without a tag" "$(OWN_PANE='' tag_after clab-tmp1 micro-session.sh)" "opened||"
ok "a leftover pane id without a tmux server tags nothing" \
    "$(OWN_SERVER='' tag_after clab-tmp1 micro-session.sh)" "opened||"
ok "a tag that cannot be set does not stop micro" "$(OWN_PANE=%999 tag_after clab-tmp1 micro-session.sh)" "opened||"
tmux set-option -pu -t "$other" @lab
tmux -S "$popup_socket" set-option -pt "$popup_pane" @lab clab-tmp1

control="ControlPath=$HOME/.cache/lab-run-sshmux/widget-clab-tmp1.sock"
remote="$control widget-clab-tmp1.coder --"
check="-O check -o $control widget-clab-tmp1.coder"
master="-fN -o ControlMaster=yes -o $control -o ControlPersist=30m -o ServerAliveInterval=5 -o ServerAliveCountMax=2 -R /tmp/tmux-1000/default:/tmp/tmux-1000/default widget-clab-tmp1.coder"
mkdir_ssh="-o $remote mkdir -p /tmp/tmux-1000 && chmod 700 /tmp/tmux-1000"
run_remote="-o $remote cd /workspace && exec printf reached"
: > "$TMP/ssh.log"
out=$(CODER_POPUP_CWD="$TMP/remote" SSH_MASTER_MISSING=yes POPUP_CALLER_SOCKET=/tmp/tmux-1000/popup \
    lab-run clab-tmp1 -- printf reached </dev/null)
ok "a Coder launch forwards only the main socket" \
    "$?|$out|$(cat "$TMP/ssh.log")" "0|reached|$check"$'\n'"$master"$'\n'"$mkdir_ssh"$'\n'"$run_remote"
tmux -S "$popup_socket" kill-server

# Removing the Docker container also ends both live exec clients.
task_file N263-keep-panes
L=$(lab-new.sh docker 2>/dev/null)
for view in "$pane" "$other"; do
    lab-attach.sh --pane "$view" "$L" >/dev/null
    client="$TMP/docker-clients/widget-$L.${view#%}"
    wait_for test -s "$client"
    ok "lab-shell tags its Docker process with pane $view" "$(cut -d' ' -f2 "$client" 2>/dev/null)" "$view"
done
tmux set-option -pt "$other" remain-on-exit failed
ok "docker popup receives the caller and runs at the bind-mounted checkout" \
    "$(lab-popup @DIFFVIEW_CALLER -- bash -c "$probe")" "$other|unset|unset|$TMP/Widget-$L"
live_pane() { tmux display-message -pt "$1" '#{@lab}|#{pane_dead}|#{remain-on-exit}'; }
out=$(lab-claim.sh "$L" 999 2>/dev/null); rc=$?
ok "a rejected docker claim leaves both views running" \
    "$rc|$out|$(live_pane "$pane")|$(live_pane "$other")" "1||$L|0|off|$L|0|failed"
out=$(PROVISION_FAIL=1 lab-claim.sh "$L" 263 2>/dev/null); rc=$?
ok "failed provisioning leaves dead panes tagged for retry" \
    "$rc|$out|$(live_pane "$pane")|$(live_pane "$other")" "1||$L|1|on|$L|1|on"
out=$(lab-claim.sh "$L" 263 2>/dev/null); rc=$?
ok "retry revives both panes with the claimed lab and prints its name" \
    "$rc|$out|$(live_pane "$pane")|$(live_pane "$other")" \
    "0|dlab-263-keep-panes|dlab-263-keep-panes|0|off|dlab-263-keep-panes|0|off"

host=$(lab-new.sh host 2>/dev/null)
tmux set-environment -g PATH "$TMP/tag-only:$PATH"
tmux set-window-option -g pane-base-index 1
PATH="$TMP/tag-only:$PATH" TMUX="$(tmux -S "$SOCKET" display-message -pt "$pane" '#{socket_path},#{pid},0')" lab-inflight.sh
ok "inflight tags each checkout as it opens the panes" \
    "$(tmux list-panes -t widget:inflight -F '#{@lab}|#{@lab_checkout}' | sort)" \
    "$(printf '%s|%s\n' "$out" "$TMP/Widget" "$host" "$TMP/Widget" | sort)"

# In a lab window only the Claude pane becomes Claude again after a Docker rename.
task_file N265-two-panes
L=$(lab-new.sh docker 2>/dev/null)
claude_view=$(tmux new-window -d -P -F '#{pane_id}')
shell_view=$(tmux split-window -d -t "$claude_view" -P -F '#{pane_id}')
lab-attach.sh --pane "$claude_view" "$L" >/dev/null
lab-attach.sh --pane "$shell_view" "$L" >/dev/null
tmux set-option -wt "$claude_view" @lab_window "$L"
tmux set-option -wt "$claude_view" @lab_window_checkout "$TMP/Widget"
tmux set-option -pt "$claude_view" @lab_claude 1
out=$(lab-claim.sh "$L" 265 2>/dev/null)
for view in "$claude_view" "$shell_view"; do wait_for test -s "$TMP/docker-clients/widget-$out.${view#%}"; done
typed() { tmux capture-pane -pJt "$1" | grep -c claude; }
ok "a docker claim reopens the split as a shell in the renamed lab, beside Claude" \
    "$(live_pane "$claude_view")|$(live_pane "$shell_view")|$(typed "$shell_view")|$(tmux display-message -pt "$claude_view" '#{window_name}|#{@lab_window}')" \
    "$out|0|off|$out|0|off|0|265-two-panes|$out"
tmux kill-window -t "$claude_view"

# A Coder rename ends the workspace's clients too.
task_file N266-coder-panes
L=$(lab-new.sh coder 2>/dev/null)
client="until [ -f '$TMP/coder-renamed' ]; do sleep 0.02; done"
claude_view=$(tmux new-window -d -P -F '#{pane_id}' "$client")
shell_view=$(tmux split-window -d -t "$claude_view" -P -F '#{pane_id}' "$client")
for view in "$claude_view" "$shell_view"; do
    tmux set-option -pt "$view" @lab "$L"
    tmux set-option -pt "$view" @lab_checkout "$TMP/Widget"
    tmux set-option -pt "$view" @backend coder
done
tmux set-option -wt "$claude_view" @lab_window "$L"
tmux set-option -wt "$claude_view" @lab_window_checkout "$TMP/Widget"
tmux set-option -pt "$claude_view" @lab_claude 1
out=$(CODER_LIST="[{\"name\":\"widget-$L\"},{\"name\":\"widget-clab-266-abandoned\"}]" lab-claim.sh "$L" 266 2>/dev/null); rc=$?
ok "a rejected coder claim leaves both panes running, remain-on-exit as it was" \
    "$rc|$out|$(live_pane "$claude_view")|$(live_pane "$shell_view")" "1||$L|0|off|$L|0|off"
out=$(CODER_CLIENT=$claude_view CODER_POPUP_CWD="$TMP/remote" lab-claim.sh "$L" 266 2>"$TMP/err")
ok "a coder claim brings back both panes its rename ended" \
    "$out|$(live_pane "$claude_view")|$(live_pane "$shell_view")" \
    "clab-266-coder-panes|clab-266-coder-panes|0|off|clab-266-coder-panes|0|off"
tmux kill-window -t "$claude_view"

# A Claude pane given up ends its window's claim to the lab.
L=$(lab-new.sh host 2>/dev/null)
other_lab=$(lab-new.sh host 2>/dev/null)
claude_view=$(tmux new-window -d -P -F '#{pane_id}')
claim_window() {
    tmux set-option -wt "$claude_view" @lab_window "$L"
    tmux set-option -wt "$claude_view" @lab_window_checkout "$TMP/Widget"
    tmux set-option -pt "$claude_view" @lab_claude 1
}
window_tags() { tmux display-message -pt "$claude_view" '#{@lab_window}|#{@lab_window_checkout}|#{@lab_claude}'; }
claim_window
lab-attach.sh --pane "$claude_view" "$L" >/dev/null
ok "reattaching the lab keeps its window" "$(window_tags)" "$L|$TMP/Widget|1"
lab-attach.sh --pane "$claude_view" "$other_lab" >/dev/null
ok "another lab in the Claude pane takes the window from the first" "$(window_tags)" "||"
claim_window
lab-release.sh --pane "$claude_view" >/dev/null
ok "releasing the Claude pane gives the window up" "$(window_tags)" "||"
claim_window
tmux set-option -pu -t "$claude_view" @lab_claude
# A failed window listing is not "no popup".
mkdir -p "$TMP/no-windows"
printf '#!/bin/sh\n[ "$1" != list-windows ] || exit 1\nexec %q "$@"\n' "$(command -v tmux)" > "$TMP/no-windows/tmux"
chmod +x "$TMP/no-windows/tmux"
lab-attach.sh --pane "$claude_view" "$L" >/dev/null
err=$(PATH="$TMP/no-windows:$PATH" lab-drop.sh --force "$L" 2>&1 >/dev/null); rc=$?
ok "a drop says when it cannot list windows, and destroys nothing" \
    "$rc|$err|$(yn test -d "$TMP/Widget-$L")" "4|lab-drop: cannot list tmux windows|y"
err=$(PATH="$TMP/no-windows:$PATH" lab-claim.sh "$L" 267 2>&1 >/dev/null); rc=$?
ok "a claim says when it cannot list windows" "$rc|$err" "1|lab-claim: cannot list tmux windows"
lab-drop.sh --force "$L" >/dev/null
ok "a drop ends the window's claim even with its Claude pane gone" "$(window_tags)" "||"
lab-drop.sh --force "$other_lab" >/dev/null
tmux kill-window -t "$claude_view"

# Claim a hidden lab while its split is running, then drop the claimed lab.
task_file N264-keep-the-split
kept_lab=$(lab-new.sh host 2>/dev/null)
kept=$(tmux new-session -ds kept -n "$kept_lab" -P -F '#{window_id}' -c "$TMP/Widget-$kept_lab" 'sleep 300')
tmux set-option -t kept @lab_hidden 1
tmux set-option -wt "$kept" @lab_window "$kept_lab"
tmux set-option -wt "$kept" @lab_window_checkout "$TMP/Widget"
kept_claude=$(tmux display-message -pt "$kept" '#{pane_id}')
tmux set-option -pt "$kept_claude" @lab_claude 1
kept_split=$(tmux split-window -hd -t "$kept" -c "$TMP/Widget-$kept_lab" -P -F '#{pane_id}' 'sleep 300')
for view in "$kept_claude" "$kept_split"; do
    tmux set-option -pt "$view" @lab "$kept_lab"
    tmux set-option -pt "$view" @lab_checkout "$TMP/Widget"
    tmux set-option -pt "$view" @backend host
done
kept_pids=$(tmux list-panes -t "$kept" -F '#{pane_pid}')
out=$(lab-claim.sh "$kept_lab" 264)
ok "claim updates the hidden window and both pane tags without restarting either process" \
    "$?|$out|$(tmux display-message -pt "$kept" '#{window_name}|#{@lab_window}|#{@lab_window_checkout}')|$(pane_tags "$kept_claude")|$(pane_tags "$kept_split")|$(tmux list-panes -t "$kept" -F '#{pane_pid}')" \
    "0|hlab-264-keep-the-split|264-keep-the|hlab-264-keep-the-split|$TMP/Widget|hlab-264-keep-the-split|$TMP/Widget|hlab-264-keep-the-split|$TMP/Widget|$kept_pids"
rm -f "$HOME/cleanup"
lab-drop.sh --force "$out" >/dev/null
drop_rc=$?
kept_cleanup() { [[ $(wc -l < "$HOME/cleanup") == 2 ]]; }
wait_for kept_cleanup
ok "drop removes the hidden session and schedules cleanup for both lab panes" \
    "$drop_rc|$(yn tmux has-session -t kept)|$(yn test -d "$TMP/Widget-$out")|$(cleanup_log | sort)" \
    "$(printf '0|n|n|%s|widget|%s|%s\n%s|widget|%s|%s' "$TMP/Widget" "$out" "$kept_claude" "$TMP/Widget" "$out" "$kept_split")"

# Typed in a recipe's pane there, which carries no lab tag, the drop outlives its pane.
self_lab=$(lab-new.sh host 2>/dev/null)
kept=$(tmux new-session -ds kept -P -F '#{window_id}' -c "$TMP/Widget-$self_lab" 'sleep 300')
tmux set-option -t kept @lab_hidden 1
tmux set-option -wt "$kept" @lab_window "$self_lab"
tmux set-option -wt "$kept" @lab_window_checkout "$TMP/Widget"
tmux split-window -d -t "$kept" -c "$TMP/Widget" -e "PATH=$PATH" "lab-drop.sh --force $self_lab"
self_dropped() { [ ! -d "$TMP/Widget-$self_lab" ] && ! tmux has-session -t kept 2>/dev/null; }
wait_for self_dropped
ok "a drop from an untagged pane of the hidden window finishes" "$(yn self_dropped)" y

report
