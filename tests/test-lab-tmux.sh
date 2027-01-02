#!/usr/bin/env bash
# Pane-level test of attach and release — the two scripts that take over the pane
# they are invoked from. They are the only ones that respawn the caller's own
# pane, which is the thing that needs a real server to show, so they get a suite
# of their own; the other two suites never start one. The dotfiles workspace
# launch rides along: it too needs a live server, and run-shell stands in for the
# attach it would otherwise exec into a terminal.
#
# Safety: TMUX_TMPDIR points at a socket dir inside the temp dir and TMUX is
# unset, so every bare `tmux` — here and inside the scripts under test, which
# clear TMUX themselves — reaches a server of ours. Nothing names the default
# socket, and the kill-server at teardown cannot reach it.
#
# Usage: test-lab-tmux.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the pane-level lab test (attach and release against a private tmux server)."
    echo "Usage: test-lab-tmux.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }

export PATH="$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"

TMP=$(mktemp -d)
cleanup() {
    tmux kill-server >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT

q() { git "$@" >/dev/null 2>&1; }

export TMUX_TMPDIR="$TMP/tmux" XDG_RUNTIME_DIR="$TMP/run" XDG_STATE_HOME="$TMP/state"
mkdir -p "$TMUX_TMPDIR" "$XDG_RUNTIME_DIR"
unset TMUX TMUX_PANE LAB_PROJECT_OVERRIDE

# Some pane assertions below call the library directly rather than through a
# script — the library is the thing under test, not its callers.
# Sourced past the two lines above, so anything it ever runs at source time is
# already pinned to this test's own server.
source "$SCRIPT_DIR/../scripts/pane-lib.sh"

# A home of our own. The panes run `bash -l`, and the real profile prepends
# ~/.local/bin — which holds an installed claude that would shadow the stub and
# start a session for real. No profile to read, no shadowing.
export HOME="$TMP/home"
mkdir -p "$HOME"

mkdir -p "$TMP/bin" "$TMP/claude"
stub_chrt "$TMP/bin"
# A host lab's attach starts the lab's background session and types only the
# attach into the pane; the stub keeps the roster that ties the two together.
export CLAUDE_STUB_DIR="$TMP/claude" CLAUDE_STUB_LOG="$TMP/claude.log"
ln -s "$SCRIPT_DIR/claude-stub.sh" "$TMP/bin/claude"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/coder"
# A container exists when $DOCKER_STUB_DIR names it, and none ever starts. An exec
# answers just.sh's count of the pane's processes: 1 is an idle shell.
export DOCKER_STUB_DIR="$TMP/docker"
mkdir -p "$DOCKER_STUB_DIR"
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_STUB_DIR/calls"
case "$1" in
    container) [ "${2:-}" = inspect ] && [ -e "$DOCKER_STUB_DIR/${@: -1}" ] ;;
    start) echo "Error response from daemon: mountpoint was moved" >&2; exit 1 ;;
    exec) echo "${DOCKER_STUB_PROCS:-}" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$TMP/bin"/*
export PATH="$TMP/bin:$PATH"

git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/Widget" 2>/dev/null
q -C "$TMP/Widget" config user.email t@t
q -C "$TMP/Widget" config user.name T
echo hi > "$TMP/Widget/README.md"
q -C "$TMP/Widget" add -A
q -C "$TMP/Widget" commit -m init
q -C "$TMP/Widget" branch -M main
q -C "$TMP/Widget" push -u origin main

cat > "$TMP/lab.conf" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/Widget
LAB_WIDGET_CONTAINER_PREFIX=widget-
LAB_WIDGET_PROVISIONER=
CONF
export LAB_CONF="$TMP/lab.conf"
export LAB_CORE_SCRIPTS="$SCRIPT_DIR/../scripts" LAB_DESTROY_LOG="$TMP/destroy.log"
cd "$TMP/Widget"

# --- fixtures ----------------------------------------------------------------
# A respawned pane, a login shell and the script's own work all race an
# assertion made the instant send-keys returns.
wait_for() {
    local i
    for i in $(seq 1 100); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}
yn() { if "$@" >/dev/null 2>&1; then echo y; else echo n; fi; }

pane_opt() { tmux show-options -pvt "$1" "$2" 2>/dev/null; }
claude_ran() { grep -q "^$1|" "$CLAUDE_STUB_LOG" 2>/dev/null; }
# The lab's newest session, and whether it runs. Lab names are reused once dropped.
session_of() {
    jq -r --arg cwd "$TMP/Widget-$1" '[.[] | select(.cwd == $cwd)] | max_by(.startedAt) | .id // ""' \
        "$CLAUDE_STUB_DIR/roster.json" 2>/dev/null
}
session_state() {
    jq -r --arg cwd "$TMP/Widget-$1" '[.[] | select(.cwd == $cwd)] | max_by(.startedAt) | .state // ""' \
        "$CLAUDE_STUB_DIR/roster.json" 2>/dev/null
}
session_runs() {
    jq -e --arg id "$(session_of "$1")" 'any(.[]; .id == $id and .pid != null)' \
        "$CLAUDE_STUB_DIR/roster.json" >/dev/null 2>&1
}
# The session is started before the pane is touched, so the attach the pane runs
# is the last step of an attach, and what to wait on.
attached() { grep -qx "attach|$(session_of "$1")" "$CLAUDE_STUB_LOG" 2>/dev/null; }
attaches() { [ "$(grep -cx "attach|$(session_of "$1")" "$CLAUDE_STUB_LOG")" = "$2" ]; }
tagged() { [ "$(pane_opt "$1" @lab)" = "$2" ]; }
untagged() { [ -z "$(pane_opt "$1" @lab)" ]; }
# The backend goes last, so a cleared one means the release finished.
released() { untagged "$1" && [ -z "$(pane_opt "$1" @backend)" ]; }
gone() { [ ! -d "$TMP/Widget-$1" ]; }
# The whole pane, scrollback included: respawn blanks the visible screen on its
# own, but the dropped lab's frame lingers in history until the revert scrubs it.
retains() { tmux capture-pane -p -S - -t "$1" 2>/dev/null | grep -q -- "$2"; }
scrubbed() { ! retains "$1" "$2"; }

