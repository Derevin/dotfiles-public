#!/usr/bin/env bash
# Integration test for go.sh. Fake sync, tmux, replay, and the workspace and lab
# openers on PATH. The real morning-wait.sh exercises
# the detached handoff after replay.
# Usage: test-go.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the go.sh morning-bootstrap integration tests."
    echo "Usage: test-go.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
GO="$SCRIPT_DIR/../tmux/go.sh"
MW_REAL="$SCRIPT_DIR/../tmux/morning-wait.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

BIN="$TMP/bin"
mkdir -p "$BIN"
export PATH="$BIN:$PATH"
export CALLS="$TMP/calls"
export XDG_RUNTIME_DIR="$TMP/run"
mkdir -p "$XDG_RUNTIME_DIR"
# Fake tmux owns every command issued under this marker.
export TMUX="fake"
unset TMUX_PANE

cp "$MW_REAL" "$BIN/morning-wait.sh"
chmod +x "$BIN/morning-wait.sh"

# Go must call none of these; each logs so a call shows up.
for name in workspace-dotfiles.sh launchpad.sh; do
    { echo '#!/usr/bin/env bash'; echo "echo \"${name%%.sh}:\$*\" >> \"\$CALLS\""; } > "$BIN/$name"
    chmod +x "$BIN/$name"
done
# A cold boot can delay the detach past go's respawn of its own pane.
REAL_SETSID=$(command -v setsid)
cat > "$BIN/setsid" <<EOF
#!/usr/bin/env bash
[[ \${GO_SLOW_SETSID:-0} == 1 ]] && sleep 0.5
exec "$REAL_SETSID" "\$@"
EOF
cat > "$BIN/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    display-message) echo @12 ;;
    list-windows)
        if [[ ${GO_HAS_RECORD:-0} == 1 ]]; then echo "tmux:$*" >> "$CALLS"; fi
        echo @12
        if [[ ${GO_WINDOW_COUNT:-1} == 2 ]]; then echo @13; fi ;;
    show-options) exit 1 ;;
    set-option)
        echo "tmux:$*" >> "$CALLS"
        if [[ $2 == -so && ${GO_REPLAYED:-0} == 1 ]]; then exit 1; fi
        ;;
    respawn-pane)
        echo "tmux:$*" >> "$CALLS"
        # Respawning hangs up the pane, which signals go's process group.
        read -r stat < "/proc/$PPID/stat"
        read -ra fields <<< "${stat##*) }"
        kill -HUP -- "-${fields[2]}" ;;
    *) echo "tmux:$*" >> "$CALLS" ;;
esac
EOF
cat > "$BIN/tmux-state.sh" <<'EOF'
#!/usr/bin/env bash
[[ ${GO_HAS_RECORD:-0} == 1 ]] || exit 3
echo "tmux-state:$*" >> "$CALLS"
if [[ $1 == restore ]]; then exit "${GO_RESTORE_RC:-0}"; fi
EOF
# sync.sh returns at once (no real wait) and exits FAKE_SYNC_RC, so the clean
# and failed outcomes can both be driven.
cat > "$BIN/sync.sh" <<'EOF'
#!/usr/bin/env bash
echo "sync:$*" >> "$CALLS"
exit "${FAKE_SYNC_RC:-0}"
EOF
chmod +x "$BIN/setsid" "$BIN/tmux" "$BIN/tmux-state.sh" "$BIN/sync.sh"

# The detached waiter outlives go.sh. Wait for its sync wait and allow time for
# the selection of the sync window on failure. Go gets its own process group,
# as in a pane, so the fake respawn's hangup cannot reach the test.
run_go() {
    : > "$CALLS"
    { "$REAL_SETSID" -w "$GO" >/dev/null 2>"$TMP/go.err"; } 2>/dev/null
    GO_RC=$?
    for _ in $(seq 1 50); do
        grep -q '^sync:' "$CALLS" && { sleep 0.3; return 0; }
        sleep 0.1
    done
    return 0
}
openers() { grep -cE '^(workspace-dotfiles|launchpad):' "$CALLS"; }

