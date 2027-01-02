# Tests

Plain bash, no framework. Run one directly (`bash public/tests/test-lab-lib.sh`);
it prints a count and exits non-zero on failure. Assertions live in `test-lib.sh`.

A test that starts a tmux server, or runs a script that calls `tmux`, pins
`TMUX_TMPDIR` under its temp dir and unsets `TMUX`, so every bare `tmux` in it and
the scripts under test reaches its own server. That holds only while the dir exists:
with it missing, tmux falls back to `/tmp` and reaches yours. So create the dir before
the first `tmux` call, and in teardown run `kill-server` before `rm -rf`. A stray
`kill-server` on the default socket kills the session you are working in.

A command started in a tmux pane is still running when the script that started it
returns: poll for what it writes (a stub's log line) with the test's `wait_for`, never
a bare `grep`. An earlier wait on another pane doesn't cover it.
The log line can land before the command exits, so a case that needs the pane idle
next also waits for its `#{pane_current_command}` to be the shell again.

No test copies its expected value from the source or computes it by the same logic,
unless something else fixes that value (a spec, another file, a past bug): it fails only
when someone edits that line on purpose. Test the effect, or write none.

So a test greps prose (a command, skill, agent, prompt or doc) only for text a script
parses or another prompt is handed: a flag, a marker line, a path that must resolve. It
matches inside the paragraph or bullet that carries the text; a section-wide match still
passes when the text sits in the wrong one. Wording nothing depends on gets no test.

A list of phrases or names dropped as wording can hold text something depends on: a
marker a script parses, a heading another prompt reads, names that must match another
file's list. Each of those keeps a case of its own.

When a script calls a command inside a `while read` loop, the command's stand-in
drains its stdin (`cat >/dev/null`). One that ignores stdin keeps the test green
when the call loses its `</dev/null` and the real command eats the loop's list.

When a script's call changes, its stand-in drops the arm for the replaced call and
fails on it. A leftover arm keeps the test green when the script goes back to it.

A stand-in for `ssh` or `docker exec` that runs its command does so on this host, and a
red-green run feeds it the old script's calls. It refuses, and only logs, a command naming
a path outside the test's temp dir (`/tmp/tmux-*`): an unmatched `rm` there deletes yours.

A case that proves something doesn't happen asserts the effect (a stand-in's log has no
call), not that the output lacks the code's current mechanism (`execute-silent`). Once
the code does it another way, that text never appears and the case can't fail.

A case that proves one bad item stops the whole run puts it after a good one and asserts
the good one is untouched. With the bad item first or alone, a script that checks each
item just before acting on it still passes.

A case that proves which of two things a script picks (its own pane or the caller's)
uses a different one for each and asserts the other is untouched. With one pane in both
roles, picking the wrong one still passes.

An event a test injects mid-run (a client detaching, a file changing) waits for a sign
that the code under test has reached that point, such as a file its stand-in touches,
never a timer: on a slow run the timer fires first, and the case passes without the
code it covers.

`diffview/tests/` stubs fzf: it proves which binds fzf is handed and what the
subcommands print, not what a key does. A key whose action depends on the prompt is
also driven through real fzf in `test-diffview-picker.sh`, in each prompt it acts in.

A stand-in exits with the status the real command gives, checked by running it. A
`tmux new-session` client exits 0 whatever its command returned; a stand-in that passes
the command's status on keeps the test green while the script loses the failure.

A stand-in whose output the script parses prints it as the real command does,
indentation included, copied from its source or a run. A guessed format keeps the test
green while the script misses the real line.

A case for code that parses a file this repo ships feeds it the shipped file, linked or
copied: a hand-written one stays green when the shipped format or value stops matching.

A case that needs a command to be missing pins `PATH` for that run. The inherited one
holds `~/.local/bin`, so once the installer links the command the case can't fail.

A test uses the repo files it covers unconditionally, with no branch for one that is
missing. A guarded `cp` or call hides a deleted or renamed file, and the case fails later
for an unrelated-looking reason or not at all.
