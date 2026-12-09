#!/usr/bin/env bash
# Unit tests for nav.sh: step to the next/prev visible window, stopping at the
# ends. Runs against a fake tmux on a prepended PATH that answers from
# FAKE_WINDOWS (one index per line, empty = @hidden) and FAKE_CURRENT, and logs
# the select-window target.
# Usage: test-nav.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the nav.sh unit tests."
    echo "Usage: test-nav.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
NAV="$SCRIPT_DIR/../tmux/nav.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
export PATH="$TMP/bin:$PATH"
cat > "$TMP/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  list-windows)    printf '%s\n' "$FAKE_WINDOWS" ;;
  display-message) printf '%s\n' "$FAKE_CURRENT" ;;
  select-window)   printf '%s\n' "$3" ;;
esac
EOF
chmod +x "$TMP/bin/tmux"

# nav <windows> <current> <next|prev> -> selected index, empty when it stays put
nav() { FAKE_WINDOWS="$1" FAKE_CURRENT="$2" bash "$NAV" "$3"; }

W=$'1\n2\n3'
ok "next from middle"     "$(nav "$W" 2 next)" 3
ok "prev from middle"     "$(nav "$W" 2 prev)" 1
ok "next at last stays"   "$(nav "$W" 3 next)" ""
ok "prev at first stays"  "$(nav "$W" 1 prev)" ""

# Hidden windows are skipped.
H=$'1\n\n3'
ok "next skips hidden"    "$(nav "$H" 1 next)" 3
ok "prev skips hidden"    "$(nav "$H" 3 prev)" 1
# Trailing hidden window: the last visible one is still the end.
ok "next before hidden tail stays" "$(nav $'1\n2\n' 2 next)" ""

# From a hidden window: nearest visible in the direction, nothing past the ends.
ok "hidden caller next"   "$(nav "$H" 2 next)" 3
ok "hidden caller prev"   "$(nav "$H" 2 prev)" 1
ok "hidden last, next stays"  "$(nav $'1\n2\n' 3 next)" ""
ok "hidden last, prev escapes" "$(nav $'1\n2\n' 3 prev)" 2

# Multi-digit indices compare numerically.
ok "numeric compare"      "$(nav $'9\n10\n11' 9 next)" 10

ok "single window stays"  "$(nav 1 1 next)" ""

# Staying put must exit 0: run-shell takes over the pane to report a failure.
nav "$W" 3 next >/dev/null; ok "next at last exits 0" "$?" 0
nav "$W" 1 prev >/dev/null; ok "prev at first exits 0" "$?" 0

report