# -a: append after the current window rather than claim an index already taken.
# The name is fixed because automatic-rename would retitle the window as its
# command changed — launchpad.sh turns the same option off for the same reason.
new_pane() {
    local id
    id=$(tmux new-window -a -t t: -P -F '#{pane_id}' 'bash --norc')
    tmux setw -t "$id" automatic-rename off
    tmux rename-window -t "$id" labs
    printf '%s' "$id"
}

A=$(lab-new.sh host 2>/dev/null)
B=$(lab-new.sh host 2>/dev/null)
C=$(lab-new.sh host 2>/dev/null)

tmux new-session -d -s t -x 80 -y 24 'bash --norc'
tmux set-option -g default-command 'bash --norc'

# --- attach from outside the target pane (the M-j path) ----------------------
# lab-start.sh always passes --pane, so this is the path every recipe takes.
P1=$(new_pane)
tmux set-option -pt "$P1" @quadrant 1
lab-attach.sh --pane "$P1" "$A" >/dev/null 2>&1
wait_for claude_ran "$A"
ok "attach from outside launches claude" "$(yn claude_ran "$A")" y
ok "attach from outside tags the pane" "$(yn tagged "$P1" "$A")" y
ok "a host lab's attach starts the lab's session" "$(yn session_runs "$A")" y
ok "and the pane attaches to it" "$(yn wait_for attached "$A")" y
# The session takes the daemon's env, so a pane's would leak into it: the launch
# runs without them and the session's settings blank them.
ok "the launch carries no pane variables" \
    "$(jq -r --arg id "$(session_of "$A")" '.[] | select(.id == $id) | .leaked | tojson' "$CLAUDE_STUB_DIR/roster.json")" '""'
ok "the session has no pane of its own" \
    "$(jq -c --arg id "$(session_of "$A")" '.[] | select(.id == $id) | .settings.env' "$CLAUDE_STUB_DIR/roster.json")" \
    "{\"CLAUDE_LABEL\":\"$A\",\"TMUX\":\"\",\"TMUX_PANE\":\"\",\"LAB_PANE_ID\":\"\",\"JUST_CALLER_PANE\":\"\"}"

# --- a second view of the same lab ---------------------------------------------
# Views connect to the lab's one session rather than each starting their own.
PS=$(new_pane)
lab-attach.sh --pane "$PS" "$A" --continue >/dev/null 2>&1
ok "a second view starts no second session" \
    "$(jq --arg cwd "$TMP/Widget-$A" '[.[] | select(.cwd == $cwd)] | length' "$CLAUDE_STUB_DIR/roster.json")" 1
ok "and attaches the same one" "$(yn wait_for attaches "$A" 2)" y
tmux kill-pane -t "$PS"

# --- attach from inside the target pane (typed by hand) ----------------------
# respawn-pane -k kills the pane's process group, and the script is in it.
P2=$(new_pane)
tmux set-option -pt "$P2" @quadrant 2
tmux send-keys -t "$P2" "lab-attach.sh $B" Enter
wait_for attached "$B"
ok "attach from inside launches claude" "$(yn claude_ran "$B")" y
ok "attach from inside tags the pane" "$(yn tagged "$P2" "$B")" y

# --- a stale JUST_CALLER must not steal a hand-typed attach ------------------
# The M-j keybind sets it globally and nothing clears it, so one is almost
# always left over from whichever pane last opened a popup.
P3=$(new_pane)
tmux set-option -pt "$P3" @quadrant 3
STALE=$(new_pane)
tmux set-environment -g JUST_CALLER "$STALE"
tmux send-keys -t "$P3" "lab-attach.sh $C" Enter
wait_for attached "$C"
ok "hand-typed attach takes over the pane it was typed in" "$(yn tagged "$P3" "$C")" y
ok "hand-typed attach leaves the stale caller alone" "$(yn untagged "$STALE")" y
tmux set-environment -gu JUST_CALLER

# --- a recipe dispatched into a background split ------------------------------
# just.sh runs a `@# background` recipe in an ephemeral split of the caller's
# window, on this same server. The pane to act on is JUST_CALLER, not the split
# the script happens to be running in.
P4=$(new_pane)
tmux set-option -pt "$P4" @quadrant 4
tmux set-environment -g JUST_CALLER "$P4"
D=$(lab-new.sh host 2>/dev/null)
tmux split-window -d -v -t "$P4" "lab-attach.sh $D"
wait_for attached "$D"
ok "dispatched attach takes over the caller, not the split" "$(yn tagged "$P4" "$D")" y
tmux set-environment -gu JUST_CALLER

# --- release from inside the pane --------------------------------------------
tmux send-keys -t "$P2" "lab-release.sh" Enter
wait_for released "$P2"
ok "release from inside untags the pane" "$(yn untagged "$P2")" y
# A launchpad names no backend either, or the quadrant still answers for a lab
# it stopped showing.
ok "release from inside clears the backend" "$(pane_opt "$P2" @backend)" ""
ok "release leaves the lab's session running" "$(yn session_runs "$B")" y

