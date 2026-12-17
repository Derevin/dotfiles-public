#!/usr/bin/env bash
# cc-sessions against a private tmux server: snapshot which pane runs which
# Claude session, restart the server, restore. A `sleep` stands in for each
# Claude process, registered the way Claude registers itself; a stub `claude`
# logs what restore typed.
#
# Safety: HOME, CLAUDE_CONFIG_DIR, XDG_STATE_HOME and TMUX_TMPDIR all point into
# the temp dir, and TMUX is unset, so nothing reaches the user's server or state.
#
# Usage: test-cc-sessions.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test cc-sessions snapshot, restore and open against a private tmux server."
    echo "Usage: test-cc-sessions.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }
[ -d /proc/self ] || { echo "no /proc — skipping"; exit 0; }

CC="$SCRIPT_DIR/../tmux/cc-sessions"
TMP=$(mktemp -d)
cleanup() {
    tmux kill-server >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT

export TMUX_TMPDIR="$TMP/tmux" HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
export CLAUDE_CONFIG_DIR="$HOME/.claude"
unset TMUX TMUX_PANE CC_SESSIONS_CLAUDE
mkdir -p "$TMUX_TMPDIR" "$CLAUDE_CONFIG_DIR/sessions" "$TMP/bin"

export CLAUDE_STUB_LOG="$TMP/claude.log"
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "${CLAUDE_LABEL:-}" "$*" >> "$CLAUDE_STUB_LOG"
STUB
chmod +x "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH"

wait_for() {
    local i
    for i in $(seq 1 50); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}
yn() { if "$@" >/dev/null 2>&1; then echo y; else echo n; fi; }

# transcript <id> <cwd> <title> — a session Claude would have left behind.
transcript() {
    local dir="$CLAUDE_CONFIG_DIR/projects/${2//[^a-zA-Z0-9]/-}"
    mkdir -p "$dir" "$2"
    printf '{"type":"user","cwd":"%s","gitBranch":"main","sessionId":"%s"}\n' "$2" "$1" > "$dir/$1.jsonl"
    printf '{"type":"ai-title","aiTitle":"%s"}\n' "$3" >> "$dir/$1.jsonl"
}

# fake_claude <pane> <id> <cwd> [label] — turn the pane into a "Claude" running
# session <id>, and register it as Claude does.
fake_claude() {
    local pid
    tmux respawn-pane -k -t "$1" -c "$3" ${4:+-e "CLAUDE_LABEL=$4"} 'exec sleep 300'
    pid=$(tmux display-message -t "$1" -p '#{pane_pid}')
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"interactive"}\n' "$pid" "$2" "$3" \
        > "$CLAUDE_CONFIG_DIR/sessions/$pid.json"
}

# in_tmux <pane> <cmd...> — run as if typed in that pane.
in_tmux() {
    local pane=$1; shift
    TMUX="$(tmux display-message -p '#{socket_path},#{pid},0')" TMUX_PANE=$pane "$@" </dev/null
}

S1=11111111-aaaa-4000-8000-000000000001
S2=22222222-aaaa-4000-8000-000000000002
S3=33333333-aaaa-4000-8000-000000000003
S4=44444444-aaaa-4000-8000-000000000004
transcript $S1 "$TMP/widget" "Fix the widget"
transcript $S2 "$TMP/Widget-hlab-tmp1" "Lab work"
transcript $S3 "$TMP/dotfiles" "Dotfiles chores"
transcript $S4 "$TMP/Widget-dlab-tmp2" "Docker lab work"
echo medium > "$CLAUDE_CONFIG_DIR/projects/${TMP//[^a-zA-Z0-9]/-}-widget/.effort"

