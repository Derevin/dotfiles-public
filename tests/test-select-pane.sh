#!/usr/bin/env bash
# Unit tests for select-pane.sh: a direction moves focus unless the pane sits on
# that edge of the window, a number selects by quadrant tag before index. A fake
# tmux on a prepended PATH answers the layout query from FAKE_PID/FAKE_LAYOUT and
# logs the selection.
# Usage: test-select-pane.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the select-pane.sh unit tests."
    echo "Usage: test-select-pane.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
export PATH="$TMP/bin:$PATH" CALLS="$TMP/calls"
cat > "$TMP/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  display-message) printf '%s %s\n' "$FAKE_PID" "$FAKE_LAYOUT" ;;
  list-panes)      printf '%s\n' "$FAKE_PANES" ;;
  select-pane)     printf '%s\n' "${*:2}" >> "$CALLS" ;;
  set-option)      printf 'arrow\n' >> "$CALLS" ;;
esac
EOF
chmod +x "$TMP/bin/tmux"

# go <pane-id> <layout> <arg> -> the selection, then "arrow" when the arrow is refreshed
go() {
    : > "$CALLS"
    FAKE_PID=$1 FAKE_LAYOUT=$2 FAKE_PANES=${FAKE_PANES:-} "$SCRIPT_DIR/../tmux/select-pane.sh" "$3"
    paste -sd' ' "$CALLS"
}

# 2x2: ids 0/3 on top, 1/2 on the bottom.
T='d45b,200x50,0,0[200x24,0,0{99x24,0,0,0,100x24,100,0,3},200x25,0,25{99x25,0,25,1,100x25,100,25,2}]'
edges() {
    local d out=""
    for d in L R U D; do [ -n "$(go "$1" "$2" "$d")" ] || out+=$d; done
    echo "$out"
}
ok "the top-left pane stops left and up"      "$(edges %0 "$T")" LU
ok "the top-right pane stops right and up"    "$(edges %3 "$T")" RU
ok "the bottom-left pane stops left and down" "$(edges %1 "$T")" LD
ok "the bottom-right pane stops right and down" "$(edges %2 "$T")" RD
ok "a sole pane stops everywhere" "$(edges %0 'abcd,200x50,0,0,0')" LRUD
ok "a middle column moves sideways only" \
    "$(edges %1 'abcd,200x50,0,0{66x50,0,0,0,66x50,67,0,1,65x50,134,0,2}')" UD
ok "a move keeps the zoom and refreshes the arrow" "$(go %0 "$T" R)" "-Z -R arrow"

ok "a number selects the pane with that quadrant tag" "$(FAKE_PANES=$'1 %5\n2 %6' go %0 "$T" 2)" "-Z -t %6 arrow"
ok "a number no pane is tagged with selects by index" "$(FAKE_PANES=$' %5\n %6' go %0 "$T" 2)" "-Z -t 2 arrow"

report
