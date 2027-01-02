#!/usr/bin/env bash
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test Labania's popup on a private tmux server with stubbed backends."
    echo "Usage: test-lab-view-popup.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
source "$SCRIPT_DIR/../scripts/lab-lib.sh"

REAL_TMUX=$(command -v tmux) || exit 0
REAL_JUST=$(command -v just) || exit 0
TMP=$(mktemp -d)
export REAL_TMUX
export MAIN_SOCKET="$TMP/main.sock" OUTER_SOCKET="$TMP/outer.sock" POPUP_SOCKET="$TMP/popup.sock"
trap 'for socket in "$OUTER_SOCKET" "$MAIN_SOCKET" "$POPUP_SOCKET"; do "$REAL_TMUX" -S "$socket" kill-server 2>/dev/null; done; rm -rf "$TMP"' EXIT
export FIXTURE=$TMP CLAUDE_STUB="$SCRIPT_DIR/claude-stub.sh"
export HOME="$TMP/home" XDG_RUNTIME_DIR="$TMP/run" TMUX_TMPDIR="$TMP/tmux"
export CLAUDE_STUB_DIR="$HOME" LAB_CONF="$TMP/lab.conf" LAB_TASKS_ROOT="$TMP/tasks"
export LAB_SESSION_WAIT=1
unset TMUX TMUX_PANE LAB_PROJECT_OVERRIDE
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR" "$TMP"/{bin,Alpha,Beta,workspace}
stub_chrt "$TMP/bin"
mkdir -p "$TMP"/{Alpha-hlab-tmp1,Alpha-hlab-tmp2,Beta-hlab-tmp1,alpha-dlab-tmp1,beta-dlab-tmp1,coder}
export PATH="$HOME/.local/bin:$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:/usr/bin:/bin"
cat > "$LAB_CONF" <<CONF
LAB_ALPHA_CHECKOUT=$TMP/Alpha
LAB_ALPHA_CONTAINER_PREFIX=alpha-
LAB_BETA_CHECKOUT=$TMP/Beta
LAB_BETA_CONTAINER_PREFIX=beta-
CONF

mkdir -p "$HOME/.local/bin"
ln -s "$SCRIPT_DIR/../tmux/.tmux-base.conf" "$HOME/.tmux-base.conf"
ln -s "$SCRIPT_DIR/../tmux/.tmux-popup.conf" "$HOME/.tmux-popup.conf"
for script in pane-split.sh close-pane.sh close-window.sh select-pane.sh zoom-dir.sh just.sh; do
    ln -s "$SCRIPT_DIR/../tmux/$script" "$HOME/.local/bin/$script"
done
for script in lab-lib.sh pane-lib.sh; do
    ln -s "$SCRIPT_DIR/../scripts/$script" "$HOME/.local/bin/$script"
done
ln -s "$SCRIPT_DIR/../tmux/lab-view-lib.sh" "$HOME/.local/bin/lab-view-lib.sh"
ln -s "$REAL_JUST" "$TMP/bin/just"
cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    -S) exec "$REAL_TMUX" "$@" ;;
    -L) [ "$2" = popup ] || exit 2; shift 2; socket=$POPUP_SOCKET ;;
    *) socket=${TMUX%%,*}; socket=${socket:-$MAIN_SOCKET} ;;
esac
if [ "$1" = display-popup ] && [ -n "${POPUP_FAIL:-}" ]; then
    echo 'popup client detached' >&2
    exit 2
fi
[ "$1" != display-popup ] || sleep "${POPUP_DELAY:-0}"
exec "$REAL_TMUX" -S "$socket" "$@"
STUB

cat > "$TMP/bin/stty" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    size) exec /bin/stty "$@" ;;
    rows) printf 'size|%s\n' "$*" >> "$FIXTURE/events"; exec /bin/stty "$@" ;;
    *) exit 2 ;;
esac
STUB

cat > "$TMP/bin/save-editor.sh" <<'STUB'
#!/usr/bin/env bash
printf 'saved|%s\n' "$1" >> "$FIXTURE/events"
STUB
cat > "$TMP/bin/fzf" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf '\nproject run\n'
STUB

cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
# Starting a session is the slow part, so it waits for the popup to be up.
await_popup() {
    for _ in {1..150}; do
        if tmux list-clients -F '#{@lab_hidden}' | grep -qx 1; then return; fi
        [ ! -f "$FIXTURE/early" ] || return 0
        /bin/sleep 0.02
    done
}
case "$1" in
    attach)
        printf 'attach|%s|%s|%s\n' "$2" "$PWD" "${LAB_PANE_ID:-}" >> "$FIXTURE/events"
        [ -z "${LAB_PROJECT_OVERRIDE:-}" ] || printf 'attach override|%s\n' "$LAB_PROJECT_OVERRIDE" >> "$FIXTURE/events"
        [ -z "${ATTACH_FAIL:-}" ] || { echo 'attach refused' >&2; exit 7; }
        if [ -f "$FIXTURE/hold" ]; then
            echo "$$" > "$FIXTURE/attach.pid"
            exec sleep 300
        fi
        ;;
    respawn) await_popup; printf 'respawn|%s\n' "$2" >> "$FIXTURE/events" ;;
    agents)
        [ -z "${AGENTS_FAIL:-}" ] || { exit 1; }
        ;;
    stop) ;;
    *)
        await_popup
        if [ -f "$FIXTURE/hold-launch" ]; then
            touch "$FIXTURE/launching"
            until [ -f "$FIXTURE/resume-launch" ]; do sleep 0.02; done
        fi
        printf 'launch|%s\n' "${LAB_PROJECT_OVERRIDE-unset}" >> "$FIXTURE/events" ;;
esac
exec "$CLAUDE_STUB" "$@"
STUB

cat > "$TMP/bin/mountpoint" <<'STUB'
#!/usr/bin/env bash
[ -z "${LEGACY:-}" ]
STUB

cat > "$TMP/bin/sleep" <<'STUB'
#!/usr/bin/env bash
# Keep Docker's retry path fast.
if [ "$*" != 1 ] || [ -z "${DOCKER_DOWN:-}" ]; then exec /bin/sleep "$@"; fi
STUB

cat > "$TMP/bin/backend" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    coder) dir=workspace ;;
    *) dir=$1 ;;
esac
export CLAUDE_STUB_DIR="$FIXTURE/$1"
cd "$FIXTURE/$dir" || exit 1
shift
exec "$@"
STUB

cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    container) [ "$2" = inspect ] && [ -d "$FIXTURE/$3" ] ;;
    start)
        [ -z "${DOCKER_DOWN:-}" ] || { echo 'docker: backend unavailable' >&2; exit 1; }
        [ -d "$FIXTURE/$2" ]
        ;;
    exec)
        shift
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -i|-t|-it) shift ;;
                -e) export "$2"; shift 2 ;;
                -w) shift 2 ;;
                *) break ;;
            esac
        done
        container=$1
        shift
        exec backend "$container" "$@"
        ;;
    *) exit 2 ;;
esac
STUB

cat > "$TMP/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ "$1" != -O ] || exit 0
[ -z "${CODER_DOWN:-}" ] || { echo 'coder: backend unavailable' >&2; exit 1; }
cmd=${*: -1}
exec backend coder bash -c "${cmd/cd \/workspace/cd \"$FIXTURE\/workspace\"}"
STUB

cat > "$TMP/bin/coder" <<'STUB'
#!/usr/bin/env bash
[ "$1|$2|$3" = 'ssh|beta-clab-tmp1|--' ] || exit 2
exec backend coder bash -c "${4/cd \/workspace/cd \"$FIXTURE\/workspace\"}"
STUB

cat > "$TMP/bin/lab-cleanup.sh" <<'STUB'
#!/usr/bin/env bash
printf 'discarded cleanup output\n'
printf 'cleanup|%s|%s|%s\n' "$LAB_PROJECT_OVERRIDE" "$1" "$2" >> "$FIXTURE/events"
exit 19
STUB
chmod +x "$TMP/bin/"*

