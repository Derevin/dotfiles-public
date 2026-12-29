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
deny 'git commit --no-verify -m x'
deny 'git commit -nm x'
deny 'git commit -n -m x'
deny 'git commit -an'
deny 'git push --no-verify'
deny 'git push origin HEAD --no-verify'
deny 'git merge --no-verify feature'
deny 'git commit --no-verif -m x'
deny 'git -c core.hooksPath=/dev/null commit -m x'
deny 'git -c core.hookspath=/dev/null commit -m x'
deny 'git -c "core.hooksPath=/dev/null" commit -m x'
deny 'git --config-env=core.hooksPath=HP commit -m x'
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
deny 'cd /x && git commit --no-verify -m x'
deny 'make fmt; git commit -n -m x'
deny 'true | git push --no-verify'
deny 'echo "$(git commit --no-verify -m x)"'
deny 'echo `git commit -n -m x`'
deny '( git commit --no-verify -m x )'
deny 'bash -c "git commit --no-verify -m x"'
deny 'eval "git commit -n -m x"'
deny 'command git commit --no-verify -m x'
deny 'sudo git push --no-verify'
deny 'sudo -u me git commit --no-verify'
deny 'sudo -nu me -g staff git commit -n'
deny 'sudo -ulocal /usr/bin/git commit --no-verify'
deny 'command /usr/bin/sudo --user me --group=staff -- git commit --no-verify'
deny '/usr/bin/git commit --no-verify -m x'
deny "$(printf 'git add -A &&\n  git commit --no-verify -m x')"
deny "$(printf 'while read -r f; do :; done < <(git ls-files)\ngit commit --no-verify -m x')"
deny 'cmd > >(tee log); git commit -n'
deny "$(printf 'cat > f <<EOF\nbody\nEOF\ngit commit --no-verify -m x')"
deny 'if git commit -n -m x; then :; fi'
deny '{ git push --no-verify; }'
deny '! git push --no-verify'
deny 'time nohup git commit -n -m x'
deny 'exec git commit -n -m x'
deny 'bash -lc "git commit -n -m x"'
deny 'sh -c "git push --no-verify"'
deny 'git -C /repo commit -n -m x'
deny 'git --git-dir /repo/.git commit -n -m x'

ok "deny reason says to fix the code" \
    "$(reason "$(bash_payload 'git commit --no-verify -m x')" | grep -c 'fix the code instead')" 1
ok "deny reason names the flag" \
    "$(reason "$(bash_payload 'git commit --no-verify -m x')" | grep -c -- '--no-verify')" 1
ok "deny reason names SKIP" "$(reason "$(bash_payload 'SKIP=clippy local-ci')" | grep -c 'SKIP=')" 1

# Mentions that don't skip anything.
pass 'git commit -m "Block --no-verify"'
pass "git commit -m 'Block --no-verify'"
pass "grep -r -- '--no-verify' ."
pass 'grep -rn "SKIP=" .'
pass 'echo SKIP=clippy'
pass 'git push -n'
pass 'git push --dry-run origin HEAD'
pass 'git commit -m x'
pass 'git commit -mn'
pass 'git commit -m -n'
pass 'git log --oneline -n 5'
pass 'git config core.hooksPath'
pass 'git config --get core.hooksPath'
pass 'git -c core.quotePath=false status'
pass 'ls -la'
pass "$(printf 'git commit -F - <<EOF\nAvoid --no-verify\nSKIP=x local-ci\nEOF')"
pass "$(printf 'cat <<-"EOF" > notes\n\tgit commit -n\n\tEOF')"
pass 'git commit -m x # --no-verify'
pass 'git commit -m x 2>&1 | tail -n 3'
pass 'cargo test -- --no-verify'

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
pass 'git commit -m "rm -rf /etc/x"'

ok "rm deny reason names the target and leaves it to the user" \
    "$(reason "$(bash_payload 'rm -rf /tmp/x /etc/x')")" \
    'Blocked: recursive rm of `/etc/x`, not a named path inside /tmp — leave it and tell the user what you wanted deleted.'
ok "a command breaking both rules gives both reasons" \
    "$(reason "$(bash_payload 'git push --no-verify; rm -rf /etc/x')" | grep -c 'fix the code instead.*recursive rm')" 1
ok "settings leave absolute paths to the hook and still deny ~" \
    "$(jq -r '.permissions.deny[] | select(startswith("Bash(rm "))' "$SCRIPT_DIR/../claude/settings.json")" \
    "$(printf 'Bash(rm %s ~/*)\n' '-rf' '* -rf' '-r -f' '-f -r')"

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
