#!/usr/bin/env bash
# Exercise backend sessions with isolated homes and process fixtures.
set -uo pipefail

if [[ "${1:-}" == "--help" ]]; then
    echo "Test Docker and Coder lab sessions and pane cleanup."
    echo "Usage: test-lab-backend-sessions.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
source "$SCRIPT_DIR/../scripts/lab-lib.sh"

TMP=$(mktemp -d)
PIDS=()
cleanup() {
    if [ "${#PIDS[@]}" -ne 0 ]; then
        # Each is a setsid group leader, so its group holds any descendants. The
        # bare pid covers one that hasn't reached setsid yet.
        kill -KILL -- "${PIDS[@]}" "${PIDS[@]/#/-}" 2>/dev/null || true
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

export FIXTURE=$TMP CLAUDE_STUB="$SCRIPT_DIR/claude-stub.sh"
export XDG_RUNTIME_DIR="$TMP/run" XDG_STATE_HOME="$TMP/state" LAB_SESSION_WAIT=1
export LAB_CONF="$TMP/lab.conf" LAB_TASKS_ROOT="$TMP/tasks" LAB_PROJECT_OVERRIDE=widget
export TEST_HOST_PATH=$PATH HOME="$TMP/host"
unset TMUX TMUX_PANE CLAUDE_CONFIG_DIR
mkdir -p "$TMP"/{run,bin,backend-bin,host,checkout,checkout-dlab-tmp1,workspace} "$TMP/tasks/widget/active"
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"

cat > "$LAB_CONF" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/checkout
LAB_WIDGET_CONTAINER_PREFIX=widget-
CONF
printf '# A task\n' > "$LAB_TASKS_ROOT/widget/active/N238-a-task.md"

cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    send-keys) printf '%s\n' "$4" >> "$FIXTURE/keys" ;;
    display-message) [[ "${*: -1}" == *pane_height* ]] && echo '20 80' ;;
    *) exit 0 ;;
esac
STUB

cat > "$TMP/bin/backend" <<'STUB'
#!/usr/bin/env bash
backend=$1 workdir=$2
shift 2
export HOME="$FIXTURE/$backend" PATH="$FIXTURE/backend-bin"
if [ "$backend" = coder ]; then export CLAUDE_CONFIG_DIR="$HOME/custom claude"; fi
export CLAUDE_STUB_DIR="$HOME" CLAUDE_STUB_LOG="$HOME/claude.log"
cd "$workdir" && exec "$@"
STUB

cat > "$TMP/backend-bin/claude" <<'STUB'
#!/usr/bin/env bash
if [[ " $* " == *' --bg '* || ${1:-} == respawn ]]; then
    command -v idle-run.sh > "$HOME/prefix-at-launch"
fi
PATH=$TEST_HOST_PATH exec "$CLAUDE_STUB" "$@"
STUB
cat > "$TMP/backend-bin/mountpoint" <<'STUB'
#!/usr/bin/env bash
[ -f "$HOME/mount-${2##*/}" ]
STUB
export REAL_LN=$(command -v ln)
cat > "$TMP/backend-bin/ln" <<'STUB'
#!/usr/bin/env bash
if [ "${TEST_PREFIX_RACE:-}" = 1 ]; then "$REAL_LN" "$@" || exit 1; fi
exec "$REAL_LN" "$@"
STUB

cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    start) touch "$FIXTURE/started" ;;
    exec)
        shift
        [ -f "$FIXTURE/started" ] || exit 1
        workdir="$FIXTURE/checkout-dlab-tmp1"
        while [ $# -gt 0 ]; do
            case "$1" in
                -i|-t) shift ;;
                -e) shift 2 ;;
                -w) workdir=$2; shift 2 ;;
                *) break ;;
            esac
        done
        shift
        exec backend docker "$workdir" "$@"
        ;;
    *) exit 1 ;;
esac
STUB

cat > "$TMP/bin/ssh" <<'STUB'
#!/usr/bin/env bash
# lab-run's ControlMaster is already up. Route the slave into the fake workspace.
[ "$1" != -O ] || exit 0
cmd=${*: -1}
exec backend coder "$FIXTURE/workspace" bash -c "${cmd/cd \/workspace/cd \"$FIXTURE\/workspace\"}"
STUB
cat > "$TMP/bin/coder" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    list)
        printf 'list\n' >> "$FIXTURE/coder/queries"
        printf '[{"name":"%s"}]\n' "$(cat "$FIXTURE/coder/name")"
        ;;
    rename)
        [ "${CODER_RENAME_FAIL:-}" != 1 ] || exit 1
        printf '%s|%s\n' "$1" "$(jq -r 'any(.[]; .pid != null)' "$FIXTURE/coder/roster.json" 2>/dev/null)" >> "$FIXTURE/coder/lifecycle"
        printf '%s\n' "$3" > "$FIXTURE/coder/name"
        ;;
esac
STUB

