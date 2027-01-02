#!/usr/bin/env bash
# Runs the real lab-attach.sh against a tmux server of its own. TMUX_TMPDIR keeps
# every bare `tmux` on that server, those lab-attach.sh makes with TMUX cleared too.
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test Labania's view of a lab in a new tmux window, on a private tmux server."
    echo "Usage: test-lab-view-window.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }

TMP=$(mktemp -d)
export TMUX_TMPDIR="$TMP/tmux"
unset TMUX TMUX_PANE LAB_PROJECT_OVERRIDE JUST_CALLER_PANE
trap 'tmux kill-server >/dev/null 2>&1; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" XDG_RUNTIME_DIR="$TMP/run" FIXTURE="$TMP"
export LAB_CONF="$TMP/lab.conf" LAB_TASKS_ROOT="$TMP/tasks" LAB_SESSION_WAIT=1
export CLAUDE_STUB="$SCRIPT_DIR/claude-stub.sh" CLAUDE_STUB_DIR="$TMP/claude"
LAB=hlab-210-redesign-th
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR" "$CLAUDE_STUB_DIR" \
    "$TMP/bin" "$LAB_TASKS_ROOT/alpha/active" "$LAB_TASKS_ROOT/beta/active"
touch "$LAB_TASKS_ROOT/alpha/active/N210-other-project.md" \
    "$LAB_TASKS_ROOT/beta/active/N210-redesign-the-nexus.md"
# Real worktrees: the pane's lab-shell finds the project from its own directory.
for project in Alpha Beta; do
    git init -q "$TMP/$project"
    git -C "$TMP/$project" -c user.name=T -c user.email=t@t commit -q --allow-empty -m init
    for lab in "$LAB" hlab-tmp1; do
        git -C "$TMP/$project" worktree add -q "$TMP/$project-$lab" 2>/dev/null
    done
done
cat > "$LAB_CONF" <<CONF
LAB_ALPHA_CHECKOUT=$TMP/Alpha
LAB_BETA_CHECKOUT=$TMP/Beta
CONF
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
# Starting a session is the slow part: note which window is current meanwhile.
case "$1" in
    agents | attach | stop | respawn) ;;
    *) tmux display-message -pt main: '#{window_name}|#{session_windows}' > "$FIXTURE/during" ;;
esac
exec "$CLAUDE_STUB" "$@"
STUB
chmod +x "$TMP/bin/claude"
stub_chrt "$TMP/bin"
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:/usr/bin:/bin"

wait_for() {
    for _ in {1..100}; do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.1
    done
    return 1
}

cd "$TMP/Alpha" || exit 1
tmux -f /dev/null new-session -d -s main -n labania -x 90 -y 30 'bash --norc'
tmux set-option -g default-command 'bash --norc'
CALLER=$(tmux display-message -pt main: '#{pane_id}')
# The session a bare tmux call falls back to is the newest one.
tmux new-session -d -s other -n elsewhere 'bash --norc'
SERVER=$(tmux display-message -p '#{socket_path},#{pid},0')

view() {
    rc=0
    rm -f "$TMP/during"
    TMUX=$SERVER TMUX_PANE=$CALLER lab-view-window.sh "$@" > "$TMP/out" 2> "$TMP/err" || rc=$?
}
windows() { tmux list-windows -t "$1" -F '#{window_name}|#{window_active}|#{window_panes}'; }
option() { tmux show-options "$1" -t main: "$2" 2>/dev/null; }

rc=0
lab-view-window.sh "$LAB" 2> "$TMP/err" || rc=$?
ok "outside tmux refuses" "$rc|$(cat "$TMP/err")" '1|lab-view-window: must run inside tmux'
view
ok "a missing lab name reports usage" "$rc|$(cat "$TMP/err")" '2|usage: lab-view-window.sh <lab>'
TMUX=$SERVER TMUX_PANE=%99 lab-view-window.sh "$LAB" > /dev/null 2> "$TMP/err"
ok "a caller pane that is gone opens no window anywhere" \
    "$(cat "$TMP/err")|$(windows main)|$(windows other)" \
    "lab-view-window: no pane %99|labania|1|1|elsewhere|1|1"

