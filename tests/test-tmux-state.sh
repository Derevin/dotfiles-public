#!/usr/bin/env bash
set -uo pipefail

if [[ ${1:-} == --help ]]; then
    echo "Test tmux snapshots and replay in a private server."
    echo "Usage: test-tmux-state.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
STATE="$SCRIPT_DIR/../tmux/tmux-state.sh"
[[ -d /proc/self ]] && command -v tmux >/dev/null && command -v jq >/dev/null || exit 0

TMP=$(mktemp -d)
export TMUX_TMPDIR="$TMP/tmux" HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
unset TMUX TMUX_PANE DOTFILES_AUTOGO
mkdir -p "$TMUX_TMPDIR" "$HOME/.claude/sessions" "$TMP/bin" "$TMP/a repo" "$TMP/b"
trap 'tmux -L foreign kill-server 2>/dev/null; tmux kill-server 2>/dev/null; rm -rf "$TMP"' EXIT
export PATH="$TMP/bin:$PATH" CALLS="$TMP/calls"
: > "$CALLS"

cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf 'claude|%s|%s|%s\n' "$PWD" "$CLAUDE_LABEL" "$*" >> "$CALLS"
STUB
cat > "$TMP/bin/claude-update.sh" <<'STUB'
#!/usr/bin/env bash
printf 'gate|%s|%s\n' "$PWD" "$*" >> "$CALLS"
until [[ -f $CALLS.release ]]; do sleep 0.05; done
STUB
cat > "$TMP/bin/sync.sh" <<'STUB'
#!/usr/bin/env bash
printf 'syncgate|%s|%s\n' "$PWD" "$*" >> "$CALLS"
until [[ -f $CALLS.sync-release ]]; do sleep 0.05; done
STUB
cat > "$TMP/bin/lab-attach.sh" <<'STUB'
#!/usr/bin/env bash
printf 'lab-attach|%s|%s|%s|%s\n' "$TMUX_PANE" "$*" "$PWD" "${LAB_PROJECT_OVERRIDE:-}" >> "$CALLS"
STUB
cat > "$TMP/bin/find-project.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${PWD##*/}"
STUB
cat > "$TMP/bin/taskania" <<'STUB'
#!/usr/bin/env bash
printf 'taskania|%s|%s\n' "$PWD" "$*" >> "$CALLS"
STUB
cat > "$TMP/bin/game" <<'STUB'
#!/usr/bin/env bash
printf 'game|%s|%s\n' "$PWD" "${JUST_CALLER_PANE:-}" >> "$CALLS.game"
exec sleep 300
STUB
cat > "$TMP/bin/claude-fixture" <<'STUB'
#!/usr/bin/env bash
printf claude > "/proc/$$/comm"
export CLAUDE_LABEL='my label'
printf '{"session_id":"%s","cwd":"%s"}\n' "$1" "$PWD" | "$STATE" claude-start
printf '{"session_id":"%s","cwd":"%s"}\n' "$1" "$PWD" | "$STATE" claude-end
printf '{"session_id":"%s","cwd":"%s"}\n' "$2" "$PWD" | "$STATE" claude-start
# A nested Claude inherits the pane ID and can even register as interactive.
bash -c 'printf claude > "/proc/$$/comm"; printf "{\"session_id\":\"headless\",\"cwd\":\"%s\"}\n" "$PWD" | "$STATE" claude-start' </dev/null
touch "$CALLS.registered"
sleep 300
STUB
chmod +x "$TMP/bin/"*
export STATE

if [[ ! -x $STATE ]]; then
    echo "Missing tmux-state.sh" >&2
    exit 1
fi

wait_for() {
    local attempt
    for attempt in {1..100}; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.05
    done
    return 1
}

in_pane() {
    local pane=$1
    shift
    TMUX=$(tmux display-message -t "$pane" -p '#{socket_path},#{pid},0') TMUX_PANE=$pane "$@"
}

server_stopped() { ! tmux display-message -p '#{pid}'; }
stop_server() { tmux kill-server && wait_for server_stopped; }

