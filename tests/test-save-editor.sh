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
mkdir -p "$TMUX_TMPDIR" "$TMP/bin" "$TMP/no-ps" "$TMP/client" "$TMP/calls"
trap 'tmux kill-server 2>/dev/null || true; rm -rf "$TMP"' EXIT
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
    echo "TMUX=\$TMUX \$*" >> "\$CASE_DIR/calls"
    exit 1
fi
exec "$real_tmux" "\$@"
STUB
chmod +x "$TMP/calls/"*

# save_logged <ssh-outcome> [pane-id] — run the script with the stand-ins on PATH.
save_logged() {
    CASE_DIR=$case_dir SSH_STUB=$1 PATH="$TMP/calls:$PATH" save-editor.sh "${@:2}" <<< "caller input"
}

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

tmux -f /dev/null new-session -d -s scratch sleep 30
f9=$'\e[20'

open_pane direct micro "$TMP/read-keys"
ok "tmux identifies direct micro" "$(tmux display-message -p '#{pane_current_command}')" micro
PATH="$TMP/no-ps:$PATH" save-editor.sh
check_keys "$f9" "direct micro receives F9 even without ps"

open_pane nested bash "$TMP/pane" nested micro "$TMP/read-keys"
ok "tmux identifies the ancestor of nested micro" "$(tmux display-message -p '#{pane_current_command}')" bash
"$SCRIPT_DIR/../tmux/close-pane.sh"
fails tmux list-panes -t scratch:nested
ok "close-pane sends F9 to nested micro before closing" "$(cat "$case_dir/keys" 2>/dev/null || true)" "$f9"

open_pane no-editor bash "$TMP/pane" nested "micro helper" "$TMP/read-keys"
save-editor.sh
check_keys x "pane without micro receives no key"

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

open_pane master-gone "$TMP/client/ssh" "$TMP/read-keys"
tmux set-option -p @remote_micro "$remote"
save_logged gone
ok "a missing master ends the wait at once, with a warning" "$(cat "$case_dir/calls")" "$round_trip"$'\n'"$unconfirmed"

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
    save_logged answers
    ok "$scenario micro is saved without ssh" "$(cat "$case_dir/calls")" "sleep 0.2"
done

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
    PATH="$editor_path" save-editor.sh "$target"
    tmux send-keys -t "$target" -l 'x~'
    wait_for_file "$target_dir/keys"
    ok "$scenario receives F9" "$(cat "$target_dir/keys")" "$f9"
    check_keys x "the current pane receives no F9 for $scenario"
done

report
