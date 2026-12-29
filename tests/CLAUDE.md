# Tests

Plain bash, no framework. Run one directly (`bash public/tests/test-lab-lib.sh`);
it prints a count and exits non-zero on failure. Assertions live in `test-lib.sh`.

A test that starts a tmux server, or runs a script that calls `tmux`, pins
`TMUX_TMPDIR` under its temp dir and unsets `TMUX`, so every bare `tmux` in it and
the scripts under test reaches its own server, and its teardown `kill-server`
can't reach yours. A stray call on the default socket kills the session you are
working in.

A command started in a tmux pane is still running when the script that started it
returns: poll for what it writes (a stub's log line) with the test's `wait_for`, never
a bare `grep`. An earlier wait on another pane doesn't cover it.
The log line can land before the command exits, so a case that needs the pane idle
next also waits for its `#{pane_current_command}` to be the shell again.

A test that greps command prose matches inside the paragraph or bullet that
carries the rule; a section-wide match still passes when the wording sits in the
wrong one.
It also matches each exception or special case the rule carries ("unless …", "counts
where …"); matching only the main clause still passes when a trim drops the rest.

When a script calls a command inside a `while read` loop, the command's stand-in
drains its stdin (`cat >/dev/null`). One that ignores stdin keeps the test green
when the call loses its `</dev/null` and the real command eats the loop's list.

When a script's call changes, its stand-in drops the arm for the replaced call and
fails on it. A leftover arm keeps the test green when the script goes back to it.

A case that proves something doesn't happen asserts the effect (a stand-in's log has no
call), not that the output lacks the code's current mechanism (`execute-silent`). Once
the code does it another way, that text never appears and the case can't fail.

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
