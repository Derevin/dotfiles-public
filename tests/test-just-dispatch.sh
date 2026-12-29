#!/usr/bin/env bash
# Where just.sh lands a foreground recipe and what the recipe receives, for a
# host pane and for one bound to a container lab. Real tmux and real just: the
# dispatched line passes through tmux, up to three shells and just's own argument
# parsing, and only the recipe can say what arrived.
#
# Safety: TMUX_TMPDIR points at a socket dir inside the temp dir and TMUX is
# unset, so every bare `tmux` here and in the scripts under test reaches a server
# of ours.
#
# Usage: test-just-dispatch.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the just.sh foreground-dispatch test (target pane, argument quoting)."
    echo "Usage: test-just-dispatch.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

for cmd in tmux just jq; do
    command -v "$cmd" >/dev/null || { echo "$cmd not installed — skipping"; exit 0; }
done

TMP=$(mktemp -d)
cleanup() {
    tmux kill-server >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT

export TMUX_TMPDIR="$TMP/tmux" XDG_RUNTIME_DIR="$TMP/run" HOME="$TMP/home"
mkdir -p "$TMUX_TMPDIR" "$XDG_RUNTIME_DIR" "$HOME" "$TMP/bin"
unset TMUX TMUX_PANE XDG_CONFIG_HOME LAB_PROJECT_OVERRIDE

export LOG="$TMP/log" TMUX_LOG="$TMP/tmux.log" BUSY="$TMP/busy" REAL_TMUX
REAL_TMUX=$(command -v tmux)
: > "$BUSY"

# The dispatched line is what just.sh hands to tmux, one argument per line.
cat > "$TMP/bin/tmux" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    send-keys|split-window|respawn-pane) printf '%s\n' "$@" >> "$TMUX_LOG" ;;
    display-message) [[ "${*: -1}" != "just: "* ]] || printf '%s\n' "$@" >> "$TMUX_LOG" ;;
esac
exec "$REAL_TMUX" "$@"
STUB
# A non-interactive exec is just.sh counting a pane's processes: 1 is an idle
# shell. An interactive one runs its command here, in the pane.
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1 ${2:-}" in
    "container inspect"|"start "*) exit 0 ;;
    "exec -it")
        while [ "$1" != -w ]; do shift; done
        cd "$2" || exit 1
        exec bash -c "${@: -1}" ;;
    exec\ *)
        [[ "${*: -1}" =~ LAB_PANE_ID=(%[0-9]+) ]] || exit 1
        if grep -qx "${BASH_REMATCH[1]}" "$BUSY"; then echo 2; else echo 1; fi ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$TMP/bin"/*
export PATH="$TMP/bin:$SCRIPT_DIR/../scripts:$SCRIPT_DIR/../tmux:$PATH"

cat > "$TMP/recipes" <<'JUST'
set positional-arguments
here:
    @echo "$TMUX_PANE $PWD" >> "$LOG"
args a b='plain':
    @printf '[%s]' "$@" >> "$LOG"; echo >> "$LOG"
bgargs a:
    @# background
    @printf '[%s]' "$@" >> "$LOG"; echo >> "$LOG"
takeover a:
    @# background_takeover
    @printf '[%s]' "$@" >> "$LOG"; echo >> "$LOG"
JUST
LAB=dlab-tmp1
QUOTED="$TMP/it's here"
mkdir -p "$TMP/Widget" "$TMP/Widget-$LAB" "$QUOTED"
for dir in "$TMP/Widget" "$TMP/Widget-$LAB" "$QUOTED"; do cp "$TMP/recipes" "$dir/justfile"; done
sed 's/^args/gargs/; s/^here/ghere/' "$TMP/recipes" > "$HOME/.justfile"
cat > "$TMP/lab.conf" <<CONF
LAB_WIDGET_CHECKOUT=$TMP/Widget
LAB_WIDGET_CONTAINER_PREFIX=widget-
LAB_WIDGET_PROVISIONER=
CONF
export LAB_CONF="$TMP/lab.conf"
cd "$TMP/Widget"

