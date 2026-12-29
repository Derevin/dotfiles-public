#!/usr/bin/env bash
set -uo pipefail

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    echo 'Test Claude shell scheduling, opt-out and fallbacks.'
    echo 'Usage: test-idle-run.sh'
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PUBLIC_DIR=$(dirname "$SCRIPT_DIR")
source "$SCRIPT_DIR/test-lib.sh"
WRAPPER="$PUBLIC_DIR/claude/idle-run.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin" "$TMP/no-chrt"
ln -s "$(command -v bash)" "$TMP/no-chrt/bash"

if (chrt -i -p 0 "$BASHPID") >/dev/null 2>&1; then
    policies=$(LC_ALL=C "$WRAPPER" 'chrt -p $$; bash -c "chrt -p \$\$"' | sed -n 's/.*scheduling policy: //p')
    ok "the command and its child run idle-class" "$policies" $'SCHED_IDLE\nSCHED_IDLE'
fi

run() {
    OUT=$("$@" 2>"$TMP/err"); RC=$?
    ERR=$(<"$TMP/err")
}

run "$WRAPPER" 'printf "%s\n" "two words" && printf "%s\n" "three more words" | tr " " _'
ok "quotes, && and a pipe run as one line" "$RC|$OUT|$ERR" $'0|two words\nthree_more_words|'

export CHRT_LOG="$TMP/chrt.log"
cat > "$TMP/bin/chrt" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${*:1:3}" >> "$CHRT_LOG"
echo 'policy unchanged'
echo 'permission denied' >&2
exit 1
STUB
chmod +x "$TMP/bin/chrt"

PATH="$TMP/bin:$PATH" run env SHELLOPTS=errexit "$WRAPPER" 'printf "IDLE_RUN=0"; exit 23'
ok "chrt is asked for idle policy and its failure is silent" "$RC|$OUT|$ERR|$(cat "$CHRT_LOG" 2>/dev/null)" \
    '23|IDLE_RUN=0||-i -p 0'

for line in 'IDLE_RUN=0 printf "ran"' 'true && eval '\''IDLE_RUN=0 printf "ran"'\'''; do
    : > "$CHRT_LOG"
    PATH="$TMP/bin:$PATH" run "$WRAPPER" "$line"
    ok "the marker leaves scheduling alone in $line" "$RC|$OUT|$ERR|$(cat "$CHRT_LOG")" '0|ran||'
done

PATH="$TMP/no-chrt" run "$WRAPPER" 'printf "still running"; exit 24'
ok "a missing chrt is silent and the command keeps its status" "$RC|$OUT|$ERR" '24|still running|'

for flag in --help -h; do
    : > "$CHRT_LOG"
    PATH="$TMP/bin:$PATH" run "$WRAPPER" "$flag"
    ok "$flag prints usage without setting policy" "$RC|$(grep -c '^Usage: ' <<<"$OUT")|$ERR|$(cat "$CHRT_LOG")" '0|1||'
done

unmarked=$(jq -r '.hooks[][] | .hooks[] | select(.type == "command") | .command | select(startswith("IDLE_RUN=0 ") | not)' \
    "$PUBLIC_DIR/claude/settings.json")
ok "command hooks opt out of idle scheduling" "$?|$unmarked" '0|'

reopen=$(sed -n '/^1\. /p' "$PUBLIC_DIR/claude/skills/continue-labs/SKILL.md")
ok "the skill passes the opt-out on its reopen command" \
    "$(grep -oF '`IDLE_RUN=0 lab-stalled.sh --reopen`' <<<"$reopen")" '`IDLE_RUN=0 lab-stalled.sh --reopen`'

installed=$(cd "$TMP" && PYTHONPATH="$PUBLIC_DIR" python3 -B - <<'PY'
import json
from pathlib import Path
import subprocess
from unittest.mock import patch

import dotfiles_install as installer

for windows in (False, True):
    with patch.object(installer, "IS_WINDOWS", windows):
        mappings = installer.merge_mappings([installer.own_layer()])
    home = Path.cwd() / ("windows" if windows else "unix")
    for root, src, dst in mappings:
        if dst in (".claude/settings.json", ".claude/idle-run.sh", ".local/bin/idle-run.sh"):
            installer.link(root / src, home / dst, dry_run=False)
    assert (home / ".claude/settings.json").is_file(), home
    assert (home / ".local/bin/idle-run.sh").is_file(), home
    assert not (home / ".claude/idle-run.sh").is_symlink(), home
    settings = json.loads((home / ".claude/settings.json").read_text())
    prefix = settings["env"]["CLAUDE_CODE_SHELL_PREFIX"]
    bin_dir = (home / ".local/bin").as_posix()
    result = subprocess.check_output([
        "bash", "-c", 'cd "$1" && export PATH="$PWD:$PATH" && shift && exec "$@"', "_",
        bin_dir, prefix, 'printf "%s" "installed wrapper"',
    ], text=True)
    assert result == "installed wrapper", result
PY
)
ok "the prefix runs through the installed wrapper on both platforms" "$?|${installed:+links}" '0|links'

report