# --- drop reverts a pane still showing the lab --------------------------------
# Otherwise the quadrant keeps a Claude running in a worktree that no longer
# exists, and the pane still claims a lab nothing can resolve.
P5=$(new_pane)
tmux set-option -pt "$P5" @quadrant 5
E=$(lab-new.sh host 2>/dev/null)
lab-attach.sh --pane "$P5" "$E" >/dev/null 2>&1
wait_for claude_ran "$E"
# Leave a marker in the pane and bury it in scrollback with filler, the way a
# long Claude session fills history: the revert must scrub it, so the launchpad
# carries none of the dropped lab.
tmux send-keys -t "$P5" 'echo SENTINEL_E; for i in $(seq 1 40); do echo f-$i; done' Enter
wait_for retains "$P5" SENTINEL_E
lab-drop.sh "$E" >/dev/null 2>&1
wait_for untagged "$P5"
ok "drop reverts the pane showing the lab" "$(yn untagged "$P5")" y
ok "drop scrubs the reverted pane's scrollback" "$(yn wait_for scrubbed "$P5" SENTINEL_E)" y
ok "drop stops the lab's session" "$(session_state "$E")" stopped

# --- drop typed inside the pane showing the lab -------------------------------
# Releasing that pane respawns it, which kills the process group the drop itself
# is running in. The worktree removal after the release has to land anyway, or
# the lab is half gone and nothing says so.
P6=$(new_pane)
tmux set-option -pt "$P6" @quadrant 6
F=$(lab-new.sh host 2>/dev/null)
lab-attach.sh --pane "$P6" "$F" >/dev/null 2>&1
wait_for claude_ran "$F"
cat > "$TMP/bin/lab-destroy.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$LAB_DESTROY_LOG"
exec "$LAB_CORE_SCRIPTS/lab-destroy.sh" "$@"
STUB
chmod +x "$TMP/bin/lab-destroy.sh"
tmux send-keys -t "$P6" "lab-drop.sh $F" Enter
wait_for gone "$F"
ok "drop from inside removes the worktree" "$(yn gone "$F")" y
ok "drop from inside reverts the pane" "$(yn untagged "$P6")" y
# The detached copy runs forced: the guards have had their say, and what it asks
# again before releasing the pane is only whether the backend answers.
ok "drop checks the guards once before the detached, forced destroy" \
    "$(cat "$LAB_DESTROY_LOG" 2>/dev/null)" "$(printf '%s\n' "--check $F" "--check --force $F" "--force $F")"
rm "$TMP/bin/lab-destroy.sh"

# --- Alt+End drops the pane's lab once its task is finished -------------------
# Pressed through a control-mode client, with the binding the conf ships. The
# binding names the installed path, so the home gets one that runs the tree's.
mkdir -p "$HOME/.local/bin" "$TMP/tasks/widget"/{active,done}
printf '#!/usr/bin/env bash\nexec lab-drop.sh "$@"\n' > "$HOME/.local/bin/lab-drop.sh"
chmod +x "$HOME/.local/bin/lab-drop.sh"
tmux set-environment -g LAB_TASKS_ROOT "$TMP/tasks"
sed -n '/^bind -n M-End /,/^}$/p' "$SCRIPT_DIR/../tmux/.tmux.conf" > "$TMP/end.conf"
tmux source-file "$TMP/end.conf"
end_reported() { grep '^%message' "$TMP/end.out" | grep -qv 'Dropping '; }
press_end() {
    tmux select-window -t "$1"
    tmux select-pane -t "$1"
    : > "$TMP/end.out"
    # The client stays until the outcome reaches its status line.
    (echo "send-keys -K M-End"; wait_for end_reported) |
        tmux -C attach -t t: > "$TMP/end.out" 2>&1
}
printf '# Tidy\n' > "$TMP/tasks/widget/active/N301-tidy.md"
T=hlab-301-tidy
q -C "$TMP/Widget" worktree add --detach "$TMP/Widget-$T" origin/main
PE=$(new_pane)
lab-attach.sh --pane "$PE" "$T" >/dev/null 2>&1
wait_for attached "$T"
press_end "$PE"
ok "Alt+End says why an active task's lab stays" \
    "$(grep -c "$T is attached to a task in active/" "$TMP/end.out")" 1
ok "Alt+End acknowledges the press before the outcome" \
    "$(grep -m1 '^%message' "$TMP/end.out" | grep -c "Dropping $T")" 1
ok "Alt+End leaves an active task's lab" "$(yn gone "$T")$(yn tagged "$PE" "$T")" ny
mv "$TMP/tasks/widget/active/N301-tidy.md" "$TMP/tasks/widget/done/"
press_end "$PE"
ok "Alt+End drops a finished task's lab" "$(yn wait_for gone "$T")" y
ok "Alt+End reverts the pane" "$(yn wait_for released "$PE")" y
ok "Alt+End reports the drop" "$(grep -c "dropped $T" "$TMP/end.out")" 1
press_end "$PE"
ok "Alt+End in a pane with no lab says so" "$(grep -c 'No lab in this pane' "$TMP/end.out")" 1

# --- Alt+i edits the task of the pane's lab -----------------------------------
# A control-mode client shows no popup, so the stub records the editor it was
# handed instead of running it.
cat > "$HOME/.local/bin/taskania" <<'STUB'
#!/usr/bin/env bash
printf '%s|' "$PWD" "$*" "$VISUAL" > "$HOME/taskania.log"
echo "first line"
echo "--- Edited: widget/N302-tune.md ---"
STUB
chmod +x "$HOME/.local/bin/taskania"
sed -n '/^bind -n M-i /,/^}$/p' "$SCRIPT_DIR/../tmux/.tmux.conf" > "$TMP/edit.conf"
tmux source-file "$TMP/edit.conf"
press_edit() {
    tmux select-window -t "$1"
    tmux select-pane -t "$1"
    : > "$TMP/edit.out"
    rm -f "$HOME/taskania.log"
    (echo "send-keys -K M-i"; wait_for grep -q '^%message' "$TMP/edit.out") |
        tmux -C attach -t t: > "$TMP/edit.out" 2>&1
}
T=hlab-302-tune
q -C "$TMP/Widget" worktree add --detach "$TMP/Widget-$T" origin/main
PI=$(new_pane)
lab-attach.sh --pane "$PI" "$T" >/dev/null 2>&1
wait_for attached "$T"
press_edit "$PI"
IFS='|' read -r cwd args editor _ <<< "$(cat "$HOME/taskania.log" 2>/dev/null)"
ok "Alt+i edits the lab's task from the lab's checkout" "$cwd|$args" "$TMP/Widget-$T|edit 302"
ok "Alt+i's editor is a popup on the popup server" \
    "$(grep -c '^tmux display-popup .* -E tmux -L popup .* new-session micro-session.sh' <<< "$editor")" 1