LAB_PROJECT_OVERRIDE=beta view bad-name
ok "a resolution error opens no window" "$rc|$(cat "$TMP/err")|$(windows main)" \
    "1|lab: unknown backend for 'bad-name'|labania|1|1"
LAB_PROJECT_OVERRIDE=beta view hlab-tmp9
ok "a failed attach leaves the windows as they were and ends on its reason" \
    "$rc|$(tail -1 "$TMP/err")|$(windows main)|$(windows other)" \
    "1|lab: no worktree at $TMP/Beta-hlab-tmp9|labania|1|1|elsewhere|1|1"

# Alpha owns a namesake, and the caller stands in Alpha.
LAB_PROJECT_OVERRIDE=beta view "$LAB"
ok "the window becomes current in the caller's session, named by the task's number and first two words" \
    "$rc|$(windows main)|$(windows other)" \
    "$(printf '0|labania|0|1\n210-redesign-the|1|1|elsewhere|1|1')"
ok "the window keeps its name whatever runs in it" \
    "$(tmux display-message -pt main: '#{window_name}|#{automatic-rename}')" "210-redesign-the|0"
ok "the caller's window stays current while the session starts" "$(cat "$TMP/during")" "labania|2"
ok "the pane is tagged as a view of the lab and is no launchpad quadrant" \
    "$(option -pv @lab)|$(option -pv @lab_checkout)|$(option -pv @backend)|$(option -pv @unclosable)|$(option -pv @quadrant)" \
    "$LAB|$TMP/Beta|host||"
ok "the window and its Claude pane are tagged for the popup to find" \
    "$(tmux display-message -pt main: '#{@lab_window}|#{@lab_window_checkout}|#{@lab_claude}')" "$LAB|$TMP/Beta|1"
session=$(jq -r 'last.id' "$CLAUDE_STUB_DIR/roster.json")
ok "the session starts in the overridden project" \
    "$(jq -r 'last.cwd' "$CLAUDE_STUB_DIR/roster.json")" "$TMP/Beta-$LAB"
wait_for grep -qx "attach|$session" "$CLAUDE_STUB_DIR/claude.log"
ok "the pane attaches the lab's session" \
    "$(grep -c "^attach|$session$" "$CLAUDE_STUB_DIR/claude.log")" "1"

pid=$(jq -r 'last.pid' "$CLAUDE_STUB_DIR/roster.json")
tmux select-window -t main:labania
LAB_PROJECT_OVERRIDE=beta view "$LAB"
ok "a lab window that is already open is selected, not doubled" "$rc|$(windows main)" \
    "$(printf '0|labania|0|1\n210-redesign-the|1|1')"
# Untagged, it is no lab window, so the next view opens one.
tmux set-option -wu -t main: @lab_window
LAB_PROJECT_OVERRIDE=beta view "$LAB"
ok "a running session is attached, not replaced" \
    "$rc|$(jq -r 'map("\(.id) \(.pid)") | join(",")' "$CLAUDE_STUB_DIR/roster.json")" "0|$session $pid"

tmux select-window -t main:labania
view hlab-tmp1
ok "an anonymous lab's window has its whole name" "$rc|$(windows main | tail -1)" "0|hlab-tmp1|1|1"

# Panes kept by a popup survive a Claude that won't open.
kept=$(tmux new-session -d -s kept -x 90 -y 30 -P -F '#{window_id}' 'sleep 300')
split=$(tmux split-window -d -t "$kept" -P -F '#{pane_id} #{pane_pid}' 'sleep 300')
tmux set-option -t kept @lab_hidden 1
tmux set-option -pt "$(tmux display-message -pt "$kept" '#{pane_id}')" @lab_claude 1
tmux set-option -wt "$kept" @lab_window hlab-tmp9
tmux set-option -wt "$kept" @lab_window_checkout "$TMP/Beta"
before=$(windows main)
LAB_PROJECT_OVERRIDE=beta view hlab-tmp9
ok "a failed attach puts a popup's kept panes back out of sight, still running" \
    "$rc|$(windows main)|$(tmux display-message -pt "$kept" '#{@lab_hidden}|#{window_panes}|#{@lab}')|$(tmux display-message -pt "${split% *}" '#{pane_pid}')" \
    "1|$before|1|2|hlab-tmp9|${split#* }"

report