wait_for() {
    local attempt
    for attempt in {1..120}; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.05
    done
    printf 'Timed out waiting for %s\n' "$*" >&2
    return 1
}
outer() { tmux -S "$OUTER_SOCKET" "$@"; }
screen_has() { outer capture-pane -pt outer: | grep -Fq -- "$1"; }
records() { grep -E "$1" "$TMP/events"; }
info() { tmux display-message -pt "$1" "$2"; }
hidden() { tmux list-sessions -F '#{@lab_hidden} #{session_id}' | awk '$1 == 1 {print $2}'; }
visible() { tmux list-clients -F '#{@lab_hidden} #{client_name}' | awk '$1 == 1 {print $2}'; }
attached() { [ -n "$(visible)" ]; }
no_hidden() { [ -z "$(hidden)" ]; }
pane_count() { [ "$(info "$1" '#{window_panes}')" = "$2" ]; }
pane_gone() { [ -z "$(info "$1" '#{pane_id}')" ]; }
send() { outer send-keys -t outer: "$@"; }

cd "$TMP/Alpha" || exit 1
tmux -f "$SCRIPT_DIR/../tmux/.tmux.conf" new-session -d -s main -n labania 'sleep 300'
tmux set-option -g default-command 'bash --norc'
CALLER=$(info main: '#{pane_id}')
SERVER=$(info "$CALLER" '#{socket_path},#{pid},0')
outer -f /dev/null new-session -d -s outer -x 117 -y 34 \
    "TMUX= TERM=xterm-256color tmux -S $(lab_sq "$MAIN_SOCKET") attach-session -t =main"
wait_for tmux list-clients || exit 1

view() {
    : > "$TMP/events"
    rm -f "$TMP/rc" "$TMP/attach.pid"
    (
        rc=0
        TMUX=$SERVER TMUX_PANE=$CALLER LAB_PROJECT_OVERRIDE="$1" lab-view-popup.sh "$2" > "$TMP/out" 2> "$TMP/err" || rc=$?
        printf '%s\n' "$rc" > "$TMP/rc"
    ) &
    VIEW=$!
}
finish() {
    wait_for test -f "$TMP/rc" || return 1
    wait "$VIEW"
    rc=$(cat "$TMP/rc")
}
start_hold() {
    touch "$TMP/hold"
    view "$@"
    wait_for records '^attach\|'
}
stop_hold() { rm -f "$TMP/hold"; }
session() { jq -r 'last.id' "$1/roster.json" 2>/dev/null; }

rc=0
lab-view-popup.sh hlab-tmp1 > "$TMP/out" 2> "$TMP/err" || rc=$?
ok "outside tmux refuses" "$rc|$(cat "$TMP/err")" '1|lab-view-popup: must run inside tmux'
view alpha ''
finish
ok "an empty lab name reports usage" "$rc|$(cat "$TMP/err")" '2|usage: lab-view-popup.sh <lab>'

touch "$TMP/hold"
view alpha hlab-tmp1
wait_for records '^attach\|' || { cat "$TMP/err"; ok "popup reaches Claude attach" missing attached; report; exit 1; }
HIDDEN=$(hidden)
CLAUDE=$(info "$HIDDEN:" '#{pane_id}')
ok "Claude runs in a main-server window in a hidden session" \
    "$(info "$CLAUDE" '#{socket_path}|#{@lab_window}|#{@lab_checkout}|#{@lab_claude}|#{status}')" \
    "$MAIN_SOCKET|hlab-tmp1|$TMP/Alpha|1|off"
ok "fresh attach uses the worktree without a project override" \
    "$(records '^(launch|attach)\|')" "$(printf 'launch|unset\nattach|%s|%s|' "$(session "$HOME")" "$TMP/Alpha-hlab-tmp1")"

send M--
wait_for pane_count "$CLAUDE" 2
ok "M-- splits vertically beside Claude inside the popup" \
    "$(info "$CLAUDE" '#{window_panes}|#{pane_at_left}|#{pane_at_right}')" '2|1|1'
send M-=
wait_for pane_count "$CLAUDE" 3
ok "M-= splits beside the active pane inside the popup" "$(info "$HIDDEN:" '#{window_panes}|#{pane_at_left}')" '3|0'
EXTRA=$(info "$HIDDEN:" '#{pane_id}')
send M-w
wait_for pane_gone "$EXTRA"
ok "M-w in another pane saves and closes that pane alone" \
    "$(info "$CLAUDE" '#{window_panes}|#{session_attached}')|$(records '^saved\|')" "2|1|saved|$EXTRA"
