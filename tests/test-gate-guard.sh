#!/usr/bin/env bash
# Unit tests for scripts/gate-guard.sh: hook payloads piped in, decisions read out.
# Usage: test-gate-guard.sh
set -uo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "Run the gate-guard.sh unit tests."
    echo "Usage: test-gate-guard.sh"
    exit 0
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$SCRIPT_DIR/test-lib.sh"
GG="$SCRIPT_DIR/../scripts/gate-guard.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" TASKS_ROOT="$TMP/tasks"

# decision <payload>: the hook's permissionDecision, "none" when it printed nothing,
# "exit=<n>" when it didn't exit 0.
decision() {
    local out rc
    out=$(printf '%s' "$1" | "$GG")
    rc=$?
    [ "$rc" -eq 0 ] || { echo "exit=$rc"; return; }
    [ -n "$out" ] || { echo none; return; }
    jq -r '.hookSpecificOutput | "\(.hookEventName):\(.permissionDecision)"' <<< "$out"
}
reason() { printf '%s' "$1" | "$GG" | jq -r '.hookSpecificOutput.permissionDecisionReason'; }

bash_payload() { jq -nc --arg c "$1" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}, cwd: "/"}'; }
edit_payload() { jq -nc --arg t "$1" --arg p "$2" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: {file_path: $p}, cwd: "/"}'; }

deny() { ok "deny: $1" "$(decision "$(bash_payload "$1")")" PreToolUse:deny; }
pass() { ok "pass: $1" "$(decision "$(bash_payload "$1")")" none; }

ok "help exits 0" "$("$GG" --help >/dev/null; echo $?)" 0
ok "help has a Usage line" "$("$GG" --help | grep -c '^Usage:')" 1

# Hook-skipping commands.
deny 'git commit --no-verify -m X'
deny 'git commit -nm X'
deny 'git commit -n -m X'
deny 'git commit -an'
deny 'git push --no-verify'
deny 'git push origin HEAD --no-verify'
deny 'git merge --no-verify feature'
deny 'git commit --no-verif -m X'
deny 'git -c core.hooksPath=/dev/null commit -m X'
deny 'git -c core.hookspath=/dev/null commit -m X'
deny 'git -c "core.hooksPath=/dev/null" commit -m X'
deny 'git --config-env=core.hooksPath=HP commit -m X'
deny 'git config core.hooksPath /dev/null'
deny 'git config --local core.hooksPath /dev/null'
deny 'git config set core.hooksPath /dev/null'
deny 'git config --unset core.hooksPath'
deny 'SKIP=clippy local-ci'
deny 'PREK_SKIP=clippy local-ci'
deny 'SKIP="clippy,fmt" local-ci'
deny 'export SKIP=clippy'
deny 'env SKIP=clippy local-ci'
deny 'env -u FOO PREK_SKIP=x prek run'
deny 'cd /x && git commit --no-verify -m X'
deny 'make fmt; git commit -n -m X'
deny 'true | git push --no-verify'
deny 'echo "$(git commit --no-verify -m X)"'
deny 'echo `git commit -n -m X`'
deny '( git commit --no-verify -m X )'
deny 'bash -c "git commit --no-verify -m X"'
deny 'eval "git commit -n -m X"'
deny 'command git commit --no-verify -m X'
deny 'sudo git push --no-verify'
deny 'sudo -u me git commit --no-verify'
deny 'sudo -nu me -g staff git commit -n'
deny 'sudo -ulocal /usr/bin/git commit --no-verify'
deny 'command /usr/bin/sudo --user me --group=staff -- git commit --no-verify'
deny '/usr/bin/git commit --no-verify -m X'
deny "$(printf 'git add -A &&\n  git commit --no-verify -m X')"
deny "$(printf 'while read -r f; do :; done < <(git ls-files)\ngit commit --no-verify -m X')"
deny 'cmd > >(tee log); git commit -n'
deny "$(printf 'cat > f <<EOF\nbody\nEOF\ngit commit --no-verify -m X')"
deny 'if git commit -n -m X; then :; fi'
deny '{ git push --no-verify; }'
deny '! git push --no-verify'
deny 'time nohup git commit -n -m X'
deny 'exec git commit -n -m X'
deny 'bash -lc "git commit -n -m X"'
deny 'sh -c "git push --no-verify"'
deny 'git -C /repo commit -n -m X'
deny 'git --git-dir /repo/.git commit -n -m X'

ok "deny reason says to fix the code" \
    "$(reason "$(bash_payload 'git commit --no-verify -m X')" | grep -c 'fix the code instead')" 1