# --- before the restart --------------------------------------------------------
# work: a named window, Claude on the left with its tags, a shell on the right.
# labs: a lab pane, launchpad.sh's to restore. dotfiles: a named window that the
# morning workspace rebuilds on its own.
tmux -f /dev/null new-session -d -s t -x 200 -y 50 -n work -c "$TMP"
tmux setw -t t:work automatic-rename off
W1=$(tmux display-message -t t:work -p '#{pane_id}')
W2=$(tmux split-window -h -t "$W1" -c "$TMP" -P -F '#{pane_id}')
tmux set-option -pt "$W1" @quadrant 2
tmux set-option -pt "$W1" @split-dir up
fake_claude "$W1" $S1 "$TMP/widget" widget-label
L1=$(tmux new-window -t t: -n labs -P -F '#{pane_id}')
tmux setw -t "$L1" automatic-rename off
tmux set-option -pt "$L1" @lab hlab-tmp1
fake_claude "$L1" $S2 "$TMP/Widget-hlab-tmp1"
D1=$(tmux new-window -t t: -n dotfiles -P -F '#{pane_id}')
tmux setw -t "$D1" automatic-rename off
fake_claude "$D1" $S3 "$TMP/dotfiles"

in_tmux "$W2" "$CC" snapshot
SNAP=$(ls "$XDG_STATE_HOME"/cc-sessions/snapshots/*.json 2>/dev/null)
pane_in_snap() { jq -r --arg s "$1" '.windows[].panes[] | select(.session_id == $s) | '"$2" "$SNAP"; }
ok "snapshot written" "$(yn test -f "$SNAP")" y
ok "snapshot ties the pane to its session" "$(pane_in_snap $S1 .pane_id)" "$W1"
ok "snapshot keeps the pane's tags" "$(pane_in_snap $S1 '"\(.quadrant) \(.["split-dir"])"')" "2 up"
ok "snapshot keeps the label" "$(pane_in_snap $S1 .label)" widget-label
ok "snapshot marks the lab pane" "$(pane_in_snap $S2 .lab)" hlab-tmp1

NEXT=$(in_tmux "$W2" "$CC" next)
ok "next leaves the lab window to launchpad" "$(yn grep -q 'labs: holds a lab' <<<"$NEXT")" y
ok "next lists the work window" "$(yn grep -q 'Fix the widget' <<<"$NEXT")" y

# --- the restart ---------------------------------------------------------------
tmux kill-server
rm -f "$CLAUDE_CONFIG_DIR"/sessions/*.json
tmux -f /dev/null new-session -d -s t -x 200 -y 50 -n dotfiles -c "$TMP"
tmux setw -t t:dotfiles automatic-rename off
HERE=$(tmux display-message -t t:dotfiles -p '#{pane_id}')

OUT=$(in_tmux "$HERE" "$CC" restore 2>&1)
count() { tmux list-windows -t t: -F '#{window_name}' | grep -cx "$1"; }
ok "restore reopens the work window" "$(count work)" 1
ok "restore keeps its two panes" "$(tmux list-panes -t t:work -F x 2>/dev/null | wc -l)" 2
ok "restore leaves the lab window to launchpad" "$(count labs)" 0
ok "restore says why the lab window stayed closed" "$(yn grep -q 'labs: holds a lab' <<<"$OUT")" y
ok "restore leaves an open named window alone" "$(count dotfiles)" 1
ok "restore resumes at the label and recorded effort" \
    "$(wait_for grep -q $S1 "$CLAUDE_STUB_LOG"; grep $S1 "$CLAUDE_STUB_LOG")" \
    "widget-label|--effort medium --resume $S1"
ok "restore resumes nothing else" "$(wc -l < "$CLAUDE_STUB_LOG")" 1
CL=$(tmux list-panes -t t:work -F '#{pane_id} #{@quadrant} #{@split-dir}' | awk '$2 == 2 {print $3}')
ok "restore puts the tags back" "$CL" up

# --- open ----------------------------------------------------------------------
OPEN=$(in_tmux "$HERE" "$CC" open ${S4:0:8} 2>&1)
ok "open refuses a docker lab's session" "$(yn grep -q 'belongs to lab dlab-tmp2' <<<"$OPEN")" y
ok "open opens no window for it" "$(tmux list-windows -t t: -F x | wc -l)" 2

LIST=$("$CC" list --json)
ok "list finds the sessions" "$(jq -r '.[].title' <<<"$LIST" | sort | tr '\n' ',')" \
    "Docker lab work,Dotfiles chores,Fix the widget,Lab work,"

report