ln -s "$SCRIPT_DIR/../bash/.bashrc" "$HOME/.bashrc"
ln -s "$SCRIPT_DIR/../bash/.bash_profile" "$HOME/.bash_profile"
mkdir -p "$HOME/.local/bin"
ln -s "$STATE" "$HOME/.local/bin/tmux-state.sh"
sed -n '/^# Pass this server/,/^# === Direct/p' "$SCRIPT_DIR/../tmux/.tmux.conf" > "$TMP/hooks.conf"
tmux -f /dev/null new-session -ds old -x 120 -y 40 -n work -c "$TMP/b" bash
p1=$(tmux display-message -t old:work -p '#{pane_id}')
p2=$(tmux split-window -hb -t "$p1" -l 42 -c "$TMP/a repo" -P -F '#{pane_id}')
p3=$(tmux split-window -v -t "$p1" -c "$TMP/b" -P -F '#{pane_id}')
sync=$(tmux split-window -vb -l 3 -t "$p2" -P -F '#{pane_id}')
tmux set-option -pt "$sync" remain-on-exit failed
tmux set-option -pt "$p2" @split-dir up
tmux set-option -pt "$p2" @unclosable 1
tmux set-option -pt "$p3" @restore 'taskania --watch --with dotfiles'
tmux set-option -pt "$p1" @just_caller "$p2"

quadrant=$(tmux new-window -d -n labs -c "$TMP/b" -P -F '#{pane_id}')
tmux set-option -pt "$quadrant" @quadrant 1
auto=$(tmux new-session -ds other -P -F '#{pane_id}' -c "$TMP/b")
existing=$(tmux new-window -dt old: -n existing -c "$TMP/b" -P -F '#{window_id} #{pane_id} #{pane_pid}' 'exec sleep 300')
read -r existing_window existing_pane existing_pid <<< "$existing"
read -r stat < "/proc/$existing_pid/stat"
read -ra fields <<< "${stat##*) }"
jq -n --argjson pid "$existing_pid" --arg start "${fields[19]}" --arg cwd "$TMP/b" \
    --arg tmux "old:$existing_window.$existing_pane" \
    '{kind: "interactive", $pid, procStart: $start, $cwd, $tmux, sessionId: "already-running"}' \
    > "$HOME/.claude/sessions/$existing_pid.json"
tmux source-file "$TMP/hooks.conf"
tmux set-option -pt "$auto" @test 'spaces "and"\;'
record_dir="$XDG_STATE_HOME/tmux-state"
record_has_tag() {
    jq -e --arg pane "$auto" 'any(.windows[].panes[]; .id == $pane and .tags["@test"] == "spaces \"and\";")' \
        "$record_dir/"*.json
}
wait_for record_has_tag
ok "tmux tag changes trigger snapshots" "$?" 0
ok "first snapshot finds a live Claude from before hook installation" \
    "$(jq -r '.windows[].panes[].claude.id // empty' "$record_dir/"*.json)" already-running
tmux kill-window -t "$existing_window"
record_dropped_window() {
    jq -e 'all(.windows[]; .name != "existing")' "$record_dir/"*.json
}
wait_for record_dropped_window
ok "closed windows drop out of the record" "$?" 0

recorded_active() { jq -r '.windows[] | select(.active) | .name' "$record_dir/"*.json; }
record_is_active() { [[ $(recorded_active) == "$1" ]]; }
# Attaching makes "old" the most recently used session. tmux keeps that time in
# whole seconds, so move past the one that created "other".
sleep 1.1
tmux -C attach-session -t old </dev/null >/dev/null
in_pane "$p1" "$STATE" snapshot
ok "the active window comes from the most recently used session" "$(recorded_active)" work
tmux select-window -t old:labs
wait_for record_is_active labs
ok "switching windows updates the recorded active window" "$(recorded_active)" labs