ok "Alt+i reports the outcome" \
    "$(grep -c '^%message --- Edited: widget/N302-tune.md ---' "$TMP/edit.out")" 1
tmux set-option -pt "$PI" @lab hlab-tmp4
press_edit "$PI"
ok "Alt+i in an anonymous lab says it has no task" "$(grep -c 'No task in this pane' "$TMP/edit.out")" 1
ok "Alt+i in an anonymous lab opens nothing" "$(yn test -e "$HOME/taskania.log")" n

# --- a relaunch resumes the recorded effort -----------------------------------
# --continue is what every relaunch passes; a fresh attach ignores the record. A
# relaunch that finds its session stopped and gone copies the conversation, so
# there is one to copy.
record_effort() {
    local pd
    pd=$(source "$SCRIPT_DIR/../scripts/lab-lib.sh" && lab_claude_project_dir "$1")
    mkdir -p "$pd" && printf '%s\n' "$2" > "$pd/.effort" && touch "$pd/earlier.jsonl"
}
# Lab names are reused once dropped, so match the resumed launch, not the name,
# and count fresh launches rather than finding one.
resumed() { grep "^$1|.*--continue$" "$CLAUDE_STUB_LOG" 2>/dev/null; }
fresh_count() { grep -c "^$1|--effort medium$" "$CLAUDE_STUB_LOG" 2>/dev/null; }
fresh_since() { [ "$(fresh_count "$1")" -gt "$2" ]; }
G=$(lab-new.sh host 2>/dev/null)
record_effort "$TMP/Widget-$G" high
N=$(fresh_count "$G")
lab-attach.sh --pane "$(new_pane)" "$G" >/dev/null 2>&1
wait_for fresh_since "$G" "$N"
ok "a fresh attach ignores the recorded effort" "$(yn fresh_since "$G" "$N")" y
# The pane's own `claude attach` would reopen a stopped session, so it must land
# before the stop.
wait_for attached "$G"
claude stop "$(session_of "$G")" >/dev/null
lab-attach.sh --pane "$(new_pane)" "$G" --continue >/dev/null 2>&1
wait_for resumed "$G"
ok "relaunch resumes the recorded effort" "$(resumed "$G")" "$G|--effort high --continue"

# --- what a background split leaves behind ------------------------------------
# The split is ephemeral, so a recipe that fails would take its own error
# message off the screen with it. Driving just.sh needs the two commands it
# shells out to: `just`, answering the listing, the --show and the recipe run,
# and `fzf`, picking the recipe FZF_PICK names — under --expect it prints the
# accepting key on a line of its own first, empty for a plain Enter.
cat > "$TMP/bin/just" <<'STUB'
#!/usr/bin/env bash
GLOBAL=0
for a in "$@"; do [ "$a" = -g ] && GLOBAL=1; done
case "$*" in
    *--dump*) [ "$GLOBAL" = 1 ] && echo '{}' || echo '{"recipes":{"here":{"body":[],"parameters":[]}}}'; exit 0 ;;
    *--list*)
        [ "$GLOBAL" = 1 ] && printf 'boom\nfine\nhold-background\nhold-takeover\n' || printf 'here\nlab-background\n'
        exit 0 ;;
    *--show*)
        printf '%s:\n' "${@: -1}"
        case "${@: -1}" in
            here) ;;
            hold-takeover) echo '    @# background_takeover' ;;
            *) echo '    @# background' ;;
        esac
        exit 0 ;;
esac
recipe=${@: -1}
case "$recipe" in
    here) echo "$TMUX_PANE $PWD" >> "$HOME/here.log" ;;
    boom) echo "recipe blew up" >&2; exit 3 ;;
    hold-*)
        printf '%s\n' "$TMUX_PANE" > "$HOME/$recipe.pane"
        while [ ! -f "$HOME/$recipe.done" ]; do sleep 0.1; done ;;
esac
STUB
cat > "$TMP/bin/fzf" <<'STUB'
#!/usr/bin/env bash
case "$*" in *--expect=*) printf '%s\n' "${FZF_KEY:-}" ;; esac
grep -m1 -- "$FZF_PICK"
STUB
chmod +x "$TMP/bin/just" "$TMP/bin/fzf"

split_of() { tmux list-panes -t "$1" -F '#{pane_id}' | grep -vx "$1" | head -1; }
# tmux reads an empty -t as "the active pane", so an assertion handed the id of
# a split that never happened would quietly answer about some other pane — and
# pass. Every question below goes through here first.
is_pane() { [ -n "$1" ] && tmux display-message -pt "$1" -p '#{pane_id}' 2>/dev/null | grep -qx -- "$1"; }
# -S -: the whole history. A dispatch pane is three rows and tmux scrolls one
# off to write the dead-pane banner at the bottom, so the error a two-line
# command printed is already out of the visible screen by the time we look.
pane_shows() { is_pane "$1" && tmux capture-pane -p -S - -t "$1" 2>/dev/null | grep -q -- "$2"; }
alone() { is_pane "$1" && [ "$(tmux list-panes -t "$1" -F x | wc -l)" = 1 ]; }
dead() { is_pane "$1" && [ "$(tmux display-message -pt "$1" -p '#{pane_dead}')" = 1 ]; }
alive() { is_pane "$1" && [ "$(tmux display-message -pt "$1" -p '#{pane_dead}')" = 0 ]; }
tag_cleared() { alive "$1" && [ -z "$(pane_opt "$1" "$2")" ]; }

