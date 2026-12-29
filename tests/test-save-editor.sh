#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test saving foreground micro before a tmux pane closes."
    echo "Usage: test-save-editor.sh"
    exit 0
fi

command -v tmux >/dev/null || { echo "tmux not installed — skipping"; exit 0; }
[[ "$(uname -s)" == Linux ]] || { echo "Linux ps required — skipping"; exit 0; }
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
TMP=$(mktemp -d)
export TMUX_TMPDIR="$TMP/socket"
unset TMUX
# The report lives in micro's config directory: pinned, so no case touches yours.
export HOME="$TMP/home"
unset XDG_CONFIG_HOME MICRO_CONFIG_HOME
report="$HOME/.config/micro/save-report"
mkdir -p "$TMUX_TMPDIR" "$TMP/bin" "$TMP/no-ps" "$TMP/client" "$TMP/calls" "$TMP/close" "${report%/*}"
trap 'tmux kill-server 2>/dev/null || true; rm -rf "$TMP"' EXIT
real_micro=$(command -v micro || true)
export PATH="$TMP/bin:$PATH"
ln -s "$SCRIPT_DIR/../tmux/save-editor.sh" "$TMP/bin/save-editor.sh"

ln -s "$(command -v bash)" "$TMP/bin/micro"
ln -s micro "$TMP/bin/micro helper"
# A pane's ssh client, kept off PATH.
ln -s "$(command -v bash)" "$TMP/client/ssh"
cat > "$TMP/read-keys" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    background|suspended)
        printf '%s\n' "$$" > micro.pid.tmp
        mv micro.pid.tmp micro.pid
        if [[ "$1" == suspended ]]; then kill -STOP "$$"; fi
        read -r -t 10 <> idle
        exit
        ;;
esac
stty raw -echo
touch ready
IFS= read -r -d '~' keys
printf '%s' "$keys" > keys.tmp
mv keys.tmp keys
# As micro: ../reply is the report written after each key, with none when missing.
while [[ -f ../reply ]]; do
    cp ../reply "$(cat ../report-path)"
    IFS= read -r -t 10 -d '~' keys || break
    printf '%s' "$keys" >> keys
done
read -r -t 10 <> idle
STUB

cat > "$TMP/pane" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    nested) bash -c '"$1" "$2"; :' bash "$2" "$3" ;;
    background|suspended)
        if [[ "$1" == background ]]; then set -m; fi
        micro "$2" "$1" &
        micro_pid=$!
        trap 'kill -KILL "$micro_pid" 2>/dev/null || true' EXIT
        trap 'exit' HUP
        bash "$2"
        ;;
esac
:
STUB

cat > "$TMP/no-ps/ps" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'S+ micro'
exit 1
STUB
chmod +x "$TMP/no-ps/ps"

# Stand-ins that log each call. ssh waits for the pane's key, so its line shows
# which came first, and SSH_STUB picks how the round trip ends.
cat > "$TMP/calls/ssh" <<'STUB'
#!/usr/bin/env bash
for ((attempt = 0; attempt < 50; attempt++)); do
    [[ -f "$CASE_DIR/keys" ]] && break
    /bin/sleep 0.02
done
stdin=$(cat)
printf 'ssh key=%s stdin=%s %s\n' "$(cat "$CASE_DIR/keys" 2>/dev/null)" "$stdin" "$*" >> "$CASE_DIR/calls"
case "$SSH_STUB" in
    gone) exit 255 ;;
    hung) exec /bin/sleep 30 ;;
esac
echo "ssh returned" >> "$CASE_DIR/calls"
STUB
cat > "$TMP/calls/sleep" <<'STUB'
#!/usr/bin/env bash
echo "sleep $*" >> "$CASE_DIR/calls"
exec /bin/sleep "$@"
STUB
cat > "$TMP/calls/timeout" <<'STUB'
#!/usr/bin/env bash
echo "$1 $2" >> "$CASE_DIR/cap"
exec /usr/bin/timeout "$@"
STUB
real_tmux=$(command -v tmux)
cat > "$TMP/calls/tmux" <<STUB
#!/usr/bin/env bash
if [[ "\$1 \$2" == "display-message -d" ]]; then
    cat >/dev/null
    echo "TMUX=\$TMUX \$*" >> "\$CASE_DIR/calls"
    exit 1
