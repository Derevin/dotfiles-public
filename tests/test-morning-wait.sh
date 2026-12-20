#!/usr/bin/env bash
# Unit tests for morning-wait.sh: the detached step of the `go` bootstrap. It
# waits for sync, then focuses the sync window when sync failed.
#
# Self-contained: no real sync or tmux. `sync.sh` and `tmux` are faked on a
# prepended PATH, each logging its call to $CALLS, so the order the log records
# is the order morning-wait.sh ran them. The sync fake exits FAKE_SYNC_RC, so
# both outcomes can be driven.
# Usage: test-morning-wait.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the morning-wait.sh unit tests."
    echo "Usage: test-morning-wait.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
MW="$SCRIPT_DIR/../tmux/morning-wait.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

BIN="$TMP/bin"
mkdir -p "$BIN"
export PATH="$BIN:$PATH"
export CALLS="$TMP/calls"

cat > "$BIN/sync.sh" <<'EOF'
#!/usr/bin/env bash
echo "sync:$*" >> "$CALLS"
exit "${FAKE_SYNC_RC:-0}"
EOF
cat > "$BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux:$*" >> "$CALLS"
EOF
chmod +x "$BIN/sync.sh" "$BIN/tmux"

# --- clean sync: wait, focus left alone ---------------------------------------
: > "$CALLS"
FAKE_SYNC_RC=0 "$MW" 12345 @12; rc=$?
ok "exit 0 on a clean sync" "$rc" 0
ok "clean sync: waits, leaves focus alone" "$(cat "$CALLS")" "sync:--wait 12345"

# --- failed sync: wait, then focus the sync window ----------------------------
: > "$CALLS"
FAKE_SYNC_RC=1 "$MW" 999 @12; rc=$?
ok "exit 0 on a failed sync" "$rc" 0
ok "failed sync: waits, focuses the sync window" "$(cat "$CALLS")" \
    "$(printf '%s\n' "sync:--wait 999" "tmux:select-window -t @12")"

# --- extra arguments are refused ----------------------------------------------
: > "$CALLS"
"$MW" 1 @12 extra >/dev/null 2>&1; rc=$?
ok "extra arguments exit 2" "$rc" 2
ok "extra arguments run nothing" "$(cat "$CALLS")" ""

# --- a failing select-window must not fail the bootstrap ----------------------
cat > "$BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux:$*" >> "$CALLS"
exit 1
EOF
chmod +x "$BIN/tmux"
: > "$CALLS"
FAKE_SYNC_RC=1 "$MW" 1 @12; ok "survives a missing sync window" "$?" 0

report
