#!/usr/bin/env bash
# Tests for .bashrc's terminal-launch autogo: the tmux auto-start tags the session
# it creates, and that session's first pane runs `just go` after a countdown
# unless a key cancels it.
#
# Self-contained: no real tmux. Fake tmux/just on a prepended PATH log their
# args; HOME is a temp dir so no machine-local rc files load.
# Usage: test-bashrc-autogo.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the .bashrc autogo tests."
    echo "Usage: test-bashrc-autogo.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
RC="$SCRIPT_DIR/../bash/.bashrc"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"
mkdir -p "$BIN"
export LOG="$TMP/log"

cat > "$BIN/tmux" <<'EOF'
#!/usr/bin/env bash
echo "tmux $*" >> "$LOG"
[[ "$1" == has-session ]] && exit 1
exit 0
EOF
cat > "$BIN/just" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == --completions ]] && exit 0
echo "just $*" >> "$LOG"
EOF
chmod +x "$BIN/tmux" "$BIN/just"

# shell <stdin-cmd> [env...] — run an interactive shell on the rc with the fakes,
# fed by <stdin-cmd>'s output; prints the fakes' log.
shell() {
    local feed=$1; shift
    : > "$LOG"
    bash -c "$feed" | env -u TMUX -u TMUX_PANE -u DOTFILES_AUTOGO -u TERM \
        -u IN_CONTAINER -u CODER_AGENT_TOKEN -u VSCODE_RESOLVING_ENVIRONMENT \
        HOME="$TMP" PATH="$BIN:/usr/bin:/bin" "$@" \
        bash --noprofile --rcfile "$RC" -i >/dev/null 2>&1
    cat "$LOG"
}

# Outer shell (not in tmux): the session it creates carries the tag.
out=$(shell true TERM=xterm-256color)
ok "outer: session tagged" \
    "$(grep -cE '^tmux new-session -d -s [0-9]+ -e DOTFILES_AUTOGO=1$' <<<"$out")" 1

# No terminal (WSL's hidden systemd login shell): no tmux, so no unseen autogo.
out=$(shell true)
ok "outer: no TERM, no tmux" "$(grep -c '^tmux new-session' <<<"$out")" 0
out=$(shell true TERM=dumb)
ok "outer: dumb TERM, no tmux" "$(grep -c '^tmux new-session' <<<"$out")" 0

# Pane shell, no key within the countdown: runs `just go`, clears the tag.
out=$(shell 'sleep 3' TMUX=fake DOTFILES_AUTOGO=1)
ok "pane: timeout runs just go" "$(grep -c '^just go$' <<<"$out")" 1
ok "pane: tag cleared" \
    "$(grep -c '^tmux set-environment -u DOTFILES_AUTOGO$' <<<"$out")" 1

# A key cancels.
out=$(shell 'printf x; sleep 3' TMUX=fake DOTFILES_AUTOGO=1)
ok "pane: key cancels" "$(grep -c '^just go$' <<<"$out")" 0

# Untagged pane (new window/split): nothing.
out=$(shell 'sleep 3' TMUX=fake)
ok "pane: untagged is inert" "$(grep -c '^just' <<<"$out")" 0

report