P6=$(new_pane)
tmux set-environment -g JUST_CALLER "$P6"
FZF_PICK=boom just.sh >/dev/null 2>&1
S6=$(split_of "$P6")
ok "a failed background recipe keeps its split" "$(yn wait_for pane_shows "$S6" 'recipe blew up')" y
ok "the kept split names the exit status" "$(yn wait_for pane_shows "$S6" 'status 3')" y
tmux kill-pane -t "$S6" 2>/dev/null

P7=$(new_pane)
tmux set-environment -g JUST_CALLER "$P7"
FZF_PICK=fine just.sh >/dev/null 2>&1
ok "a background recipe that succeeds closes its split" "$(yn wait_for alone "$P7")" y
tmux set-environment -gu JUST_CALLER

# --- background dispatch in a multi-pane window ------------------------------
# The upper right is subdivided, so its rightmost pane starts farther right
# than the base at the bottom. The caller has a sibling above it to catch
# rows returned to the wrong pane.
dispatch_layout() {
    local left right upper lower caller base
    left=$(new_pane)
    tmux resize-window -t "$left" -x 80 -y 50
    right=$(tmux split-window -hdP -F '#{pane_id}' -t "$left")
    base=$(tmux split-window -vdP -l 19 -F '#{pane_id}' -t "$right")
    tmux split-window -hdb -t "$right"
    upper=$(tmux split-window -vdP -l 39 -F '#{pane_id}' -t "$left")
    caller=$(tmux split-window -vdP -l 29 -F '#{pane_id}' -t "$upper")
    lower=$(tmux split-window -vdP -l 23 -F '#{pane_id}' -t "$caller")
    tmux split-window -vd -l 12 -t "$lower"
    tmux set-option -pt "$caller" @split-dir up
    tmux set-option -pt "$base" @split-dir up
    printf '%s %s\n' "$caller" "$base"
}
pane_heights() { tmux list-panes -t "$1" -F '#{pane_id} #{pane_height}' | sort; }
pane_format() { is_pane "$1" && tmux display-message -pt "$1" "$2"; }
pane_position() { pane_format "$1" '#{pane_left} #{pane_right} #{pane_top}'; }
position_below() {
    local left right bottom
    read -r left right bottom <<< "$(pane_format "$1" '#{pane_left} #{pane_right} #{pane_bottom}')"
    [ -n "$bottom" ] && printf '%s %s %s\n' "$left" "$right" "$((bottom + 2))"
}
start_recipe() {
    rm -f "$HOME/$1.pane" "$HOME/$1.done"
    FZF_PICK=$1 just.sh >/dev/null 2>&1 || return 1
    wait_for test -s "$HOME/$1.pane" && cat "$HOME/$1.pane"
}
pane_gone() { ! is_pane "$1"; }
finish_recipe() {
    touch "$HOME/$1.done"
    [ -n "$2" ] && wait_for pane_gone "$2"
}

for recipe in hold-background hold-takeover; do
    read -r caller base <<< "$(dispatch_layout)"
    before=$(pane_heights "$caller")
    # Splitting a zoomed caller reveals the underlying layout.
    [ "$recipe" != hold-takeover ] || tmux resize-pane -Z -t "$caller"
    new_pane >/dev/null
    tmux set-environment -g JUST_CALLER "$caller"
    dispatch=$(start_recipe "$recipe")
    ok "$recipe opens below the bottom-right base" \
        "$(pane_position "$dispatch")" "$(position_below "$base")"
    ok "$recipe restores pane heights on exit" \
        "$(finish_recipe "$recipe" "$dispatch" && pane_heights "$caller")" "$before"
done

read -r caller base <<< "$(dispatch_layout)"
before=$(pane_heights "$caller")
tmux set-environment -g JUST_CALLER "$caller"
older=$(start_recipe hold-background)
newer=$(start_recipe hold-takeover)
ok "a second dispatch opens between the bottom-right base and the first dispatch" \
    "$(pane_position "$newer")|$(pane_position "$older")" \
    "$(position_below "$base")|$(position_below "$newer")"
ok "overlapping dispatch panes each have three rows" \
    "$(pane_format "$older" '#{pane_height}')|$(pane_format "$newer" '#{pane_height}')" \
    '3|3'
# Closing the older pane first gives its rows to the newer one until it exits.
ok "closing both dispatch panes restores the starting heights" \
    "$(finish_recipe hold-background "$older" && finish_recipe hold-takeover "$newer" && pane_heights "$caller")" "$before"
tmux set-environment -gu JUST_CALLER

# A foreground recipe's split is one row, which tmux refuses to split. Four rows
# would split, but leave the dispatch pane only two.
for rows in 1 4; do
    caller=$(new_pane)
    tmux split-window -vd -l "$rows" -t "$caller"
    before=$(pane_heights "$caller")
    tmux set-environment -g JUST_CALLER "$caller"
    dispatch=$(start_recipe hold-background)
    ok "a dispatch skips a $rows-row pane at the bottom right" \
        "$(pane_position "$dispatch")|$(pane_format "$dispatch" '#{pane_height}')" "$(position_below "$caller")|3"
    ok "a dispatch above a $rows-row pane restores pane heights on exit" \
        "$(finish_recipe hold-background "$dispatch" && pane_heights "$caller")" "$before"
done
tmux set-environment -gu JUST_CALLER

only_dispatch=$(new_pane)
tmux set-option -pt "$only_dispatch" remain-on-exit failed
ok "dispatch anchor falls back to the caller if no base pane exists" \
    "$(pane_dispatch_anchor "$only_dispatch" 2>/dev/null)" "$only_dispatch"
ok "dispatch anchor falls back to the caller if the window query fails" \
    "$(pane_dispatch_anchor '%999999' 2>/dev/null)" '%999999'