ok "deny reason names the flag" \
    "$(reason "$(bash_payload 'git commit --no-verify -m X')" | grep -c -- '--no-verify')" 1
ok "deny reason names SKIP" "$(reason "$(bash_payload 'SKIP=clippy local-ci')" | grep -c 'SKIP=')" 1

# Mentions that don't skip anything.
pass 'git commit -m "Block --no-verify"'
pass "git commit -m 'Block --no-verify'"
pass "grep -r -- '--no-verify' ."
pass 'grep -rn "SKIP=" .'
pass 'echo SKIP=clippy'
pass 'git push -n'
pass 'git push --dry-run origin HEAD'
pass 'git commit -m X'
pass 'git commit -mNn'
pass 'git commit -m -n'
pass 'git log --oneline -n 5'
pass 'git config core.hooksPath'
pass 'git config --get core.hooksPath'
pass 'git -c core.quotePath=false status'
pass 'ls -la'
pass "$(printf 'git commit -F - <<EOF\nAvoid --no-verify\nSKIP=x local-ci\nEOF')"
pass "$(printf 'cat <<-"EOF" > notes\n\tgit commit -n\n\tEOF')"
pass 'git commit -m X # --no-verify'
pass 'git commit -m X 2>&1 | tail -n 3'
pass 'cargo test -- --no-verify'
deny "$(printf 'cat <<-EOF > f\n\tbody\n\tEOF\ngit commit --no-verify -m X')"

# Recursive rm outside /tmp, however the flags are spelled or placed.
deny 'rm -rf /etc/x'
deny 'rm -fr /etc/x'
deny 'rm -Rf /etc/x'
deny 'rm -r -f /etc/x'
deny 'rm -r /etc/x'
deny 'rm --recursive --force /etc/x'
deny 'rm --rec /etc/x'
deny 'rm -rf -- /etc/x'
deny 'rm /etc/x -rf'
deny 'rm -rf foo /etc/x'
deny 'rm -rf /tmp/x /etc/x'
deny 'rm -rf "/etc/x"'
deny 'rm -rf /'
deny 'rm -rf ~'
deny 'rm -rf ~/x'
deny 'rm -rf "$HOME/x"'
deny 'rm -rf ${HOME}/x'
deny 'rm -rf "${HOME:?}/x"'
deny '\rm -rf /etc/x'
deny '/bin/rm -rf /etc/x'
deny 'cd /tmp && rm -rf /etc/x'
deny 'sudo rm -rf /etc/x'
deny 'bash -c "rm -rf /etc/x"'
deny 'timeout 5 rm -rf /etc/x'
deny 'timeout -k 2 -s KILL 5 rm -rf /etc/x'
deny 'nice -n 5 rm -rf /etc/x'
deny 'stdbuf -oL rm -rf /etc/x'

# /tmp as a whole, or a target that can resolve to it or climb out of it.
deny 'rm -rf /tmp'
deny 'rm -rf /tmp/'
deny 'rm -rf /tmp//'
deny 'rm -rf /tmp/.'
deny 'rm -rf /tmp/*'
deny 'rm -rf /tmp/.*'
deny 'rm -rf "/tmp/$X"'
deny 'rm -rf /tmp/../etc/x'
deny 'rm -rf /tmp/x/../../etc'
deny 'rm -rf /tmpfoo'

pass 'rm -rf /tmp/x'
pass 'rm -rf /tmp/x/ /tmp/y'
pass 'rm -rf "/tmp/a b"'
pass 'rm -rf //tmp/./x'
pass 'rm -rf /tmp/.hidden'
pass 'rm -rf /tmp/go-*'
pass 'rm -rf "/tmp/go-$i"'
pass 'rm -rf /tmp/x..y'
pass 'rm -rf target'
pass 'rm -rf foo /tmp/x'
pass 'rm -rf "$D"'
pass 'rm -rf "$HOMEDIR/x"'
pass 'rm -rf "~/x"'
pass 'rm -rf /tmp/x 2>/dev/null'
pass 'rm -f /etc/x'
pass 'rm -- -r /etc/x'
pass 'rm --force /etc/x'
pass 'echo rm -rf /etc/x'
pass 'git commit -m "Run rm -rf /etc/x"'

ok "rm deny reason names the target and leaves it to the user" \
    "$(reason "$(bash_payload 'rm -rf /tmp/x /etc/x')")" \
    'Blocked: recursive rm of `/etc/x`, not a named path inside /tmp — leave it and tell the user what you wanted deleted.'