wait_for() {
    local i
    for i in $(seq 1 100); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.05
    done
    return 1
}
pane_opt() { tmux show-options -pvt "$1" "$2" 2>/dev/null; }

tmux -f /dev/null new-session -d -s t -x 160 -y 50 'exec bash --noprofile --norc'
# Later panes get the same bare shell, so /etc/profile can't reset PATH.
tmux set-option -g default-command 'exec bash --noprofile --norc'

runs() { [ "$(tmux display-message -t "$1" -p '#{pane_current_command}')" = "$2" ]; }
new_pane() {
    local pane
    pane=$(tmux new-window -aP -t t: -F '#{pane_id}' -c "$TMP/Widget")
    [ "$KIND" != lab ] || tmux set-option -pt "$pane" @lab "$LAB"
    wait_for runs "$pane" bash
    echo "$pane"
}
# child_of <main> <near> — an idle split tagged to main.
child_of() {
    local pane
    pane=$(tmux split-window -dP -t "${2:-$1}" -F '#{pane_id}' -c "$TMP/Widget")
    tmux set-option -pt "$pane" @just_caller "$1"
    [ "$KIND" != lab ] || tmux set-option -pt "$pane" @lab "$LAB"
    wait_for runs "$pane" bash
    echo "$pane"
}
make_busy() {
    if [ "$KIND" = lab ]; then echo "$1" >> "$BUSY"; return; fi
    tmux send-keys -t "$1" 'sleep 1000' Enter
    wait_for runs "$1" sleep
}
panes() { tmux list-panes -t "$1" -F '#{pane_id}' | sort; }
# press <caller> <recipe> [scope] [typed] — M-j on that recipe; prints what it logged.
press() {
    local typed
    rm -f "$LOG"
    tmux set-environment -g JUST_CALLER "$1"
    : > "$TMUX_LOG"
    just.sh --pick "${3:-project}" "$2" <<< "${4:-}" >/dev/null 2>&1
    wait_for test -s "$LOG"
    # The recipe logs before it exits; until then its pane reads as busy.
    typed=$(grep -A2 -x send-keys "$TMUX_LOG" | tail -1)
    [ -z "$typed" ] || wait_for runs "$typed" bash
    cat "$LOG" 2>/dev/null
}
# landed <caller> — the pane `here` ran in; "new:<tag>" for one that did not exist.
landed() {
    local before pane
    before=$(panes "$1")
    pane=$(press "$1" here)
    pane=${pane%% *}
    if [ -n "$pane" ] && ! grep -qx -- "$pane" <<< "$before"; then
        echo "new:$(pane_opt "$pane" @just_caller)"
    else
        echo "$pane"
    fi
}

for KIND in host lab; do
    M=$(new_pane)
    ok "$KIND: an idle caller runs the recipe itself" "$(landed "$M")" "$M"
    C1=$(child_of "$M")
    ok "$KIND: an idle child of the caller comes before the caller" "$(landed "$M")" "$C1"
    make_busy "$M"
    ok "$KIND: a busy caller uses its idle child" "$(landed "$M")" "$C1"

    M=$(new_pane)
    make_busy "$M"
    ok "$KIND: a busy caller without a child gets a split tagged to it" "$(landed "$M")" "new:$M"

    M=$(new_pane)
    C1=$(child_of "$M")
    make_busy "$C1"
    ok "$KIND: a busy child hands over to its idle main pane" "$(landed "$C1")" "$M"
    C2=$(child_of "$M" "$C1")
    make_busy "$M"
    ok "$KIND: a busy child hands over to an idle sibling" "$(landed "$C1")" "$C2"
    make_busy "$C2"
    ok "$KIND: with every pane busy, a child's recipe gets a split tagged to the main pane" \
        "$(landed "$C1")" "new:$M"

    M=$(new_pane)
    C1=$(child_of "$M")
    C2=$(child_of "$M" "$C1")
    ok "$KIND: an idle child keeps its recipe despite an idle sibling before it" "$(landed "$C2")" "$C2"

    M=$(new_pane)
    C1=$(child_of "$M")
    # An idle untagged neighbour, which neither recipe below may land in.
    tmux split-window -d -t "$M"
    tmux kill-pane -t "$M"
    ok "$KIND: an idle child whose main pane is gone runs the recipe itself" "$(landed "$C1")" "$C1"
    make_busy "$C1"
    ok "$KIND: a busy child whose main pane is gone is its own main pane" "$(landed "$C1")" "new:$C1"