# --- a dispatch pane outlives a command that fails instantly ------------------
# The race the split-empty order closes. Handed straight to split-window, a
# command this fast destroys its own pane before remain-on-exit lands, and the
# error goes with it — there is nothing left to set the option on. Split empty
# and the option is already in force when the command dies.
P8=$(new_pane)
pane_dispatch "$P8" 'echo "instant boom" >&2; exit 3'
D8=$(split_of "$P8")
ok "a dispatch pane outlives an instant failure" "$(yn wait_for dead "$D8")" y
ok "the held pane keeps the error" "$(yn wait_for pane_shows "$D8" 'instant boom')" y
ok "the held pane names the exit status" "$(yn wait_for pane_shows "$D8" 'status 3')" y
tmux kill-pane -t "$D8" 2>/dev/null

# --- a dispatch on a host without direnv says nothing about it ----------------
# Most machines and most dirs have no direnv; the env load must not complain.
H=$(lab-new.sh host 2>/dev/null)
PH=$(new_pane)
pane_dispatch "$PH" "lab-shell $H 'echo recipe-ran; exit 3'"
DH=$(split_of "$PH")
ok "a dispatch without direnv runs the recipe" "$(yn wait_for pane_shows "$DH" 'recipe-ran')" y
ok "a dispatch without direnv does not mention it" "$(yn pane_shows "$DH" 'direnv')" n
tmux kill-pane -t "$DH" 2>/dev/null

# --- interactive-after keeps the running recipe on Up ------------------------
# `just mock` ends in launch.bash, which traps SIGINT and `kill 0`s its group to
# reap the backend. The wrapper shares that group and must reach the login
# prompt after both signals. History alone can't prove it reached the prompt.
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/direnv"
cat > "$TMP/bin/fake-mock" <<'EOF'
#!/usr/bin/env bash
trap 'kill 0' INT
touch "$HISTFILE.running"
read -r
EOF
cat > "$HOME/.bash_profile" <<'EOF'
if [[ $- == *i* ]]; then PS1='lab login ready> '; fi
EOF
chmod +x "$TMP/bin/direnv" "$TMP/bin/fake-mock"

G=$(lab-new.sh host 2>/dev/null)
PB=$(new_pane)
tag_only=$(pane_split -v -d --caller "$PB" --lab "$G" --checkout "$TMP/Widget" \
    --backend host "$PB" 'sleep 30')
ok "pane_split tags the checkout before the shell starts" "$(pane_opt "$tag_only" @lab_checkout)" "$TMP/Widget"
tmux kill-pane -t "$tag_only"
for outcome in killed finished interleaved; do
    history="$TMP/$outcome.history"
    recipe="fake-mock '$outcome'"
    SB=$(pane_split -v -d --caller "$PB" "$PB" \
        "HISTFILE='$history' lab-shell --interactive-after $G \"JUST_CALLER_PANE='$PB' $recipe\"")
    running=$(wait_for test -f "$history.running" && cat "$history" 2>/dev/null)
    expected=$recipe
    case "$outcome" in
        killed)
            ok "lab-shell tags its resolved checkout" "$(pane_opt "$SB" @lab_checkout)" "$TMP/Widget"
            final=$(tmux kill-pane -t "$SB" && cat "$history" 2>/dev/null)
            ;;
        finished)
            tmux send-keys -t "$SB" Enter
            ;;
        interleaved)
            printf '%s\n' 'echo from another shell' >> "$history"
            expected+=$'\necho from another shell\n'"$recipe"
            tmux send-keys -t "$SB" C-c
            ;;
    esac
    if [ "$outcome" != killed ]; then
        final=$(wait_for pane_shows "$SB" 'lab login ready>' && cat "$history" 2>/dev/null)
        tmux kill-pane -t "$SB" 2>/dev/null
    fi
    ok "interactive-after history while running and after $outcome" \
        "$running"$'\n---\n'"$final" "$recipe"$'\n---\n'"$expected"
done
rm "$HOME/.bash_profile"

# --- a split pane whose lab cannot be entered degrades -----------------------
# Quadrants are @unclosable, so a dead one cannot be cleared with M-w and the
# slot is lost until the window is rebuilt. The pane must stay interactive, keep
# the error above the prompt, and shed the tag — or just.sh goes on routing
# recipes at a lab that is not there.
F=$(lab-new.sh host 2>/dev/null)
rm -rf "$TMP/Widget-$F"

P9=$(new_pane)
S9=$(pane_split -d --lab "$F" --checkout "$TMP/Widget" --backend host "$P9" 'sleep 30')
tmux respawn-pane -k -t "$S9" "lab-shell $F"
ok "a pane whose lab will not open says so" "$(yn wait_for pane_shows "$S9" 'no worktree at')" y
ok "a pane whose lab will not open stays alive" "$(yn alive "$S9")" y
ok "a pane whose lab will not open sheds the tag" "$(yn wait_for tag_cleared "$S9" @lab)" y
ok "a pane whose lab will not open sheds the backend" "$(yn tag_cleared "$S9" @backend)" y
ok "a pane whose lab will not open sheds the checkout" "$(yn tag_cleared "$S9" @lab_checkout)" y

# --- the same lab in a dispatch pane holds instead of degrading ---------------
# The other half of the rule above, and the half that carries the cost of being
# wrong: handed an inner command, lab-shell is running in a dispatch pane. A
# shell there would neither run the command nor ever close, so remain-on-exit
# has to be what keeps the error.
PA=$(new_pane)
pane_dispatch "$PA" "lab-shell $F true"
DA=$(split_of "$PA")
ok "a dispatch pane's lab-shell does not degrade" "$(yn wait_for dead "$DA")" y
ok "the held dispatch pane keeps the lab error" "$(yn wait_for pane_shows "$DA" 'no worktree at')" y
tmux kill-pane -t "$DA" 2>/dev/null