ok "a command breaking both rules gives both reasons" \
    "$(reason "$(bash_payload 'git push --no-verify; rm -rf /etc/x')" | grep -c 'fix the code instead.*recursive rm')" 1
ok "settings leave absolute paths to the hook and still deny ~" \
    "$(jq -r '.permissions.deny[] | select(startswith("Bash(rm "))' "$SCRIPT_DIR/../claude/settings.json")" \
    "$(printf 'Bash(rm %s ~/*)\n' '-rf' '* -rf' '-r -f' '-f -r')"

# Commit titles: at most 50 characters, no lowercase first letter.
T50="A$(printf 'b%.0s' {1..49})"
T51="${T50}c"
U50="A$(printf 'ž%.0s' {1..49})"
# bad_title <command>: denied, and by the title rule.
bad_title() {
    deny "$1"
    ok "title reason: $1" "$(reason "$(bash_payload "$1")" | grep -c 'at most 50 characters.*capital')" 1
}
doc() { printf "git commit %s\"\$(cat <<%s\n%s\nEOF\n)\"" "$1" "$2" "$3"; }

pass "git commit -m '$T50'"
pass "git commit -m '$U50'"
pass "git commit -m '$T50 '"
pass 'git commit -m "123 lowercase later"'
pass $'git commit -m "Title\n\nbody that is much longer than fifty characters, which is fine"'
pass "git commit -m Title -m '$T51'"
pass 'git commit -m Title -m lowercase'
pass "git log --grep '$T51'"
pass "git tag -m '$T51' v1"
bad_title "git commit -m '$T51'"
bad_title "git commit -m '${U50}ž'"
bad_title 'git commit -m lowercase'
bad_title $'git commit -m "\n\nlowercase after blank lines"'
bad_title "git add -A && git commit -q -m '$T51'"
bad_title 'git commit --amend -m lowercase'

# Short, clustered and full long spellings of the option.
for form in '-m' '-m ' '--message ' '--message=' '-am' '-am ' '-qam '; do
    bad_title "git commit $form\"lowercase\""
    bad_title "git commit $form'$T51'"
    pass "git commit $form'$T50'"
done
bad_title 'git commit -mlowercase'
bad_title 'git commit --message=lowercase'
deny "git commit -nm\"$T50\""
pass "git commit -a\"nm\" -m '$T50'"

# The heredoc form of a message with a body.
pass "$(doc '-m ' "'EOF'" "$T50"$'\n\nbody, lowercase and longer than fifty characters in one line')"
pass "$(doc '-m ' EOF "$T50"$'\n\nBody')"
pass "$(doc '-m ' EOF $'Use \\`x\\` '"${T50:0:42}")"
pass "$(doc '-m ' EOF "lower \$X")"
pass "$(doc '-m ' EOF 'lower `date`')"
pass "$(doc '-m ' "'EOF'" 'fixup! lower')"
bad_title "$(doc '-m ' "'EOF'" "$T51"$'\n\nBody')"
bad_title "$(doc '-m ' "'EOF'" $'lowercase\n\nBody')"
bad_title "$(doc '-m ' "'EOF'" 'lowercase `x`')"
bad_title "$(doc '-m ' EOF $'lowercase\n\nBody')"
bad_title "$(doc '--message=' '"EOF"' 'lowercase')"
bad_title "$(doc '-am' "'EOF'" 'lowercase')"
bad_title "$(doc '-m ' "-'EOF'" $'\tlowercase')"
# Anything but a lone cat prints something else than the heredoc.
pass "$(printf 'git commit -m "$(sed s/^/X/ <<EOF\nlowercase\nEOF\n)"')"
pass "$(printf 'git commit -m "$(echo X; cat <<EOF\nlowercase\nEOF\n)"')"
pass "$(printf 'git commit -m "$(cat <<EOF | tr a-z A-Z\nlowercase\nEOF\n)"')"
pass "$(printf 'git commit -m "$(cat <<EOF >f\nlowercase\nEOF\n)"')"
pass "$(printf 'git commit -m "$(cat <<EOF &>f\nlowercase\nEOF\n)"')"
pass "$(printf 'git commit -m "$(cat; cat <<EOF\nlowercase\nEOF\n)"')"
pass "$(printf 'git commit -m "$(make_title) $(cat <<EOF\nlowercase\nEOF\n)"')"
pass 'git commit -m "$(cat)lowercase"'
# cat prints the last of several heredocs.
pass "$(printf 'git commit -m "$(cat <<A <<B\nlowercase\nA\nFine\nB\n)"')"
bad_title "$(printf 'git commit -m "$(cat <<A <<B\nFine\nA\nlowercase\nB\n)"')"

# $'…' messages.
pass "git commit -m \$'Title\\n\\nbody that is much longer than fifty characters, which is fine'"
pass "git commit -m \$'${T50:0:48}\\'s\\n\\nBody'"
pass "git commit -m \$'${T50:0:49}\\u2014\\n\\nBody'"
bad_title "git commit -m \$'$T51\\n\\nBody'"
bad_title "git commit -m \$'lowercase\\n\\nBody'"
bad_title "git commit -m 'Title\\nliteral backslash, so this is all one title line'"

# A title git writes, or one whose text isn't known here.
pass 'git commit --fixup HEAD -m lowercase'
pass 'git commit --fixup=HEAD -m lowercase'
pass 'git commit -m lowercase --squash HEAD'
pass 'git commit --squash=HEAD -m lowercase'
pass "git commit -m 'fixup! $T51'"
pass 'git commit -m "squash! lower"'
pass 'git commit -m "amend! lower"'
pass 'git commit -m "$TITLE"'
pass 'git commit -m "lower $X"'
pass 'git commit -m "$(make_title)"'
pass 'git commit -m "lower `make_title`"'
pass 'git commit -F lowercase'
pass 'git commit -C HEAD'
pass 'git commit'
pass 'git commit -- lowercase'
ok "a commit breaking both rules gives both reasons" \
    "$(reason "$(bash_payload 'git commit -n -m lowercase')" | grep -c 'fix the code instead.*at most 50')" 1

# Task files move through taskania, whichever side of the move is one.
TR="$TMP/tasks"
move_payload() { jq -nc --arg c "$1" --arg d "$2" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}'; }
move() { ok "$1: $2 (in ${3:-/})" "$(decision "$(move_payload "$2" "${3:-/}")")" "$4"; }
deny_mv() { move deny "$1" "${2:-}" PreToolUse:deny; }
pass_mv() { move pass "$1" "${2:-}" none; }

for status in todo planning planned active stale done canceled; do
    deny_mv "mv $TR/app/$status/N1-x.md /tmp/"
done
deny_mv "mv /tmp/N1-x.md $TR/app/todo/"
deny_mv "mv /tmp/N1-x.md $TR/app/todo"
deny_mv "mv -t $TR/app/done /tmp/N1-x.md"
deny_mv "mv -t$TR/app/done /tmp/N1-x.md"
deny_mv "mv --target-directory=$TR/app/done /tmp/N1-x.md"
deny_mv "/bin/mv -f '$TR/app/todo/N1-x.md' x"
deny_mv "\\mv $TR/app/todo/N1-x.md x"
deny_mv "mv $TR/app/{todo,done}/N1-x.md"
deny_mv "mv $TR/app/*/N1-x.md x"
deny_mv "git mv $TR/app/todo/N1-x.md $TR/app/done/N1-x.md"
deny_mv 'git mv app/todo/N1-x.md app/done/' "$TR"
deny_mv 'git mv todo/N1-x.md elsewhere' "$TR/app"
deny_mv 'mv N1-x.md ../done/' "$TR/app/todo"
deny_mv 'mv ./../app/todo//N1-x.md x' "$TR/other"
deny_mv "git -C $TR/app mv todo/N1-x.md x"
deny_mv 'git -C app mv todo/N1-x.md x' "$TR"
pass_mv 'mv todo/N1-x.md done/' /repo/app
pass_mv "mv $TR/app/notes/a.md $TR/app/b.md"
pass_mv "mv $TR/app/todo/../README.md x"
pass_mv "mv ${TR}2/app/todo/N1-x.md x"
pass_mv "cp $TR/app/todo/N1-x.md x"
pass_mv "git add $TR/app/todo/N1-x.md"
pass_mv "echo mv $TR/app/todo/N1-x.md x"
pass_mv 'mv "$F" x' "$TR"
# Inside the tasks repo, a path that isn't known to be there still passes.
pass_mv 'mv "$F/todo/a.md" x' "$TR"
pass_mv 'mv `pwd`/todo/a.md x' "$TR"
pass_mv 'git -C "$WT" mv todo/a.md x' "$TR"
pass_mv 'cd /repo && mv todo/a.md b.md' "$TR/app"
deny_mv "cd /repo && mv $TR/app/todo/a.md b.md" "$TR/app"
ok "move reason names taskania --help" \
    "$(reason "$(bash_payload "mv $TR/app/todo/a.md x")" | grep -c 'taskania --help.*commit and push')" 1
ok "two moves give the reason once" \
    "$(reason "$(bash_payload "mv $TR/app/todo/a.md x; mv $TR/app/todo/b.md x")" | grep -o 'Blocked' | wc -l)" 1
# Without TASKS_ROOT the tasks repo is the one under $HOME.
unset TASKS_ROOT
deny_mv 'mv ~/repos/tasks/app/todo/N1-x.md x'
deny_mv 'mv "$HOME/repos/tasks/app/todo/N1-x.md" x'
deny_mv 'mv ${HOME}/repos/tasks/app/todo/N1-x.md x'
deny_mv "mv $HOME/repos/tasks/app/todo/N1-x.md x"
deny_mv 'git -C ~/repos/tasks mv app/todo/N1-x.md app/done/'
pass_mv 'mv "~/repos/tasks/app/todo/N1-x.md" x'
pass_mv "mv $TR/app/todo/N1-x.md x"
export TASKS_ROOT="$TR"

# Gate files: an existing one asks, a missing one or any other file passes.
mkdir -p "$TMP/repo/.cargo" "$TMP/repo/sub"
for f in .pre-commit-config.yaml clippy.toml .clippy.toml rustfmt.toml .rustfmt.toml .cargo/mutants.toml .clang-tidy; do
    : > "$TMP/repo/$f"
done
: > "$TMP/repo/sub/clippy.toml"
: > "$TMP/repo/Cargo.toml"
: > "$TMP/repo/mutants.toml"

for f in .pre-commit-config.yaml clippy.toml .clippy.toml rustfmt.toml .rustfmt.toml .cargo/mutants.toml .clang-tidy sub/clippy.toml; do
    ok "Edit asks for $f" "$(decision "$(edit_payload Edit "$TMP/repo/$f")")" PreToolUse:ask
done
ok "Write asks for a gate file" "$(decision "$(edit_payload Write "$TMP/repo/rustfmt.toml")")" PreToolUse:ask
ok "ask reason names the path" \
    "$(reason "$(edit_payload Edit "$TMP/repo/clippy.toml")" | grep -cF "$TMP/repo/clippy.toml")" 1
ok "a relative path resolves against cwd" \
    "$(decision "$(jq -nc --arg d "$TMP/repo" '{tool_name: "Edit", tool_input: {file_path: "clippy.toml"}, cwd: $d}')")" \
    PreToolUse:ask
ok "a gate file not yet created passes" "$(decision "$(edit_payload Write "$TMP/new/.pre-commit-config.yaml")")" none
ok "Cargo.toml passes" "$(decision "$(edit_payload Edit "$TMP/repo/Cargo.toml")")" none
ok "mutants.toml outside .cargo passes" "$(decision "$(edit_payload Edit "$TMP/repo/mutants.toml")")" none
ok "a gate-file name as a suffix passes" "$(decision "$(edit_payload Edit "$TMP/repo/xclippy.toml")")" none

# Fail open.
ok "empty stdin" "$(decision '')" none
ok "malformed JSON" "$(decision '{not json')" none
ok "unbalanced quote" "$(decision "$(bash_payload 'git commit -m "oops --no-verify')")" none
ok "unterminated heredoc" "$(decision "$(bash_payload "$(printf 'cat <<EOF\ngit commit --no-verify')")")" none
ok "another tool" "$(decision '{"tool_name": "Read", "tool_input": {"file_path": "/x/clippy.toml"}}')" none
ok "no jq: allow" "$(PATH=/nonexistent /bin/bash "$GG" <<< "$(bash_payload 'git commit --no-verify')"; echo "rc=$?")" rc=0

# The gate-file list, one per line, is the single source gate-scan.sh reads.
ok "--gate-files lists the gate files" "$("$GG" --gate-files | LC_ALL=C sort | tr '\n' ' ')" \
    ".cargo/mutants.toml .clang-tidy .clippy.toml .pre-commit-config.yaml .rustfmt.toml clippy.toml rustfmt.toml "

ok "Claude runs the hook before Bash, Edit and Write" \
    "$(jq -r '[.hooks.PreToolUse[] | .matcher + "=" + (.hooks[] | "\(.command) \(.timeout)")] | join("|")' \
        "$SCRIPT_DIR/../claude/settings.json")" \
    'Bash=IDLE_RUN=0 ~/.local/bin/gate-guard.sh 5|Edit|Write=IDLE_RUN=0 ~/.local/bin/gate-guard.sh 5'

report