# --- no record: sync in the caller pane, nothing else -------------------------
FAKE_SYNC_RC=0 run_go
ok "bare: runs sync in place" "$(grep -v '^tmux' "$CALLS")" "sync:"
ok "bare: opens no workspace or labs" "$(openers)" 0
ok "bare: exits with sync's status" "$GO_RC" 0
FAKE_SYNC_RC=1 run_go
ok "bare: a failed sync fails go" "$GO_RC" 1
ok "bare: a failed sync moves no focus" "$(grep -c '^tmux:select-window' "$CALLS")" 0

# --- replay: windows first, then the caller pane becomes the sync dispatch ----
export TMUX_PANE=%7 GO_HAS_RECORD=1
FAKE_SYNC_RC=0 run_go
replay_epoch=$(sed -n 's/^tmux-state:restore --after-update //p' "$CALLS")
ok "go replay: uses one epoch for replay and sync wait" \
    "$(grep '^sync:' "$CALLS")" "sync:--wait ${replay_epoch:-missing}"
ok "go replay: sync takes over the invoking pane after restore" \
    "$(grep -E '^(tmux:set-option -pt|tmux-state:restore|tmux:respawn-pane)' "$CALLS")" \
    "$(printf '%s\n' 'tmux:set-option -pt %7 remain-on-exit failed' \
        "tmux-state:restore --after-update ${replay_epoch:-missing}" \
        'tmux:set-option -pt %7 remain-on-exit failed' 'tmux:respawn-pane -k -t %7 sync.sh')"
ok "go replay: opens no workspace or labs" "$(openers)" 0
ok "go replay: a clean sync moves no focus" "$(grep -c '^tmux:select-window' "$CALLS")" 0

FAKE_SYNC_RC=1 run_go
ok "go replay: failure focuses the sync window ID" \
    "$(grep '^tmux:select-window' "$CALLS")" 'tmux:select-window -t @12'

FAKE_SYNC_RC=1 GO_SLOW_SETSID=1 run_go
ok "go replay: the waiter survives a respawn before it detaches" \
    "$(grep '^tmux:select-window' "$CALLS")" 'tmux:select-window -t @12'

# --- no replay on this server: sync in place ----------------------------------
GO_RESTORE_RC=1 run_go
ok "failed replay clears the attempt and runs sync in place" \
    "$(grep -E '^(tmux:set-option -pu|tmux:set-option -su|tmux:respawn-pane|sync:)' "$CALLS")" \
    "$(printf '%s\n' 'tmux:set-option -put %7 remain-on-exit' 'tmux:set-option -su @tmux-state-replayed' 'sync:')"
ok "failed replay opens no workspace or labs" "$(openers)" 0

GO_WINDOW_COUNT=2 run_go
ok "go with multiple windows: runs sync rather than replaying" \
    "$(grep -E '^(tmux:list-windows|tmux-state:restore|sync:)' "$CALLS")" \
    "$(printf '%s\n' 'tmux:list-windows -a -F #{window_id}' 'sync:')"

GO_REPLAYED=1 run_go
ok "go after replay with only one window: runs sync rather than replaying" \
    "$(grep -E '^(tmux:set-option -so|tmux-state:restore|sync:)' "$CALLS")" \
    "$(printf '%s\n' 'tmux:set-option -so @tmux-state-replayed 1' 'sync:')"

# --- pane-lib.sh missing: nothing to hand the pane over with, so no replay ----
mkdir "$TMP/no-lib"
cp "$GO" "$TMP/no-lib/go.sh"
GO="$TMP/no-lib/go.sh" run_go
ok "go without pane-lib.sh: runs sync in place and marks and restores nothing" \
    "$(grep -E '^(tmux:set-option|tmux:respawn-pane|tmux-state:|sync:)' "$CALLS")" \
    "$(printf '%s\n' 'tmux-state:show' 'sync:')"
ok "go without pane-lib.sh: says so" "$(cat "$TMP/go.err")" 'go.sh: cannot find pane-lib.sh — not replaying'

report