old_id=11111111-aaaa-4000-8000-000000000001
id=22222222-aaaa-4000-8000-000000000002
stray_id=33333333-aaaa-4000-8000-000000000003
stray=$(tmux split-window -hd -t "$p3" -c "$TMP/b" -P -F '#{pane_id}')
tmux set-option -pt "$stray" @lab hlab-stray
tmux set-option -pt "$stray" @lab_checkout "$TMP/a repo"
tmux set-option -pt "$stray" @backend host
tmux send-keys -t "$stray" "CALLS='$TMP/stray-calls' claude-fixture $old_id $stray_id" Enter
wait_for test -f "$TMP/stray-calls.registered" || exit 1
mkdir -p "$HOME/.claude/projects/${TMP//[^a-zA-Z0-9]/-}-a-repo"
echo medium > "$HOME/.claude/projects/${TMP//[^a-zA-Z0-9]/-}-a-repo/.effort"
tmux send-keys -t "$p2" "claude-fixture $old_id $id" Enter
wait_for test -f "$CALLS.registered" || exit 1
tmux send-keys -t "$p1" -l "cd '$TMP/a repo'"
tmux send-keys -t "$p1" Enter
record_has_cwd() {
    jq -e --arg pane "$p1" --arg cwd "$TMP/a repo" \
        'any(.windows[].panes[]; .id == $pane and .cwd == $cwd)' "$record_dir/"*.json
}
wait_for record_has_cwd
ok "shell cd updates the recorded cwd" "$?" 0
in_pane "$p1" "$STATE" show >/dev/null 2>&1 && current_rc=0 || current_rc=$?
ok "same-server record is ineligible" "$current_rc" 3
original_record=("$record_dir/"*.json)

# Still running when the server dies, as it is when WSL stops.
tmux send-keys -t "$p1" "JUST_CALLER_PANE='$p2' game" Enter
wait_for test -s "$CALLS.game" || exit 1

stop_server || exit 1
echo 'echo from another pane' >> "$HOME/.bash_history"
tmux -f /dev/null new-session -ds new -x 120 -y 40 -n here
here=$(tmux display-message -t new:here -p '#{pane_id}')
plan=$(in_pane "$here" "$STATE" restore --dry-run)
ok "preview includes the resumed id and a window from the other session" \
    "$(printf '%s\n' "$plan" | awk -v id="$id" 'index($0,id) {id_seen=1} /auto/ {auto=1} END {print id_seen+auto}')" 2
ok "preview omits the Claude in a stray lab pane" "$(grep -Fc "$stray_id" <<< "$plan")" 0
ok "preview lists the stray lab for reattach" "$(grep -c 'lab hlab-stray$' <<< "$plan")" 1
ok "dry run leaves the new server alone" "$(tmux list-windows | wc -l)" 1

# Go holds its pane this way before replaying, which keeps it out of the record.
tmux set-option -pt "$here" remain-on-exit failed
in_pane "$here" "$STATE" restore --after-update 12345 || exit 1
ok "replay keeps focus and lines up the recorded active window behind it" \
    "$(tmux list-windows -F '#{?window_active,active #{window_name},#{?window_last_flag,last #{window_name},}}' | sed '/^$/d')" \
    $'active here\nlast labs'
gates_started() { [[ $(grep -c '^gate|' "$CALLS") -ge 2 && $(grep -c '^syncgate|' "$CALLS") -ge 1 ]]; }
wait_for gates_started || exit 1
ok "Claude launches wait for the host update and lab attaches for sync" \
    "$(cut -d'|' -f1 "$CALLS" | sort -u)" $'gate\nsyncgate'
ok "lab attach waits for the sync that go started" \
    "$(grep '^syncgate|' "$CALLS")" "syncgate|$TMP/b|--wait 12345"
ok "restored topology skips the dispatch pane and keeps the labs window" \
    "$(tmux list-windows -F '#{window_panes} #{automatic-rename}')" $'1 0\n4 0\n1 0\n1 1'
ok "the labs window keeps its quadrant" "$(tmux list-panes -t new:labs -F '#{@quadrant}')" 1
ok "no pane is tagged as an attached lab before its attach" \
    "$(tmux list-panes -a -F '#{@lab}#{@lab_checkout}#{@backend}' | sed '/^$/d')" ''
new_claude=$(tmux list-panes -t new:work -F '#{pane_id} #{pane_left} #{pane_top}' | awk '$2==0 && $3==0 {print $1}')
ok "recorded Claude occupies the left side" "$(tmux display-message -t "$new_claude" -p '#{pane_width} #{pane_height}')" "42 40"
ok "both pane tags survive" \
    "$(tmux display-message -t "$new_claude" -p '#{@split-dir} #{@unclosable}')" 'up 1'