tmux select-pane -t "$CLAUDE"
cat > "$TMP/Alpha-hlab-tmp1/justfile" <<'JUST'
run:
    echo "$JUST_CALLER_PANE" > "$FIXTURE/recipe"
    sleep 300
JUST
send M-j
wait_for test -s "$TMP/recipe"
ok "a foreground M-j recipe opens beside Claude with the popup pane as caller" \
    "$(info "$CLAUDE" '#{window_panes}')|$(cat "$TMP/recipe" 2>/dev/null)" "3|$CLAUDE"
SPLIT=$(tmux list-panes -t "$CLAUDE" -F '#{pane_id} #{@just_caller}' | awk -v caller="$CLAUDE" '$2 == caller {print $1}')
[ -n "$SPLIT" ] || { report; exit 1; }
tmux select-pane -t "$SPLIT"
before=$(info "$SPLIT" '#{window_id}|#{window_layout}|#{pane_pid}|#{pane_active}')
wait_for test -s "$TMP/attach.pid" || exit 1
old_claude=$(cat "$TMP/attach.pid")
send M-W
finish
ok "M-W from another pane closes only the popup and stops its attach" \
    "$rc|$(info "$SPLIT" '#{session_attached}|#{window_panes}')|$(info "$CLAUDE" '#{pane_current_command}')" '0|0|3|sleep'
attach_stopped() { ! ps -o stat= -p "$1" | grep -q '^[^Z]'; }
wait_for attach_stopped "$old_claude"
ok "the host attach client has stopped" "$?" 0

# Fail while a split is active. The popup must show Claude's error.
AGENTS_FAIL=1 view alpha hlab-tmp1
wait_for screen_has '[press Enter to close]'
ok "a failed open holds its error in Claude's pane" \
    "$(screen_has 'cannot list Claude sessions' && echo shown)" shown
ok "the popup remains open until the error is dismissed" "$(test -f "$TMP/rc" && echo closed)" ''
send Enter
finish
ok "a failed open reports the error and keeps the selected split" \
    "$rc|$(grep 'cannot list' "$TMP/err")|$(info "$SPLIT" '#{pane_active}|#{pane_pid}')" \
    "1|lab: cannot list Claude sessions|1|$(cut -d'|' -f3 <<< "$before")"

start_hold alpha hlab-tmp1
ok "reopening preserves the split's id, process, layout and focus" \
    "$(info "$SPLIT" '#{window_id}|#{window_layout}|#{pane_pid}|#{pane_active}')" "$before"
other=$(tmux list-panes -t "$SPLIT" -F '#{pane_index} #{pane_active}' | awk '$2 == 0 {print $1; exit}')
send "M-$other"
selected() { [ "$(info "$1:" '#{pane_index}')" = "$2" ]; }
wait_for selected "$HIDDEN" "$other"
ok "M-<n> selects a pane inside the popup" "$(info "$HIDDEN:" '#{pane_index}')" "$other"
wait_for test -s "$TMP/attach.pid"
rc=0
(TMUX=$SERVER TMUX_PANE=$CALLER LAB_PROJECT_OVERRIDE=alpha lab-view-popup.sh hlab-tmp1) 2> "$TMP/second" || rc=$?
(TMUX=$SERVER TMUX_PANE=$CALLER LAB_PROJECT_OVERRIDE=alpha lab-view-window.sh hlab-tmp1) 2>> "$TMP/second" || rc+=$?
ok "a second view from another terminal refuses and leaves the open popup's Claude running" \
    "$rc|$(grep -c 'already has a popup open' "$TMP/second")|$(attach_stopped "$(cat "$TMP/attach.pid")" || echo running)" "11|2|running"
tmux select-pane -t "$CLAUDE"
tmux resize-pane -Z -t "$CLAUDE"
send M-w
wait_for pane_count "$CLAUDE" 3
unzoomed() { [ "$(info "$CLAUDE" '#{window_zoomed_flag}')" = 0 ]; }
wait_for unzoomed
ok "M-w unzooms before hiding" "$(info "$CLAUDE" '#{window_zoomed_flag}|#{session_attached}')" '0|1'
send M-w
finish
ok "M-w on Claude hides without killing the other panes" "$rc|$(info "$SPLIT" '#{session_attached}|#{window_panes}')" '0|0|3'