# --- launchpad numbers the quadrants row-first --------------------------------
# 1 TL, 2 TR, 3 BL, 4 BR — the pane M-N selects. Column-first would seat 2 at
# bottom-left and 3 at top-right, so those two are what tell the schemes apart.
# run-shell is synchronous and sets $TMUX, so launchpad builds the window in this
# session and all four panes are present the moment it returns.
LAUNCH=$(new_pane)
tmux run-shell -t "$LAUNCH" "launchpad.sh $TMP/Widget --window labtest"
qpos() {
    tmux list-panes -t t:labtest -F '#{@quadrant} #{pane_top} #{pane_left}' 2>/dev/null \
        | awk -v q="$1" '$1 == q { print ($2 == 0 ? "top" : "bottom"), ($3 == 0 ? "left" : "right"); exit }'
}
ok "quadrant 1 is top-left"     "$(qpos 1)" "top left"
ok "quadrant 2 is top-right"    "$(qpos 2)" "top right"
ok "quadrant 3 is bottom-left"  "$(qpos 3)" "bottom left"
ok "quadrant 4 is bottom-right" "$(qpos 4)" "bottom right"

# --- attach starts a docker lab's container first -----------------------------
# lab-shell starts it too, but a failure there degrades the pane to a host shell,
# and the Claude launch typed in after it runs on the host. A container that will
# not start leaves the pane as it was.
H=dlab-tmp1
mkdir -p "$TMP/Widget-$H"
touch "$DOCKER_STUB_DIR/widget-$H"
PC=$(new_pane)
tmux set-option -pt "$PC" @quadrant 7
PID=$(tmux display-message -pt "$PC" -p '#{pane_pid}')
: > "$DOCKER_STUB_DIR/calls"
ok "attach refuses a lab whose container will not start" "$(yn lab-attach.sh --pane "$PC" "$H")" n
ok "a refused attach retries the start" "$(grep -c "^start widget-$H$" "$DOCKER_STUB_DIR/calls")" 3
ok "a refused attach leaves the pane as it was" "$(tmux display-message -pt "$PC" -p '#{pane_pid}')" "$PID"
ok "a refused attach leaves the pane untagged" "$(yn untagged "$PC")" y

# The caller's lab determines routing even when the dispatch opens elsewhere.
read -r caller base <<< "$(dispatch_layout)"
tmux set-option -pt "$caller" @lab "$H"
tmux set-environment -g JUST_CALLER "$caller"
FZF_PICK=lab-background just.sh >/dev/null 2>&1
dispatch=$(tmux list-panes -t "$caller" -F '#{pane_id} #{remain-on-exit}' | awk '$2 == "failed" { print $1 }')
ok "the caller's lab failure holds below the bottom-right base" \
    "$(wait_for dead "$dispatch" && pane_position "$dispatch")" "$(position_below "$base")"
tmux set-environment -gu JUST_CALLER

# --- a foreground recipe from a child whose main pane is gone -----------------
# @just_caller outlives the pane it names. Dispatched at that one, tmux finds no
# target and the recipe never runs.
GONE=$(new_pane)
PJ=$(new_pane)
tmux set-option -pt "$PJ" @lab "$H"
tmux set-option -pt "$PJ" @just_caller "$GONE"
tmux kill-pane -t "$GONE"
# Another window in front: tmux answers for the current one when a target is gone.
new_pane >/dev/null
tmux set-environment -g JUST_CALLER "$PJ"
DOCKER_STUB_PROCS=1 just.sh --pick project here >/dev/null 2>&1
ok "an idle child without its main pane runs the recipe itself" \
    "$(wait_for test -s "$HOME/here.log"; cat "$HOME/here.log" 2>/dev/null)" "$PJ $TMP/Widget-$H"
DOCKER_STUB_PROCS=2 just.sh --pick project here >/dev/null 2>&1
SJ=$(split_of "$PJ")
ok "a busy one gets a split of its own" \
    "$(is_pane "$SJ" && echo "$(pane_opt "$SJ" @just_caller) $(pane_opt "$SJ" @lab)")" "$PJ $H"
tmux set-environment -gu JUST_CALLER

# --- a drop that cannot reach docker keeps the lab's panes --------------------
tmux set-option -pt "$PC" @lab "$H"
for mode in "" --force; do
    # shellcheck disable=SC2086
    ok "drop ${mode:-plain} says docker is down" "$(lab-drop.sh $mode "$H" 2>&1; echo "rc=$?")" \
        "$(printf 'lab-destroy: %s not dropped: docker could not be reached\nrc=3' "$H")"
done
ok "a drop that cannot reach docker releases no pane" \
    "$(yn tagged "$PC" "$H")|$(tmux display-message -pt "$PC" -p '#{pane_pid}')" "y|$PID"
ok "nor removes the worktree" "$(yn gone "$H")" n

# --- the dotfiles workspace resumes each pane by default ----------------------
# workspace-dotfiles.sh appends --continue unless --fresh is passed; in extra-repo
# mode both the dotfiles pane and the extra repo's pane get it. run-shell sets
# $TMUX, so the script builds its window in this session instead of exec-attaching
# to a terminal it hasn't got. claude-update/sync are stubbed to return at once —
# the launch is under test, not the morning wait — and the taskania stub plus the
# tasks dir pass the dashboard's guard.
mkdir -p "$HOME/repos/dotfiles" "$HOME/repos/tasks"
for s in claude-update.sh sync.sh taskania; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/$s"
    chmod +x "$TMP/bin/$s"