ok "the pane reference points to the new Claude pane" \
    "$(tmux list-panes -t new:work -F '#{@just_caller}' | sed '/^$/d')" "$new_claude"
ok "the right-side shell keeps its changed cwd" \
    "$(tmux list-panes -t new:work -F '#{?@just_caller,#{pane_current_path},} ' | sed '/^ $/d')" "$TMP/a repo "
ok "arbitrary tag survives" "$(tmux list-panes -a -F '#{@test}' | sed '/^$/d')" 'spaces "and";'

# Another shell's command is the newest one in the shared history.
recall() {
    local pane
    pane=$(tmux list-panes -s -t "$1" -F '#{?@just_caller,#{pane_id},}' | sed '/^$/d')
    : > "$CALLS.game"
    tmux send-keys -t "$pane" Up Enter
    wait_for test -s "$CALLS.game"
    cat "$CALLS.game"
}
ok "Up in a replayed pane recalls its own last command, without the old caller's pane id" \
    "$(recall new)" "game|$TMP/a repo|"
touch "$CALLS.sync-release"
wait_for grep -q '^lab-attach|' "$CALLS" || exit 1
ok "the stray lab reattaches from its recorded checkout and continues its conversation" \
    "$(awk -F'|' '/^lab-attach\|/ { split($3, a, " "); print ($2 == a[2]), a[1], a[3], a[4], $4, $5 }' "$CALLS")" \
    "1 --pane hlab-stray --continue $TMP/a repo a repo"

# A second interruption happens before Claude has a chance to register again.
stop_server || exit 1
rm -- "${original_record[@]}"
tmux -f /dev/null new-session -ds last -x 120 -y 40
here=$(tmux display-message -t last -p '#{pane_id}')
in_pane "$here" "$STATE" restore || exit 1
wait_for grep -q '^claude|' "$CALLS" || exit 1
wait_for grep -q '^taskania|' "$CALLS" || exit 1
ok "seed survives interruption and replays the exact session, cwd and effort" \
    "$(grep '^claude|' "$CALLS")" "claude|$TMP/a repo|my label|--effort medium --resume $id"
ok "taskania relaunches in its own cwd" \
    "$(grep '^taskania|' "$CALLS")" "taskania|$TMP/b|--watch --with dotfiles"
ok "a pane's history survives a second replay" "$(recall last)" "game|$TMP/a repo|"
ok "only the gated replay called the update wait" \
    "$(grep '^gate|' "$CALLS" | sort)" \
    "$(printf 'gate|%s|--wait-host 12345\n' "$TMP/a repo" "$TMP/b" | sort)"

# Hold the first snapshot after it reads the layout, then change the window
# and send a burst. Only one request should wait to read the newer layout.
REAL_TMUX=$(command -v tmux)
export REAL_TMUX
cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == list-windows && $2 == -a ]]; then
    table=$("$REAL_TMUX" "$@") || exit 1
    echo capture >> "$CALLS.captures"
    while [[ -f $CALLS.hold ]]; do sleep 0.05; done
    printf '%s\n' "$table"
else
    exec "$REAL_TMUX" "$@"
fi
STUB
chmod +x "$TMP/bin/tmux"
touch "$CALLS.hold" "$CALLS.completed"
TMUX_STATE_COALESCE=1 in_pane "$here" "$STATE" snapshot &
running_snapshot=$!
wait_for test -s "$CALLS.captures" || { rm -- "$CALLS.hold"; exit 1; }
tmux rename-window -t "$here" updated-during-snapshot
burst=()
for _ in {1..6}; do
    (TMUX_STATE_COALESCE=1 in_pane "$here" "$STATE" snapshot && echo done >> "$CALLS.completed") &
    burst+=("$!")
done
excess_exited() { [[ $(wc -l < "$CALLS.completed") == 5 ]]; }
wait_for excess_exited
ok "burst exits while one snapshot is running and one is pending" "$?" 0
rm -- "$CALLS.hold"
wait "$running_snapshot"
for pid in "${burst[@]}"; do wait "$pid"; done
ok "the pending snapshot captures the latest state exactly once" \
    "$(wc -l < "$CALLS.captures") $(jq -rs '[.[].windows[].name | select(. == "updated-during-snapshot")] | length' "$record_dir/"*.json)" \
    '2 1'

