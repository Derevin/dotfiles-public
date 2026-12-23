#!/usr/bin/env bash
# Unit test for the build-cost sweep's own-functions.py: which rows it sums under
# one name, which it leaves out, and that it refuses input it can't account for.
#
# Usage: test-own-functions.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Test how own-functions.py names and sums cargo llvm-lines rows."
    echo "Usage: test-own-functions.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
OWN="$SCRIPT_DIR/../claude/skills/build-cost-sweep/scripts/own-functions.py"

# table <total lines> <total copies> — rows on stdin as "<lines> <copies> <name>".
table() {
    printf '  Lines                 Copies               Function name\n'
    printf '  -----                 ------               -------------\n'
    printf '  %-21s %-20s (TOTAL)\n' "$1" "$2"
    while read -r lines copies name; do
        printf '  %7s (0.1%%,  0.2%%) %7s (0.0%%,  0.0%%)  %s\n' "$lines" "$copies" "$name"
    done
}
# name_of <row name> — the name a row of the crates game and all is summed under. The
# empty own row, last and cut off, keeps a foreign row from failing the script.
name_of() { table 7 1 <<< "7 1 $1"$'\n0 0 all::own' | "$OWN" game all | sed '1d;$d' | cut -f 4 || echo failed; }

while IFS='|' read -r what row name; do
    ok "$what" "$(name_of "$row")" "$name"
done <<'EOF'
a plain function keeps its path|game[fa793dfa089fef7e]::ui::panel::row|game::ui::panel::row
generic arguments go|game[fa793dfa089fef7e]::ui::attach::<bevy_ui[c90fb9e9bd034e6]::Node, alloc[446d15fa658b091b]::vec::Vec<u8>>|game::ui::attach
a function type among the arguments goes whole|game[fa793dfa089fef7e]::run::<fn(u8) -> core[dae7ea8d17805511]::option::Option<u8>>|game::run
generic arguments go from the middle of a path|game[fa793dfa089fef7e]::Pool<u8>::grow::<u16>|game::Pool::grow
closures count into their function|game[fa793dfa089fef7e]::ui::attach::<u8>::{closure#0}::{closure#1}|game::ui::attach
closures in the older name form count in too|game::ui::attach::{{closure}}|game::ui::attach
an impl for an own type keeps its type and trait|<game[fa793dfa089fef7e]::Item<u8> as serde_core[b0b396f8c2d97055]::ser::Serialize>::serialize::<ron[57042b1a9506de64]::Ser>|<game::Item as serde_core::ser::Serialize>::serialize
an own trait on a foreign type is own|<bevy_ecs[1fa793dfa089fef]::Commands as game[fa793dfa089fef7e]::Spawn>::spawn_slot::<u8>|<bevy_ecs::Commands as game::Spawn>::spawn_slot
an impl for a reference to an own type is own|<&game[fa793dfa089fef7e]::Grid as core[dae7ea8d17805511]::iter::traits::collect::IntoIterator>::into_iter|<&game::Grid as core::iter::traits::collect::IntoIterator>::into_iter
an impl for a mutable reference to an own type is own|<&mut game[fa793dfa089fef7e]::Grid as core[dae7ea8d17805511]::iter::traits::collect::IntoIterator>::into_iter|<&mut game::Grid as core::iter::traits::collect::IntoIterator>::into_iter
a test target's function is own|all[0a793dfa089fef7e]::helpers::app|all::helpers::app
an array type is not a crate hash|<game[fa793dfa089fef7e]::Grid as core[dae7ea8d17805511]::convert::From<[u8; 4]>>::from|<game::Grid as core::convert::From>::from
a foreign function over an own type is not own|core[dae7ea8d17805511]::ptr::drop_glue::<game[fa793dfa089fef7e]::Item>|
a foreign crate whose name starts alike is not own|gamepad[fa793dfa089fef7e]::poll|
EOF

out=$(table 1000 17 <<'EOF' | "$OWN" game
400 4 core[dae7ea8d17805511]::ptr::drop_glue::<game[fa793dfa089fef7e]::Item>
300 1 game[fa793dfa089fef7e]::ui::row
150 5 game[fa793dfa089fef7e]::attach::<u8>
100 6 game[fa793dfa089fef7e]::attach::<u16>
50 1 game[fa793dfa089fef7e]::attach::<u16>::{closure#0}
EOF
)
ok "rows of one function add up, its share is of the whole table, equal sizes sort by name" "$out" \
    "$(printf '1000\t100.00%%\t17\t(TOTAL)\n300\t30.00%%\t12\tgame::attach\n300\t30.00%%\t1\tgame::ui::row')"

err=$(table 1000 2 <<< '400 2 game::run' | "$OWN" game 2>&1 >/dev/null)
ok "rows that don't add up to the total are refused" "$?:$err" \
    "1:own-functions: rows add up to 400 lines, (TOTAL) says 1000"
err=$("$OWN" game < /dev/null 2>&1)
ok "input without a total is refused" "$?:$err" "1:own-functions: no (TOTAL) row on stdin"
err=$(table 7 1 <<< '7 1 game::run' | "$OWN" game-pkg other 2>&1 >/dev/null)
ok "crates that own no row are refused" "$?:$err" "1:own-functions: no function of game-pkg, other in the table"
table 7 1 <<< '7 1 game::run' | "$OWN" >/dev/null 2>&1
ok "no crate name is a usage error" "$?" 2
ok "help says what it reads" "$("$OWN" --help | grep -c '^Usage: cargo llvm-lines .*own-functions.py CRATE')" 1

report