start_hold alpha hlab-tmp1
TMUX=$SERVER lab-release.sh --pane "$CLAUDE"
finish
ok "release on popup Claude hides the view and leaves its pane tagged" \
    "$rc|$(info "$CLAUDE" '#{session_attached}|#{@lab}|#{window_panes}')" '0|0|hlab-tmp1|3'

# Namesakes keep independent windows.
start_hold beta hlab-tmp1
BETA=$(tmux list-windows -a -F '#{window_id} #{@lab_window_checkout}' | awk -v cwd="$TMP/Beta" '$2 == cwd {print $1}')
ok "Enter on a namesake opens its own panes" "$(info "$BETA" '#{window_panes}|#{pane_current_path}')" "1|$TMP/Beta-hlab-tmp1"
send M-w
finish
fails tmux list-panes -t "$BETA"
ok "closing a Claude-only popup removes its session" "$(hidden)" "$HIDDEN"

# Moving the kept window both ways preserves the same pane processes.
: > "$TMP/events"
TMUX=$SERVER TMUX_PANE=$CALLER LAB_PROJECT_OVERRIDE=alpha lab-view-window.sh hlab-tmp1 > "$TMP/window-out" 2>&1
# Typed into the pane, so it can land after the next Enter clears the log.
wait_for records '^attach\|'
ok "Shift+Enter moves the kept panes into the current window in Labania's session" \
    "$(info main: '#{window_id}')|$(info "$SPLIT" '#{session_name}|#{pane_pid}')|$(hidden)" \
    "${before%%|*}|main|$(cut -d'|' -f3 <<< "$before")|"
tmux select-window -t "$CALLER"
start_hold alpha hlab-tmp1
ok "Enter takes that window out of Labania's window list with its panes intact" \
    "$(tmux list-windows -t main -F '#{window_name}')|$(info "$SPLIT" '#{window_id}|#{pane_pid}')" \
    "labania|${before%%|*}|$(cut -d'|' -f3 <<< "$before")"
tmux new-window -t "$(hidden):" -n from-popup 'sleep 300'
send M-W
finish
ok "windows opened inside the popup move to Labania's session" \
    "$(tmux list-windows -t main -F '#{window_name}')|$(info "$SPLIT" '#{session_windows}')" \
    "$(printf 'labania\nfrom-popup|1')"

# When a terminal has only the lab window left, leave it in place.
hidden_session=$(hidden)
window=$(info "$CLAUDE" '#{window_id}')
tmux move-window -d -s "$hidden_session:$window" -t main:
LAB_ONLY=$(tmux new-session -ds lab-only -P -F '#{session_id}' 'sleep 300')
tmux move-window -d -s "main:$window" -t "$LAB_ONLY:"
tmux kill-window -t "$LAB_ONLY:1"
view alpha hlab-tmp1
finish
ok "Enter refuses to move the only window of a terminal session" \
    "$rc|$(grep -o 'would close its terminal' "$TMP/err")|$(info "$CLAUDE" '#{session_id}')" \
    "1|would close its terminal|$LAB_ONLY"

# A Claude pane closed in the ordinary window is recreated on Enter.
tmux move-window -d -s "$LAB_ONLY:$window" -t main:
tmux kill-pane -t "$CLAUDE"
start_hold alpha hlab-tmp1
recreated=$(tmux list-panes -t "$SPLIT" -F '#{?@lab_claude,#{pane_id},}' | sed '/^$/d')
ok "Enter replaces a missing Claude pane and keeps the other processes" \
    "$(info "$recreated" '#{@lab_claude}|#{window_panes}')|$(info "$SPLIT" '#{pane_pid}')" \
    "1|3|$(cut -d'|' -f3 <<< "$before")"
send M-W
finish