# A second socket shares the state directory when it uses the same HOME.
same_socket_plan=$(in_pane "$here" "$STATE" show) || exit 1
tmux -L foreign -f /dev/null new-session -ds foreign -n foreign-window
foreign_tmux=$(tmux -L foreign display-message -t foreign -p '#{socket_path},#{pid},0')
foreign_pane=$(tmux -L foreign display-message -t foreign -p '#{pane_id}')
foreign_show_rc=0
TMUX="$foreign_tmux" TMUX_PANE=$foreign_pane "$STATE" show >/dev/null || foreign_show_rc=$?
ok "a socket with no history finds no record" "$foreign_show_rc" 3
TMUX="$foreign_tmux" TMUX_PANE=$foreign_pane "$STATE" snapshot || exit 1
tmux -L foreign kill-server
ok "a newer record on another socket leaves the replay plan alone" \
    "$(in_pane "$here" "$STATE" restore --dry-run)" "$same_socket_plan"

tmux kill-window -t "$here"
ok "after an interrupted replay, closing the invoking window lands on the active one" \
    "$(tmux display-message -t last: -p '#{window_name}')" labs

# A hidden lab round-trips independently of the invoking session.
stop_server || exit 1
export XDG_STATE_HOME="$TMP/hidden-state"
record_dir="$XDG_STATE_HOME/tmux-state"
tmux -f /dev/null new-session -ds ordinary -n normal -x 120 -y 40
regular=$(tmux display-message -t ordinary: -p '#{pane_id}')
tmux -C attach-session -t ordinary </dev/null >/dev/null
sleep 1.1
tmux new-session -ds kept -n kept-lab -x 81 -y 60
tmux set-option -t kept @lab_hidden 1
hidden_claude=$(tmux display-message -t kept: -p '#{pane_id}')
hidden_shell=$(tmux split-window -hd -l 30 -t "$hidden_claude" -c "$TMP/a repo" -P -F '#{pane_id}')
# More rows of panes than a default-sized session has room for.
for _ in {1..7}; do
    tmux split-window -d -t "$hidden_shell" || exit 1
    tmux select-layout -t "$hidden_shell" even-vertical
done
kept_layout=$(tmux list-panes -t kept: -F '#{pane_left} #{pane_top} #{pane_width} #{pane_height}')
# Opened from inside the popup, and still there when the server went.
tmux new-window -dt kept: -n from-popup
tmux new-session -ds singleton -n solo-lab
tmux set-option -t singleton @lab_hidden 1
solo=$(tmux display-message -t singleton: -p '#{pane_id}')
tmux new-window -dt ordinary: -n lab-window
lab_claude=$(tmux display-message -t ordinary:lab-window -p '#{pane_id}')
lab_shell=$(tmux split-window -hd -t "$lab_claude" -c "$TMP/a repo" -P -F '#{pane_id}')
for entry in "$hidden_claude" "$solo" "$lab_claude"; do
    tmux set-option -wt "$entry" @lab_window hlab-tmp1
    tmux set-option -wt "$entry" @lab_window_checkout "$TMP/a repo"
    tmux set-option -pt "$entry" @lab_claude 1
done
docker_shell=$(tmux split-window -d -t "$lab_shell" -c "$TMP/a repo" -P -F '#{pane_id}')
for entry in "$hidden_claude" "$solo" "$lab_claude" "$lab_shell" "$docker_shell"; do
    tmux set-option -pt "$entry" @lab hlab-tmp1
    tmux set-option -pt "$entry" @lab_checkout "$TMP/a repo"
    tmux set-option -pt "$entry" @backend host