chmod +x "$TMP/bin/"* "$TMP/backend-bin/"*
# The backend has neither jq nor direnv. Claude's test stub alone can use host jq.
for cmd in bash cat env grep mkdir readlink seq sleep; do
    ln -s "$(command -v "$cmd")" "$TMP/backend-bin/$cmd"
done
mkdir -p "$TMP"/{docker,coder}
mkdir -p "$TMP/docker/.claude" "$TMP/coder/custom claude"
SHIPPED=$(cd "$SCRIPT_DIR/../claude" && pwd -P)
ln -s "$SHIPPED/settings.json" "$TMP/docker/.claude/settings.json"
ln -s "$SHIPPED/settings.json" "$TMP/coder/custom claude/settings.json"
printf 'widget-clab-tmp1\n' > "$TMP/coder/name"
cd "$TMP/checkout" || exit 1

row() { jq -r "last | $2" "$TMP/$1/roster.json" 2>/dev/null; }
keys() { tail -1 "$TMP/keys"; }
attach() { lab-attach.sh --pane %9 "$@"; }

# A partial set of mounts is unsafe. Even an ordinary interactive launch can
# start the background supervisor unless agent view is disabled.
touch "$TMP/docker"/mount-{daemon,jobs}
attach dlab-tmp1 --continue
case "$(keys)" in
    'stty rows 20 cols 80; export CLAUDE_CODE_DISABLE_AGENT_VIEW=1; '*claude*--continue)
        legacy=pane-owned ;;
    *) legacy=$(keys) ;;
esac
ok "legacy Docker launch disables the supervisor and skips the roster" \
    "$legacy|$([ ! -e "$TMP/docker/roster.json" ] && echo untouched)" "pane-owned|untouched"
ok "legacy Docker gets the prefix before its pane-owned launch" \
    "$(readlink "$TMP/docker/.local/bin/idle-run.sh")" "$SHIPPED/idle-run.sh"
rm -f "$TMP/docker/.local/bin/idle-run.sh"

# A restart can leave transcripts without any roster. Put the effort and
# transcript only in the backend, where the launched command must expand PWD.
touch "$TMP/docker/mount-sessions"
DWT="$TMP/checkout-dlab-tmp1"
DPROJ=$(HOME="$TMP/docker" lab_claude_project_dir "$DWT")
mkdir -p "$DPROJ"
touch "$DPROJ/existing.jsonl" "$DWT/.envrc"
echo medium > "$DPROJ/.effort"
TEST_PREFIX_RACE=1 attach dlab-tmp1 --continue
DID=$(row docker .id)
ok "Docker resumes a transcript with no roster at the backend effort" \
    "$(row docker '.cwd + "|" + (.args | join(" "))')|$(keys)" \
    "$DWT|--effort medium --continue|stty rows 20 cols 80; claude attach $DID"
ok "Docker can resolve the prefix when launching the daemon" \
    "$(cat "$TMP/docker/prefix-at-launch")" "$TMP/docker/.local/bin/idle-run.sh"
attach dlab-tmp1 --continue
ok "a second Docker view reuses the backend session" \
    "$(jq length "$TMP/docker/roster.json" 2>/dev/null)|$(keys)" "1|stty rows 20 cols 80; claude attach $DID"
before=$(cat "$TMP/keys")
rc=0
CLAUDE_STUB_AGENTS_FAIL=1 attach dlab-tmp1 --continue >/dev/null 2>&1 || rc=$?
ok "a failed backend lookup leaves the view untouched" "$rc|$(cat "$TMP/keys")" "1|$before"

attach dlab-tmp1 'fresh prompt'
ok "a fresh Docker attach stops the prior session before launching a new one" \
    "$(jq -r 'map(.state) | join("|")' "$TMP/docker/roster.json" 2>/dev/null)|$(row docker '.args | last')" \
    'stopped|working|fresh prompt'

attach clab-tmp1 "prompt with 'quotes'"
CID=$(row coder .id)
CPROJ=$(HOME="$TMP/coder" lab_claude_project_dir "$TMP/workspace")
mkdir -p "$CPROJ"
touch "$CPROJ/$(row coder .sessionId).jsonl"
ok "Coder launches at the workspace cwd and attaches in its pane" \
    "$(row coder '.cwd + "|" + .name + "|" + (.args | last)')|$(keys)" \
    "$TMP/workspace|checkout-clab-tmp1|prompt with 'quotes'|stty rows 20 cols 80; claude attach $CID"
ok "Coder can resolve the prefix when launching the daemon" \
    "$(cat "$TMP/coder/prefix-at-launch")" "$TMP/coder/.local/bin/idle-run.sh"

: > "$TMP/coder/queries"
PINS="$HOME/.local/state/lab-pins/widget"
mkdir -p "$PINS"
touch "$PINS/clab-tmp1"
NEW=$(XDG_STATE_HOME='' lab-rename.sh clab-tmp1 238)
ok "Coder claim shares its list between duplicate and collision checks" \
    "$(wc -l < "$TMP/coder/queries")" 1
