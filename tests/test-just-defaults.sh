#!/usr/bin/env bash
# What just.sh passes for params with defaults, against a real just: the dump
# or header a default is read from is just's own, and a default left out is
# just's to apply. test-just-params.sh covers the choosers with a stub.
#
# A literal default is passed as written. One that is an expression can't be
# known here, so it is left to just where argument order allows, and asked for
# where a later argument has to follow it.
#
# TMUX_TMPDIR points inside the temp dir and TMUX is unset, so the JUST_CALLER
# lookup reaches no server and the recipe runs inline.
#
# Usage: test-just-defaults.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the just.sh default-value test (literal and expression defaults)."
    echo "Usage: test-just-defaults.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
for cmd in just jq; do
    command -v "$cmd" >/dev/null || { echo "$cmd not installed — skipping"; exit 0; }
done

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMUX_TMPDIR="$TMP/tmux" HOME="$TMP/home" JUST_LOG="$TMP/just.log" REAL_JUST
REAL_JUST=$(command -v just)
mkdir -p "$TMUX_TMPDIR" "$HOME" "$TMP/bin" "$TMP/work"
unset TMUX TMUX_PANE XDG_CONFIG_HOME

cat > "$TMP/bin/just" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$JUST_LOG"
[[ -z "${NO_DUMP:-}" || "$*" != *--dump* ]] || exit 1
exec "$REAL_JUST" "$@"
STUB
# The recipe list is the call carrying --expect; any other takes the top entry.
cat > "$TMP/bin/fzf" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *--expect=*)
        rows=$(cat)
        [ -z "${PREVIEW_OUT:-}" ] || {
            : > "$JUST_LOG"
            bash "$PREVIEW_SCRIPT" --preview project "$FZF_PICK" > "$PREVIEW_OUT"
            cp "$JUST_LOG" "$PREVIEW_OUT.calls"
        }
        printf '%s\n' "${FZF_KEY:-}"
        grep -m1 -E "^project +$FZF_PICK( |$)" <<< "$rows" ;;
    *) head -1 ;;
esac
STUB
chmod +x "$TMP/bin"/*
export PATH="$TMP/bin:$PATH" PREVIEW_SCRIPT="$SCRIPT_DIR/../tmux/just.sh"

cat > "$TMP/work/justfile" <<'JUST'
set positional-arguments

plain a b='hello world' c="q":
    @printf '[%s]' "$@"; echo

escapes a="back\\slash \"q\" tab\tend":
    @printf '[%s]' "$@"; echo

expr a d=env("X_UNSET", "from just"):
    @printf '[%s]' "$@"; echo

tail d=env("X_UNSET", "from just") e='two words':
    @printf '[%s]' "$@"; echo

two d=env("X_UNSET", "d") e=("e" + "f") g='g':
    @printf '[%s]' "$@"; echo

off d=env("X_UNSET", "d") e=("e" + "f") g='g':
    @printf '[%s]' "$@"; echo
_off-g:
    @echo other

same d=env("X_UNSET", "from just") g='g':
    @printf '[%s]' "$@"; echo
_same-g:
    @echo g

filled d=env("X_UNSET", "from just"):
    @printf '[%s]' "$@"; echo
_filled-d:
    @echo chosen

rest a='one' *more:
    @printf '[%s]' "$@"; echo

exported $a b='bee':
    @printf '[%s]' "$@"; echo

alias al := filled
_al-d:
    @echo aliased

must a:
    @printf '[%s]' "$@"; echo
_must-a:
    @echo picked

word a b='one':
    @printf '[%s]' "$@"; echo

decoy b='x host=y':
    @printf '[%s]' "$@"; echo
_decoy-host:
    @echo wrong
JUST
cd "$TMP/work"

# enter <recipe> [typed] / optional <recipe> [typed] — Enter and ctrl-o on it;
# what the recipe received, or nothing when it did not run.
enter() { pick "" "$@"; }
optional() { pick ctrl-o "$@"; }
pick() {
    OUT=$(FZF_KEY=$1 FZF_PICK=$2 bash "$SCRIPT_DIR/../tmux/just.sh" <<< "${3:-}" 2>&1)
    grep -E '^\[.*\]$' <<< "$OUT" | grep -v 'press any key'
}

ok "quoted defaults are passed as just reads them" "$(enter plain typed)" "[typed][hello world][q]"
ok "a default's escapes are resolved once" "$(enter escapes)" "$(printf '[back\\slash "q" tab\tend]')"
ok "a trailing expression default is left to just" "$(enter expr typed)" "[typed][from just]"
ok "literals after an expression default are left out with it" "$(enter tail)" "[from just][two words]"
ok "every default after the first expression is left out" "$(enter two)" "[d][ef][g]"
ok "a value chosen after an expression default has it asked for" \
    "$(enter off $'one\ntwo')" "[one][two][other]"
enter off $'one\ntwo' >/dev/null
ok "the question names the param and that it has a default" \
    "$(grep -o '[a-z]* \[expression default\]: ' <<< "$OUT" | paste -sd'|')" \
    "d [expression default]: |e [expression default]: "
ok "an empty answer to it aborts" "$(enter off)|$(FZF_PICK=off bash "$PREVIEW_SCRIPT" <<< '' | grep -c aborted)" "|1"
ok "a choice equal to the literal default needs no question" "$(enter same)" "[from just][g]"
ok "a chooser fills an expression default" "$(enter filled)" "[chosen]"
ok "a variadic is not asked for" "$(enter rest)" "[one]"
ok "an exported param is asked for like any other" "$(enter exported typed)" "[typed][bee]"

ok "ctrl-o: an empty answer leaves an expression default to just" "$(optional expr $'typed\n')" "[typed][from just]"
optional expr $'typed\n' >/dev/null
ok "ctrl-o: the question says the default is an expression" "$(grep -c 'd \[expression default\]: ' <<< "$OUT")" 1
ok "ctrl-o: a typed answer replaces an expression default" "$(optional expr $'typed\nmine')" "[typed][mine]"
ok "ctrl-o: a literal default is offered whole" "$(optional plain $'typed\n\nother')" "[typed][hello world][other]"

preview() { bash "$PREVIEW_SCRIPT" --preview project "$1"; }
ok "the preview names no param out of a default's text" "$(preview decoy | grep -c 'enter passes')" 0
ok "the preview still names a chooser's fill" "$(preview filled | grep -o 'enter passes: d=chosen')" "enter passes: d=chosen"
ok "the preview reads an alias's params off its target" "$(preview al | grep -o 'enter passes: d=aliased')" "enter passes: d=aliased"
ok "the preview leaves out a param Enter asks for" "$(preview must | grep -c 'enter passes')" 0
PREVIEW_OUT="$TMP/preview" enter filled >/dev/null
ok "beside the list, the preview reads the dump the list was built from" \
    "$(grep -c 'enter passes: d=chosen' "$TMP/preview")|$(grep -c -- --dump "$TMP/preview.calls")" "1|0"

# Without jq the rendered header is all there is to read.
mkdir "$TMP/nojq"
for dir in /bin /usr/bin; do ln -s "$dir"/* "$TMP/nojq/" 2>/dev/null; done
rm -f "$TMP/nojq/jq"
ok "without jq a param is still asked for and a one-word default passed" \
    "$(PATH="$TMP/bin:$TMP/nojq" enter word typed)" "[typed][one]"
ok "without a dump they still are" "$(NO_DUMP=1 enter word typed)" "[typed][one]"
ok "without a dump a variadic is not asked for" "$(NO_DUMP=1 enter rest)" "[one]"

report