done
cont() { grep -q "^$1|--effort medium --continue$" "$CLAUDE_STUB_LOG" 2>/dev/null; }
fresh() { grep -q "^$1|--effort medium$" "$CLAUDE_STUB_LOG" 2>/dev/null; }
taskania_waits() {
    tmux capture-pane -p -J -t "$1" 2>/dev/null \
        | grep -E 'claude-update\.sh --wait-host [0-9]+ && taskania --watch --with dotfiles'
}
cat > "$TMP/bin/labania" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >>"$CLAUDE_STUB_LOG"
STUB
chmod +x "$TMP/bin/labania"
quadrant() {
    local window=$1 col=$2 row=$3
    tmux list-panes -t "t:$window" -F '#{pane_id} #{pane_left} #{pane_top} #{window_width} #{window_height}' |
        awk -v col="$col" -v row="$row" '($2 >= int($4/2)) == col && ($3 >= int($5/2)) == row {print $1}'
}
quadrants() {
    tmux list-panes -t "t:$1" -F '#{pane_left} #{pane_top} #{pane_width} #{pane_height} #{window_width} #{window_height} #{@split-dir} #{@unclosable}' |
        awk '{
            x = int($5/2); y = int($6/2)
            right = ($1 == x+1); bottom = ($2 == y+1)
            if (($1 == 0 || right) && ($2 == 0 || bottom) &&
                $3 == (right ? $5-x-1 : x) && $4 == (bottom ? $6-y-1 : y) &&
                $7 == (bottom ? "down" : "up") && $8 == "1") good++
        } END { exit !(NR == 4 && good == 4) }'
}
labania_waits() {
    tmux capture-pane -p -J -t "$1" 2>/dev/null |
        grep -E 'claude-update\.sh --wait-host [0-9]+ && labania --watch --with '
}

# A client can resize the window between the last split and centering.
mkdir "$TMP/resizing"
tmux set-environment -g WS_REAL_TMUX "$(command -v tmux)"
cat >"$TMP/resizing/tmux" <<'STUB'
#!/usr/bin/env bash
if [ "$1 ${2:-}" != "split-window -v" ]; then exec "$WS_REAL_TMUX" "$@"; fi
pane=$("$WS_REAL_TMUX" "$@") || exit
window=$("$WS_REAL_TMUX" display-message -t "$pane" -p '#{window_id}')
if [ "$("$WS_REAL_TMUX" list-panes -t "$window" -F x | wc -l)" = 4 ]; then
    "$WS_REAL_TMUX" resize-window -t "$window" -x 81 -y 25 || exit
fi
printf '%s\n' "$pane"
STUB
chmod +x "$TMP/resizing/tmux"

# A morning workspace has no chooser to have picked from, so it stays at medium
# even beside a recorded effort.
record_effort "$HOME/repos/dotfiles" high
WSA=$(new_pane)
tmux run-shell -t "$WSA" "PATH=$TMP/resizing:\$PATH workspace-dotfiles.sh $TMP/Widget dota widgeta"
wait_for cont dotfiles
wait_for cont widgeta
ok "workspace resumes the dotfiles pane"   "$(yn cont dotfiles)" y
ok "workspace resumes the extra-repo pane" "$(yn cont widgeta)" y
DASHBOARD=$(quadrant dota 1 0)
ok "workspace waits for the host update before Taskania" "$(yn wait_for taskania_waits "$DASHBOARD")" y
ok "workspace marks Taskania for replay" "$(tmux show-options -pvt "$DASHBOARD" @restore)" \
    "taskania --watch --with dotfiles"
ok "extra workspace has four centered and protected panes" "$(yn wait_for quadrants dota)" y
LABS=$(quadrant dota 1 1)
ok "workspace waits for the host update before Labania" "$(yn wait_for labania_waits "$LABS")" y
ok "workspace marks Labania for replay" "$(pane_opt "$LABS" @restore)" \
    "labania --watch --with $HOME/repos/dotfiles"
ok "extra workspace runs Labania from the extra checkout" \
    "$(yn wait_for grep -qFx "$TMP/Widget|--watch --with $HOME/repos/dotfiles" "$CLAUDE_STUB_LOG")" y
ok "extra workspace opens its Claude bottom-left" \
    "$(tmux display-message -t "$(quadrant dota 0 1)" -p '#{pane_current_path}')|$(tmux capture-pane -p -J -t "$(quadrant dota 0 1)" | grep -c "widgeta")" \
    "$TMP/Widget|1"

WSB=$(new_pane)
tmux run-shell -t "$WSB" "workspace-dotfiles.sh --fresh $TMP/Widget dotb widgetb"
wait_for fresh widgetb
ok "--fresh starts the extra-repo pane clean" "$(yn fresh widgetb)" y

WSC=$(new_pane)
tmux run-shell -t "$WSC" "workspace-dotfiles.sh"
ok "plain workspace has four centered and protected panes" "$(yn wait_for quadrants dotfiles)" y
ok "plain workspace waits for the host update before Labania" "$(yn wait_for labania_waits "$(quadrant dotfiles 1 1)")" y
ok "plain workspace keeps a terminal bottom-left" \
    "$(quadrant dotfiles 0 1 | wc -l)|$(tmux display-message -t "$(quadrant dotfiles 0 1)" -p '#{pane_current_command}|#{@restore}')" '1|bash|'
ok "plain workspace runs Labania from the dotfiles checkout" \
    "$(yn wait_for grep -qFx "$HOME/repos/dotfiles|--watch --with $HOME/repos/dotfiles" "$CLAUDE_STUB_LOG")" y

mkdir "$TMP/no-labania"
for cmd in tmux taskania sync.sh claude-update.sh; do
    ln -s "$(command -v "$cmd")" "$TMP/no-labania/$cmd"
done
WSD=$(new_pane)
tmux run-shell -t "$WSD" "PATH=$TMP/no-labania:/usr/bin:/bin $SCRIPT_DIR/../tmux/workspace-dotfiles.sh"
ok "missing Labania leaves the bottom-right shell untagged" \
    "$(yn wait_for quadrants dotfiles2)|$(tmux display-message -t "$(quadrant dotfiles2 1 1)" -p '#{pane_current_command}|#{@restore}')" 'y|bash|'

report