ok "Coder stops the session before renaming the workspace" \
    "$(head -1 "$TMP/coder/lifecycle")|$NEW" "rename|false|clab-238-a-task"
ok "Coder claim moves its pin" \
    "$([ -f "$PINS/$NEW" ] && [ ! -e "$PINS/clab-tmp1" ] && echo moved)" moved
attach "$NEW" --continue
ok "Coder claim copies the conversation under the claimed name and label" \
    "$(row coder '.name + "|" + .settings.env.CLAUDE_LABEL + "|" + (.args | last)')|$([ "$(row coder .id)" != "$CID" ] && echo copied)" \
    "checkout-clab-238-a-task|clab-238|--continue|copied"

printf 'widget-clab-tmp1\n' > "$TMP/coder/name"
rm -f "$PINS"/*
touch "$PINS/clab-tmp1"
rc=0
CODER_RENAME_FAIL=1 XDG_STATE_HOME='' lab-rename.sh clab-tmp1 238 >/dev/null 2>&1 || rc=$?
ok "a failed Coder rename keeps the pin at the old name" \
    "$rc|$([ -f "$PINS/clab-tmp1" ] && [ ! -e "$PINS/$NEW" ] && echo kept)" "1|kept"

rm -f "$TMP/coder/custom claude/settings.json" "$TMP/coder/.local/bin/idle-run.sh"
cp "$SHIPPED/settings.json" "$TMP/coder/custom claude/settings.json"
before=$(cat "$TMP/keys")
rc=0
err=$(attach "$NEW" --continue 2>&1) || rc=$?
ok "a backend with an active prefix and no install source reports why it cannot attach" \
    "$rc|$err|$(cat "$TMP/keys")" \
    "1|lab: idle-run.sh is missing in $NEW. Run the dotfiles installer in that lab.|$before"

mkdir -p "$TMP/coder/.local/bin"
cp "$SHIPPED/idle-run.sh" "$TMP/coder/.local/bin/idle-run.sh"
rc=0
err=$(attach "$NEW" --continue 2>&1) || rc=$?
ok "an installed prefix works with copied settings" "$rc|$err|$(keys)" \
    "0||stty rows 20 cols 80; claude attach $(row coder .id)"

rm "$TMP/coder/.local/bin/idle-run.sh"
printf '{}\n' > "$TMP/coder/custom claude/settings.json"
rc=0
err=$(attach "$NEW" --continue 2>&1) || rc=$?
ok "a backend without the prefix setting does not need the wrapper" "$rc|$err|$(keys)" \
    "0||stty rows 20 cols 80; claude attach $(row coder .id)"

rm "$TMP/coder/custom claude/settings.json"
rc=0
err=$(attach "$NEW" --continue 2>&1) || rc=$?
ok "a backend without a settings file can attach" "$rc|$err|$(keys)" \
    "0||stty rows 20 cols 80; claude attach $(row coder .id)"

# An attach can start a daemon with the pane tag. Its tagged worker and
# untagged intermediary both belong to the daemon; the tagged attach client
# and shell have to go. Only these test processes carry the generated tag.
#
# Cleanup spares anything below a Claude daemon, and this test may itself run
# below one, so each fixture is orphaned out of the test's process tree.
tag="%${BASHPID}$RANDOM"
orphan() { # <cmd...>: prints the pid. Call as $(orphan ...), whose exit orphans it.
    LAB_PANE_ID="$tag" setsid "$@" >/dev/null 2>&1 &
    echo "$!"
}
cat > "$TMP/daemon" <<'STUB'
#!/usr/bin/env bash
env -u LAB_PANE_ID bash -c 'LAB_PANE_ID=$1 sleep 60 & echo $! > "$FIXTURE/worker.pid"; wait' _ "$LAB_PANE_ID" &
wait
STUB
shell=$(orphan sleep 60)
client=$(orphan bash -c 'exec -a claude sleep 60')
adopted=$(orphan bash -c 'exec -a "claude bg-spare" sleep 60')
daemon=$(orphan bash "$TMP/daemon" daemon run)
PIDS+=("$daemon" "$shell" "$client" "$adopted")
for _ in $(seq 1 50); do
    [ -s "$TMP/worker.pid" ] && break
    sleep 0.02
done
read -r worker < "$TMP/worker.pid"

lab-cleanup.sh dlab-tmp1 "$tag"
# A killed orphan is a zombie until init reaps it: kill -0 still finds it, but
# its cmdline is empty.
alive() { grep -qa . "/proc/$1/cmdline" 2>/dev/null && echo alive || echo gone; }
ok "pane cleanup reaps the shell and client and skips the daemon and workers" \
    "$(alive "$shell")|$(alive "$client")|$(alive "$daemon")|$(alive "$worker")|$(alive "$adopted")" \
    'gone|gone|alive|alive|alive'

report