fi
exec "$real_tmux" "\$@"
STUB
chmod +x "$TMP/calls/"*

# close-pane.sh beside a lab library that logs the cleanup.
cp "$SCRIPT_DIR/../tmux/close-pane.sh" "$TMP/close/"
echo 'lab_cleanup_pane() { echo "cleanup $1" >> "$CASE_DIR/calls"; }' > "$TMP/close/lab-view-lib.sh"

# save_logged <ssh-outcome> [pane-id] — run the script with the stand-ins on PATH.
save_logged() {
    CASE_DIR=$case_dir SSH_STUB=$1 PATH="$TMP/calls:$PATH" save-editor.sh "${@:2}" <<< "caller input"
}

# close_logged <ssh-outcome> — the same for close-pane.sh, on the current pane.
close_logged() {
    CASE_DIR=$case_dir SSH_STUB=$1 PATH="$TMP/calls:$PATH" "$TMP/close/close-pane.sh" </dev/null
}

# micro_reports [unsaved] — what the stand-in micro writes after SaveAll: the
# argument, or no report without one. A report of 0 from an earlier save is there.
micro_reports() {
    echo 0 > "$report"
    echo "$report" > "$TMP/report-path"
    rm -f "$TMP/reply"
    [[ $# == 0 ]] || printf '%s' "$1" > "$TMP/reply"
}

# Calls other than the short sleeps between looks at the report.
calls() { grep -vx 'sleep 0.02' "$case_dir/calls" 2>/dev/null || true; }
rc_of() { local rc=0; "$@" || rc=$?; echo "$rc"; }

wait_for_file() {
    local file=$1 attempt
    for ((attempt = 0; attempt < 150; attempt++)); do
        [[ -f "$file" ]] && return
        sleep 0.02
    done
    printf 'Timed out waiting for %s\n' "$file" >&2
    return 1
}

open_pane() {
    local scenario=$1
    shift
    case_dir="$TMP/$scenario"
    mkdir "$case_dir"
    mkfifo "$case_dir/idle"
    tmux new-window -t scratch -n "$scenario" -c "$case_dir" -- "$@"
    wait_for_file "$case_dir/ready"
}

check_keys() {
    local expected=$1
    tmux send-keys -l 'x~'
    wait_for_file "$case_dir/keys"
    ok "$2" "$(cat "$case_dir/keys")" "$expected"
}

tmux -f /dev/null new-session -d -s scratch sleep 300
f9=$'\e[20'
# A message needs an attached client.
mkfifo "$TMP/client-in"
exec 9<>"$TMP/client-in"
attach() {
    local attempt before
    before=$(tmux list-clients -t "$1" -F x)
    tmux -C attach-session -t "$1" <&9 >/dev/null 2>&1 &
    for ((attempt = 0; attempt < 150; attempt++)); do
        [[ "$(tmux list-clients -t "$1" -F x)" == "$before" ]] || break
        sleep 0.02
    done
    tmux list-clients -t "$1" -F '#{client_name}'
}

micro_reports 0
open_pane direct micro "$TMP/read-keys"
ok "tmux identifies direct micro" "$(tmux display-message -p '#{pane_current_command}')" micro
ok "direct micro that saved may be closed, even without ps" "$(PATH="$TMP/no-ps:$PATH" rc_of save-editor.sh)" 0
ok "direct micro receives F9 even without ps" "$(cat "$case_dir/keys")" "$f9"

open_pane nested bash "$TMP/pane" nested micro "$TMP/read-keys"
ok "tmux identifies the ancestor of nested micro" "$(tmux display-message -p '#{pane_current_command}')" bash
tmux set-option -p @lab hlab-tmp1
close_logged answers
fails tmux list-panes -t scratch:nested
ok "a confirmed close cleans up the lab's processes" "$(calls)" "cleanup hlab-tmp1"
ok "close-pane sends F9 to nested micro before closing" "$(cat "$case_dir/keys" 2>/dev/null || true)" "$f9"

open_pane no-editor bash "$TMP/pane" nested "micro helper" "$TMP/read-keys"
save-editor.sh
check_keys x "pane without micro receives no key"

open_pane no-editor-close bash "$TMP/pane" nested "micro helper" "$TMP/read-keys"
close_logged answers
fails tmux list-panes -t scratch:no-editor-close
ok "close-pane closes a pane without micro with no key and no wait" \
    "$(cat "$case_dir/keys" "$case_dir/calls" 2>/dev/null)" ""

open_pane failed-ps bash "$TMP/read-keys"
PATH="$TMP/no-ps:$PATH" save-editor.sh
check_keys x "failed ps leaves the pane alone"

open_pane untagged-ssh "$TMP/client/ssh" "$TMP/read-keys"
ok "tmux identifies the ssh client" "$(tmux display-message -p '#{pane_current_command}')" ssh
save-editor.sh
check_keys x "an untagged ssh pane receives no key"

remote="lab.coder $TMP/mux/lab.sock"
round_trip="ssh key=$f9 stdin= -o ControlPath=$TMP/mux/lab.sock -o ControlMaster=no -o ProxyCommand=false -o BatchMode=yes lab.coder -- true"
unconfirmed="TMUX= display-message -d 4000 micro: remote save not confirmed"
open_pane tagged-ssh "$TMP/client/ssh" "$TMP/read-keys"
tmux set-option -p @remote_micro "$remote"
save_logged answers
ok "a tagged pane gets F9, then a round trip, then time to write" "$(cat "$case_dir/calls")" \
    "$round_trip"$'\n'"ssh returned"$'\n'"sleep 0.2"

open_pane tagged-copy-mode "$TMP/client/ssh" "$TMP/read-keys"
target=$(tmux display-message -p '#{pane_id}')
tmux set-option -p @remote_micro "$remote"
tmux copy-mode -t "$target"
tmux select-window -t scratch:tagged-ssh
save_logged answers "$target"
ok "a tagged pane in copy mode gets F9, then a round trip, then time to write" "$(cat "$case_dir/calls")" \
    "$round_trip"$'\n'"ssh returned"$'\n'"sleep 0.2"

open_pane master-gone "$TMP/client/ssh" "$TMP/read-keys"
tmux set-option -p @remote_micro "$remote"
save_logged gone
ok "a missing master ends the wait at once, with a warning" "$(cat "$case_dir/calls")" "$round_trip"$'\n'"$unconfirmed"

open_pane master-gone-close "$TMP/client/ssh" "$TMP/read-keys"
tmux set-option -p @remote_micro "$remote"
close_logged gone
fails tmux list-panes -t scratch:master-gone-close
ok "close-pane closes a tagged pane whose round trip failed" "$(cat "$case_dir/calls")" "$round_trip"$'\n'"$unconfirmed"

open_pane hung "$TMP/client/ssh" "$TMP/read-keys"
tmux set-option -p @remote_micro "$remote"
started=${EPOCHREALTIME/[.,]/}
save_logged hung
elapsed=$((${EPOCHREALTIME/[.,]/} - started))
ok "a silent workspace is given up on, with a warning" "$(cat "$case_dir/calls")" "$round_trip"$'\n'"$unconfirmed"
ok "the wait is capped at 2 s" "$(cat "$case_dir/cap")" "2 ssh"
# The ceiling leaves room for a loaded machine. The hung ssh alone would take 30 s.
ok "the cap ends the wait, after $elapsed us" "$((elapsed >= 1900000 && elapsed < 6000000))" 1

open_pane dead "$TMP/client/ssh" "$TMP/read-keys"
tmux set-option -p @remote_micro "$remote"
tmux set-option -p remain-on-exit on
check_keys x "a live command reads the key"
echo > "$case_dir/idle"
for ((attempt = 0; attempt < 150; attempt++)); do
    [[ "$(tmux display-message -p '#{pane_dead}')" == 1 ]] && break
    sleep 0.02
done
ok "the tagged pane is dead" "$(tmux display-message -p '#{pane_dead}')" 1
save_logged gone
ok "a dead tagged pane has nothing to save" "$(cat "$case_dir/calls" 2>/dev/null)" ""

open_pane targeted-tagged "$TMP/client/ssh" "$TMP/read-keys"
target=$(tmux display-message -p '#{pane_id}')
target_dir=$case_dir
tmux set-option -p @remote_micro "$remote"
open_pane tagged-other bash "$TMP/read-keys"
CASE_DIR=$target_dir SSH_STUB=answers PATH="$TMP/calls:$PATH" save-editor.sh "$target"
ok "the target pane's tag is read, not the current one's" "$(sed -n 1p "$target_dir/calls")" "$round_trip"
check_keys x "the current pane receives no F9 for a tagged target"

for scenario in local-direct local-nested; do
    if [[ "$scenario" == local-direct ]]; then
        open_pane "$scenario" micro "$TMP/read-keys"
    else
        open_pane "$scenario" bash "$TMP/pane" nested micro "$TMP/read-keys"
    fi
    ok "$scenario micro may be closed once it reports" "$(rc_of save_logged answers)" 0
    ok "$scenario micro is saved without ssh or a fixed wait" "$(calls)" ""
done

discard="micro: unsaved changes, Alt+w again to discard"
silent="micro: save not confirmed, Alt+w again to close"
said() { echo "TMUX= display-message -d 4000 -c $client $1"; }
client=$(attach scratch)

micro_reports 1
open_pane unsaved bash "$TMP/pane" nested micro "$TMP/read-keys"
tmux set-option -p @lab hlab-tmp1
ok "close-pane ends 0 on a refusal" "$(rc_of close_logged answers)" 0
refused_at=${EPOCHREALTIME/[.,]/}
ok "a refused pane stays" "$(tmux display-message -p -t scratch:unsaved '#{window_name}')" unsaved
ok "unsaved changes are named to the pane's client, with no lab cleanup" "$(calls)" "$(said "$discard")"
rm "$case_dir/calls"
# A press queued behind the wait runs at once. Retried when a slow run misses that.
for ((attempt = 0; attempt < 20; attempt++)); do
    queued_at=$((${EPOCHREALTIME/[.,]/} / 1000))
    tmux set-option -p @save_refused "$queued_at"
    rc=$(rc_of save_logged answers)
    ((${EPOCHREALTIME/[.,]/} / 1000 - queued_at >= 300)) || break
done
ok "a press queued before the message does not close" "$rc" 1
sleep 0.3
ok "a second press may close" "$(rc_of save_logged answers)" 0
ok "a second press neither waits nor speaks" "$(cat "$case_dir/calls" 2>/dev/null)" ""
ok "a second press sends no key" "$(cat "$case_dir/keys")" "$f9"
ok "both presses fell inside 4 s" "$((${EPOCHREALTIME/[.,]/} - refused_at < 4000000))" 1
sleep 4.1
ok "a press after 4 s is refused on its own save" "$(rc_of save_logged answers)" 1
ok "a press after 4 s saves again" "$(cat "$case_dir/keys")" "$f9$f9"
open_pane unsaved-other bash "$TMP/pane" nested micro "$TMP/read-keys"
ok "a refusal counts for its own pane only" "$(rc_of save_logged answers)" 1

micro_reports
open_pane silent micro "$TMP/read-keys"
started=${EPOCHREALTIME/[.,]/}
ok "an earlier save's report does not confirm this one" "$(rc_of save_logged answers)" 1
elapsed=$((${EPOCHREALTIME/[.,]/} - started))
ok "a missing report is named" "$(calls)" "$(said "$silent")"
ok "a missing report is given up on, after $elapsed us" "$((elapsed >= 1900000 && elapsed < 6000000))" 1

micro_reports ""
open_pane empty-report micro "$TMP/read-keys"
ok "an empty report refuses the close" "$(rc_of save_logged answers)" 1
ok "an empty report is no report" "$(calls)" "$(said "$silent")"

micro_reports
open_pane late-report micro "$TMP/read-keys"
touch "$case_dir/calls"
looks() { grep -cx 'sleep 0.02' "$case_dir/calls" || true; }
# Two more looks after the file is emptied: the first can predate it.
fill_after_empty_read() {
    local attempt seen
    wait_for_file "$case_dir/keys"
    : > "$report"
    seen=$(looks)
    for ((attempt = 0; attempt < 90; attempt++)); do
        (($(looks) < seen + 2)) || break
        sleep 0.02
    done
    echo 0 > "$report"
}
fill_after_empty_read &
ok "a report filled in later confirms" "$(rc_of save_logged answers)" 0

micro_reports
open_pane bystander bash "$TMP/read-keys"
open_pane switched micro "$TMP/read-keys"
{ wait_for_file "$case_dir/keys"; tmux select-window -t scratch:bystander; echo 0 > "$report"; } &
close_logged answers
fails tmux list-panes -t scratch:switched
ok "close-pane leaves a pane selected during the save alone" \
    "$(tmux display-message -p -t scratch:bystander '#{window_name}')" bystander

open_pane dead-micro micro -c 'touch ready; read -r _'
tmux set-option -p remain-on-exit on
tmux send-keys Enter
for ((attempt = 0; attempt < 150; attempt++)); do
    [[ "$(tmux display-message -p '#{pane_dead}')" != 1 ]] || break
    sleep 0.02
done
ok "tmux still names a dead pane's micro" "$(tmux display-message -p '#{pane_dead} #{pane_current_command}')" "1 micro"
ok "a dead micro pane may be closed" "$(rc_of save_logged answers)" 0

if [[ $EUID != 0 ]]; then
    micro_reports
    chmod a-w "${report%/*}"
    open_pane stuck-report micro "$TMP/read-keys"
    ok "a report that cannot be removed confirms nothing" "$(rc_of save_logged answers)" 1
    chmod u+w "${report%/*}"
fi

micro_reports 0
open_pane copy-mode micro "$TMP/read-keys"
tmux copy-mode
ok "micro behind copy mode is saved" "$(rc_of save_logged answers)" 0
ok "copy mode does not take the key" "$(cat "$case_dir/keys" 2>/dev/null)" "$f9"

for scenario in xdg-config micro-config; do
    micro_reports 0
    mkdir -p "$TMP/$scenario-home/micro"
    echo "$TMP/$scenario-home/micro/save-report" > "$TMP/report-path"
    open_pane "$scenario" micro "$TMP/read-keys"
    if [[ "$scenario" == xdg-config ]]; then
        rc=$(XDG_CONFIG_HOME="$TMP/$scenario-home" rc_of save-editor.sh)
    else
        rc=$(XDG_CONFIG_HOME="$TMP/elsewhere" MICRO_CONFIG_HOME="$TMP/$scenario-home/micro" rc_of save-editor.sh)
    fi
    ok "$scenario: the report is read from micro's config directory" "$rc" 0
done
micro_reports 0

open_pane background bash "$TMP/pane" background "$TMP/read-keys"
wait_for_file "$case_dir/micro.pid"
save-editor.sh
check_keys x "background micro leaves the foreground reader alone"

open_pane suspended bash "$TMP/pane" suspended "$TMP/read-keys"
wait_for_file "$case_dir/micro.pid"
for ((attempt = 0; attempt < 150; attempt++)); do
    state=$(ps -o stat= -p "$(cat "$case_dir/micro.pid")")
    [[ "$state" == T*+* ]] && break
    sleep 0.02
done
[[ "$state" == T*+* ]] || { echo "Expected a stopped foreground micro, got $state" >&2; exit 1; }
save-editor.sh
check_keys x "suspended micro leaves the foreground reader alone"

for scenario in targeted-direct targeted-nested; do
    if [[ "$scenario" == targeted-direct ]]; then
        open_pane "$scenario" micro "$TMP/read-keys"
        editor_path="$TMP/no-ps:$PATH"
    else
        open_pane "$scenario" bash "$TMP/pane" nested micro "$TMP/read-keys"
        editor_path="$PATH"
    fi
    target=$(tmux display-message -p '#{pane_id}')
    target_dir=$case_dir
    open_pane "$scenario-other" bash "$TMP/read-keys"
    ok "$scenario may be closed" "$(PATH="$editor_path" rc_of save-editor.sh "$target")" 0
    ok "$scenario receives F9" "$(cat "$target_dir/keys")" "$f9"
    check_keys x "the current pane receives no F9 for $scenario"
done

micro_reports 1
open_pane targeted-refusal micro "$TMP/read-keys"
target=$(tmux display-message -p '#{pane_id}')
target_dir=$case_dir
open_pane targeted-refusal-other bash "$TMP/read-keys"
tmux copy-mode -t "$target"
ok "a targeted pane is refused" "$(rc_of save_logged answers "$target")" 1
ok "a targeted pane leaves copy mode for the key" "$(cat "$target_dir/keys" 2>/dev/null)" "$f9"
ok "the current pane is not marked refused" "$(tmux show-options -pqv @save_refused)" ""
sleep 0.3
ok "a second press on a targeted pane may close" "$(rc_of save_logged answers "$target")" 0

# The report itself comes from micro, through init.lua.
if [[ -n "$real_micro" ]]; then
    cp -r "$SCRIPT_DIR/../micro/." "${report%/*}/"
    # F8 splits off a terminal, F7 an unnamed modified buffer; both return to the file.
    sed -i 's/"F9": "SaveAll",/& "F8": "lua:initlua.splitTerminal", "F7": "lua:initlua.splitUnsaved",/' "${report%/*}/bindings.json"
    cat >> "${report%/*}/init.lua" <<'LUA'
function splitTerminal(bp)
    bp:HandleCommand("vsplit")
    micro.CurPane():HandleCommand("term")
    micro.Tabs().List[1]:SetActive(0)
    return true
end
function splitUnsaved(bp)
    bp:HandleCommand("vsplit")
    micro.CurPane().Buf:Insert(buffer.Loc(0, 0), "scribble")
    micro.Tabs().List[1]:SetActive(0)
    return true
end
LUA
    # open_real <scenario> <text> — real micro on note.txt, with text typed in.
    open_real() {
        case_dir="$TMP/$1"
        mkdir "$case_dir"
        echo original > "$case_dir/note.txt"
        [[ "$1" != real-readonly ]] || chmod a-w "$case_dir/note.txt"
        tmux new-window -t scratch -n "$1" -c "$case_dir" -- "$real_micro" note.txt
        wait_for_screen original
        [[ "$1" != real-unnamed ]] || { tmux send-keys C-t; wait_for_screen "No name"; }
        tmux send-keys -l "$2"
        wait_for_screen "$2"
    }
    wait_for_screen() {
        for ((attempt = 0; attempt < 250; attempt++)); do
            [[ "$(tmux capture-pane -p)" != *"$1"* ]] || return 0
            sleep 0.02
        done
        printf 'Timed out waiting for "%s" on screen:\n%s\n' "$1" "$(tmux capture-pane -p)" >&2
        return 1
    }
    open_real real-saved "edit "
    ok "real micro reports a good save" "$(rc_of save_logged answers)" 0
    ok "the edit is on disk by then" "$(cat "$case_dir/note.txt")" "edit original"
    if [[ $EUID != 0 ]]; then
        open_real real-readonly "edit "
        rc_of save_logged answers >/dev/null
        ok "real micro reports a failed save" "$(calls)" "$(said "$discard")"
    fi
    open_real real-terminal "edit "
    tmux send-keys F8
    wait_for_screen "sh:"
    ok "a terminal split in real micro holds nothing unsaved" "$(rc_of save_logged answers)" 0
    # With a terminal open, micro can outlive the hangup that ends the others.
    kill -KILL "$(tmux display-message -p '#{pane_pid}')"
    open_real real-unnamed "scribble"
    rc_of save_logged answers >/dev/null
    ok "real micro reports a modified buffer with no name" "$(calls)" "$(said "$discard")"
    open_real real-other-tab "edit "
    tmux send-keys C-t
    wait_for_screen "No name"
    tmux send-keys -l scribble
    wait_for_screen scribble
    tmux send-keys C-o
    wait_for_screen "edit original"
    rc_of save_logged answers >/dev/null
    ok "real micro reports a modified buffer in another tab" "$(calls)" "$(said "$discard")"
    open_real real-other-split "edit "
    tmux send-keys F7
    wait_for_screen scribble
    rc_of save_logged answers >/dev/null
    ok "real micro reports a modified buffer in another split" "$(calls)" "$(said "$discard")"
fi

# Last, since a bare tmux can pick the second session from here on.
micro_reports 1
open_pane two-clients micro "$TMP/read-keys"
target=$(tmux display-message -p '#{pane_id}')
clients=$(attach scratch)
tmux new-session -d -s elsewhere sleep 300
attach elsewhere >/dev/null
rc_of save_logged answers "$target" >/dev/null
ok "two clients show the pane" "$(wc -l <<< "$clients")" 2
ok "every client showing the pane gets the message, and no other" "$(calls | sort)" \
    "$(while read -r client; do said "$discard"; done <<< "$clients" | sort)"

report