done
tmux set-option -pt "$docker_shell" @lab dlab-tmp1
tmux set-option -pt "$docker_shell" @backend docker
tmux -C attach-session -t kept </dev/null >/dev/null
: > "$CALLS.game"
tmux send-keys -t "$hidden_shell" game Enter
wait_for test -s "$CALLS.game" || exit 1
in_pane "$regular" "$STATE" snapshot || exit 1
ok "hidden sessions don't win active-window ranking" "$(recorded_active)" normal
saved_record=$(cat "$record_dir/"*.json)
tmux kill-session -t ordinary
in_pane "$hidden_shell" "$STATE" snapshot || exit 1
ok "snapshot with only hidden sessions keeps the ordinary windows" "$(cat "$record_dir/"*.json)" "$saved_record"
stop_server || exit 1
cat > "$TMP/bin/lab-shell" <<'STUB'
#!/usr/bin/env bash
# The real one starts in the lab's root, then runs the command it is given.
cd / && eval "${2%%&& exec*}"
printf 'lab-shell|%s|%s|%s|%s\n' "$TMUX_PANE" "$1" "$LAB_PROJECT_OVERRIDE" "$PWD" >> "$CALLS"
STUB
chmod +x "$TMP/bin/lab-shell"
: > "$CALLS"
tmux -f /dev/null new-session -ds replay -n invoke -x 120 -y 40
invoker=$(tmux display-message -t replay: -p '#{pane_id}')
ok "the plan leaves out a Claude-only popup, as the replay does" \
    "$(in_pane "$invoker" "$STATE" restore --dry-run | grep -cE '^(kept-lab|solo-lab)')" 1
in_pane "$invoker" "$STATE" restore --after-update 42
ok "kept windows restore out of the invoking session, and Claude-only popups are skipped" \
    "$(tmux list-windows -at replay -F '#{window_name}|#{@lab_hidden}' | sort)" \
    $'from-popup|\ninvoke|\nkept-lab|1\nlab-window|\nnormal|'
ok "replayed lab windows keep the tags Enter and Shift+Enter find them by" \
    "$(tmux list-windows -a -F '#{window_name}|#{@lab_window}|#{@lab_window_checkout}' | grep -v '||$' | sort)" \
    "kept-lab|hlab-tmp1|$TMP/a repo"$'\n'"lab-window|hlab-tmp1|$TMP/a repo"
kept=$(tmux list-windows -a -F '#{?@lab_hidden,#{session_id},}' | sed '/^$/d' | head -1)
if [ -n "$kept" ]; then
    ok "replay preserves popup layout and Claude's placeholder" \
    "$(tmux list-panes -t "$kept:" -F '#{pane_left} #{pane_top} #{pane_width} #{pane_height}')|$(tmux list-panes -t "$kept:" -F '#{?@lab_claude,#{pane_current_command} #{@lab} #{@lab_checkout} #{@backend},}' | sed '/^$/d')" \
    "$kept_layout|sleep hlab-tmp1 $TMP/a repo host"
    shell=$(tmux list-panes -t "$kept:" -F '#{?@lab_claude,,#{pane_id}}' | sed '/^$/d' | head -1)
    : > "$CALLS.game"
    tmux send-keys -t "$shell" Up Enter
    wait_for test -s "$CALLS.game"
    ok "a hidden shell restores its cwd and per-pane history" "$(cat "$CALLS.game")" "game|$TMP/a repo|"
else
    ok "the retained popup comes back hidden" "" "hidden session"
fi
wait_for grep -q '^lab-shell|.*|dlab-tmp1|' "$CALLS"
wait_for grep -q '^lab-shell|.*|hlab-tmp1|' "$CALLS"
ok "a Docker split replays as a bare lab shell, with no host command" \
    "$(grep '^lab-shell|.*|dlab-tmp1|' "$CALLS" | cut -d'|' -f3,4,5)" "dlab-tmp1|a repo|/"
ok "an ordinary lab window replays one Claude and a lab shell from the recorded project, in its own directory" \
    "$(grep '^lab-attach|' "$CALLS" | wc -l)|$(cut -d'|' -f1,3,4,5 < "$CALLS" | grep '^lab-shell|hlab')" \
    "1|lab-shell|hlab-tmp1|a repo|$TMP/a repo"

# lab-view-lib is found beside the script, so a broken tmux call fails the replay midway.
before=$(tmux list-windows -a -F '#{session_id} #{window_id}')
cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == set-option && $* == *lab-window* || $1 == select-window ]]; then exit 1; fi
exec "$REAL_TMUX" "$@"
STUB
in_pane "$invoker" "$STATE" restore 2>/dev/null
ok "a failed replay leaves no hidden session behind" \
    "$?|$(tmux list-windows -a -F '#{session_id} #{window_id}')" "1|$before"

report