start_hold alpha hlab-tmp1
wait_for test -s "$TMP/attach.pid"
old_claude=$(cat "$TMP/attach.pid")
pkill -HUP -P "$VIEW" -f lab-view-popup.sh
finish
wait_for attach_stopped "$old_claude"
ok "a hangup of Labania's terminal still stops the attach and keeps the other panes" \
    "$?|$(info "$SPLIT" '#{window_panes}|#{pane_pid}')" "0|3|$(cut -d'|' -f3 <<< "$before")"
tmux detach-client -s "$(hidden)" 2>/dev/null

touch "$TMP/hold-launch"
view alpha hlab-tmp2
wait_for test -f "$TMP/launching"
early_client=$(visible)
tmux detach-client -t "$early_client"
touch "$TMP/resume-launch"
finish
ok "closing during launch leaves the session running without attaching a view" \
    "$rc|$(records '^launch\|')|$(records '^attach\|')|$(info "$CALLER" '#{server_sessions}')" '0|launch|unset||2'
rm -f "$TMP/hold-launch"

# From here on the attach returns at once.
stop_hold
view beta dlab-tmp1
finish
wait_for records '^cleanup\|'
tag=$(awk -F'|' '/^attach\|/ {print $4}' "$TMP/events")
ok "Docker measures the attached terminal and cleans up its unique attach tag" \
    "$rc|$(records '^size\|')|$(records '^cleanup\|')" "0|size|rows 31 cols 115|cleanup|BETA|dlab-tmp1|$tag"
[ -n "$tag" ] && [[ $tag != %* ]] || ok "Docker attach tag is separate from the pane id" "$tag" non-pane-tag
view beta dlab-tmp1
finish
wait_for records '^cleanup\|'
ok "another open gets a different cleanup tag" "$(grep -Fc "|$tag" "$TMP/events")" 0

# An ordinary window's attach runs under the pane's id, which respawning orphans.
taken=$(tmux new-window -d -t main: -P -F '#{pane_id}' 'sleep 300')
tmux set-option -wt "$taken" @lab_window dlab-tmp1
tmux set-option -wt "$taken" @lab_window_checkout "$TMP/Beta"
tmux set-option -pt "$taken" @lab_claude 1
view beta dlab-tmp1
finish
wait_for records "^cleanup\|BETA\|dlab-tmp1\|$taken$"
ok "moving an ordinary Docker window into the popup reaps its pane's processes" \
    "$rc|$(records "\|$taken$")" "0|cleanup|BETA|dlab-tmp1|$taken"

# Its session already runs, so nothing but the wait holds the attach back.
touch "$TMP/early"
POPUP_DELAY=0.6 view beta dlab-tmp1
finish
rm -f "$TMP/early"
ok "a popup that is slow to attach still sizes Docker's terminal" "$rc|$(records '^size\|')" "0|size|rows 31 cols 115"

view beta clab-tmp1
finish
wait_for records '^cleanup\|'
tag=$(awk -F'|' '/^attach\|/ {print $4}' "$TMP/events")
ok "Coder also sizes its pane and cleans up the attach" \
    "$rc|$(records '^size\|')|$(records '^cleanup\|')" "0|size|rows 31 cols 115|cleanup|BETA|clab-tmp1|$tag"

# The display-popup request can fail before the attach client exists.
touch "$TMP/early"
POPUP_FAIL=1 view beta dlab-tmp1
finish
ok "a failed popup returns its error without waiting for its client" "$rc|$(cat "$TMP/err")" '2|popup client detached'
rm -f "$TMP/early"

check_open_error() {
    local expected_rc=$1 expected_error=$2
    wait_for screen_has '[press Enter to close]'
    ok "popup displays $expected_error until Enter" \
        "$(screen_has "${expected_error:0:75}" && echo shown)|$(test -f "$TMP/rc" && echo closed)" 'shown|'
    send Enter
    finish
    ok "Labania receives $expected_error" "$rc|$(tail -1 "$TMP/err")" "$expected_rc|$expected_error"
}
DOCKER_DOWN=1 view beta dlab-tmp1
check_open_error 1 'lab: cannot start container beta-dlab-tmp1'
LEGACY=1 view beta dlab-tmp1
check_open_error 3 'lab: its container has no private session mounts, so its Claude needs a pane: attach to it by hand'
CODER_DOWN=1 view beta clab-tmp1
check_open_error 1 'coder: backend unavailable'

report