done

# A one-row pane can't be split, and tmux takes an empty target for the active pane.
KIND=host
M=$(new_pane)
C1=$(tmux split-window -dP -l 1 -t "$M" -F '#{pane_id}')
wait_for runs "$C1" bash
make_busy "$C1"
tmux set-environment -g JUST_CALLER "$C1"
: > "$TMUX_LOG"
just.sh --pick project here >/dev/null 2>&1
ok "with no room for a split, nothing is typed anywhere" "$(grep -c send-keys "$TMUX_LOG")" 0
ok "with no room for a split, the caller is told" \
    "$(grep -A1 -Fx -- "$C1" "$TMUX_LOG" | tail -1)" "just: no room for a pane to run 'here' in"

# A bash script running in the pane reports the same command name as an idle shell.
M=$(new_pane)
tmux send-keys -t "$M" "bash -c ': > \"$TMP/started\"; read -r x'" Enter
wait_for test -e "$TMP/started"
ok "a caller running a bash script is busy" "$(landed "$M")" "new:$M"

# --- the dispatched line -------------------------------------------------------
KIND=host
M=$(new_pane)
press "$M" args project 'x y' >/dev/null
ok "a project recipe's line" "$(cat "$TMUX_LOG")" \
    "$(printf '%s\n' send-keys -t "$M" "cd '$TMP/Widget' && JUST_CALLER_PANE='$M' just 'args' 'x y' 'plain'" Enter)"
press "$M" gargs global 'x y' >/dev/null
ok "a global recipe's line" "$(cat "$TMUX_LOG")" \
    "$(printf '%s\n' send-keys -t "$M" "cd '$TMP/Widget' && JUST_CALLER_PANE='$M' just -g 'gargs' 'x y' 'plain'" Enter)"

# --- arguments arrive byte for byte ---------------------------------------------
NASTY="it's \"\$HOME\" \`id\` \$(id) \\ end"
for KIND in host lab; do
    M=$(new_pane)
    ok "$KIND: a typed line passes shell characters through" "$(press "$M" args project "$NASTY")" "[$NASTY][plain]"
    make_busy "$M"
    ok "$KIND: a foreground split passes shell characters through" "$(press "$M" args project "$NASTY")" "[$NASTY][plain]"
    ok "$KIND: a background dispatch passes shell characters through" "$(press "$M" bgargs project "$NASTY")" "[$NASTY]"
done

cd "$QUOTED"
KIND=host
M=$(new_pane)
ok "a directory with an apostrophe takes a typed line" "$(press "$M" here)" "$M $QUOTED"
make_busy "$M"
ok "a directory with an apostrophe takes a foreground split" "$(press "$M" here | cut -d' ' -f2-)" "$QUOTED"
ok "a directory with an apostrophe takes a background dispatch" "$(press "$M" bgargs project x)" "[x]"
M=$(new_pane)
ok "a directory with an apostrophe takes a takeover of the caller" \
    "$(press "$M" takeover project x)|$(grep -c send-keys "$TMUX_LOG")" "[x]|1"
make_busy "$M"
ok "a directory with an apostrophe takes a takeover that falls back to a dispatch pane" \
    "$(press "$M" takeover project x)|$(grep -c respawn-pane "$TMUX_LOG")" "[x]|1"

report
