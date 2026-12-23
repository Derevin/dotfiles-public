#!/usr/bin/env bash
# Tests for the PATH .bashrc builds: ~/.local/bin comes first, ahead of
# ~/.cargo/bin, so a bare `cargo` is the wrapper and not rustup's own.
#
# Self-contained: HOME is a temp dir with a copy of rustup's ~/.cargo/env, so
# neither this machine's rustup nor its rc files take part.
# Usage: test-bashrc-path.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the .bashrc PATH order tests."
    echo "Usage: test-bashrc-path.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
RC="$SCRIPT_DIR/../bash/.bashrc"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# new_home <name> [local] [cargo] — a home with ~/.local/bin and/or ~/.cargo/env.
new_home() {
    local home="$TMP/$1" part; shift
    mkdir -p "$home"
    for part in "$@"; do
        case $part in
            local) mkdir -p "$home/.local/bin" ;;
            cargo)
                mkdir -p "$home/.cargo/bin"
                cat > "$home/.cargo/env" <<'EOF'
#!/bin/sh
case ":${PATH}:" in
    *:"$HOME/.cargo/bin":*)
        ;;
    *)
        export PATH="$HOME/.cargo/bin:$PATH"
        ;;
esac
EOF
                ;;
        esac
    done
}

# rc_path <home-name> <inherited PATH> — PATH after a non-interactive shell
# sources the rc. L and C stand for ~/.local/bin and ~/.cargo/bin, both ways.
# Anything the rc prints lands in the output, so it fails the comparison.
rc_path() {
    local home="$TMP/$1" in=":$2:" out
    in=${in//:L:/:$home/.local/bin:}; in=${in//:L:/:$home/.local/bin:}
    in=${in//:C:/:$home/.cargo/bin:}
    in=${in#:}; in=${in%:}
    out=$(env -i HOME="$home" PATH="$in" /bin/bash -c '. "$1"; printf %s "$PATH"' _ "$RC" 2>&1)
    out=${out//"$home/.local/bin"/L}
    printf '%s' "${out//"$home/.cargo/bin"/C}"
}

# entries <PATH> <entry> — how many times the entry is on it.
entries() { tr ':' '\n' <<<"$1" | grep -cxF -- "$2"; }

# without_own <PATH> — the PATH minus L and C: what the shell inherited.
without_own() { tr ':' '\n' <<<"$1" | grep -vxE 'L|C' | paste -sd:; }

new_home both local cargo
new_home no-local cargo
new_home no-cargo local

# Both directories land on PATH, once each, whether or not it carried them.
for inherited in /usr/bin:/bin L:/usr/bin:/bin C:L:/usr/bin:/bin; do
    out=$(rc_path both "$inherited")
    ok "from $inherited: ~/.local/bin once" "$(entries "$out" L)" 1
    ok "from $inherited: ~/.cargo/bin once" "$(entries "$out" C)" 1
    ok "from $inherited: the rest in order" "$(without_own "$out")" /usr/bin:/bin
done

# An inherited ~/.cargo/bin stays where it was.
out=$(rc_path both /x:C:/usr/bin)
ok "inherited entries keep their order" "$(tr ':' '\n' <<<"$out" | grep -vx L | paste -sd:)" /x:C:/usr/bin

# A missing piece adds nothing and prints nothing.
ok "no ~/.local/bin: not added" "$(rc_path no-local /usr/bin:/bin)" C:/usr/bin:/bin
ok "no ~/.cargo/env: ~/.cargo/bin not added" "$(rc_path no-cargo /usr/bin:/bin)" L:/usr/bin:/bin

# ~/.local/bin leads whatever the shell inherited.
ok "order: neither inherited" "$(rc_path both /usr/bin:/bin)" L:C:/usr/bin:/bin
ok "order: ~/.local/bin inherited" "$(rc_path both L:/usr/bin:/bin)" L:C:/usr/bin:/bin
ok "order: wrong order inherited" "$(rc_path both C:L:/usr/bin:/bin)" L:C:/usr/bin:/bin
ok "order: behind an unrelated entry" "$(rc_path both /x:L:C:/usr/bin)" L:/x:C:/usr/bin
ok "twice, apart: kept once, first" "$(rc_path both L:C:L:/usr/bin:/bin)" L:C:/usr/bin:/bin
ok "twice, adjacent: kept once, first" "$(rc_path both L:L:C:/usr/bin:/bin)" L:C:/usr/bin:/bin

report
