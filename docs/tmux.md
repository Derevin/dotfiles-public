# tmux gotchas

Hard-won behaviour of tmux itself. Worth a read before editing `tmux/.tmux*.conf`
or a script that drives tmux (`tmux/*.sh`, anything spawning popups or hooks).

**Terminal type.** `.tmux-base.conf` prefers `tmux-256color` (it has `Sync`,
synchronized output, which fixes irregular redraw and cursor flicker in fzf and
micro, plus `Ss`/`Se` cursor styling) and falls back via `if-shell` to
`screen-256color`, because `tmux-256color` terminfo is missing on Git Bash.
`default-terminal` only applies to new panes — restart the server to pick it up.

**Pane targeting.** Use fully qualified `session:window.pane` in scripts (`cc:1.1`).
A script tmux starts through `run-shell` that waits before acting on its pane reads
`#{pane_id}` first and passes `-t` to every later `tmux` call: a bare one hits
whichever pane is active by then.

**Popup close keys can't be rebound** (3.4+). Popups pass all input to the command
and consult no key table. Use `-E` so the command's own quit key closes the popup.

**Popup server isolation.** A separate server (`-L popup`) gives its popups their
own bindings, no prefix and no status bar. Labania's popup attaches a hidden
session on the main server so its panes can use the main server's bindings.
Picker and tool popups use the separate server. M-w saves the pane's editor and
closes the pane. Micro has to report within 2 s that nothing is unsaved
(`onSaveAll` in `micro/init.lua` writes `save-report` in its config directory).
Otherwise the pane stays open with a message. "Unsaved changes" means a failed
save or a modified buffer with no file name. "Save not confirmed" means no report
came. A second M-w within 4 s closes without saving, even if a key has cleared
the message. A press in the first 0.3 s does nothing. M-w in a main-server editor
pane follows the same rule. For micro opened in a Coder lab, whose pane runs only
`ssh`, `lab-popup` tags the pane `@remote_micro`. M-w then sends the save key and
waits up to 2 s for the workspace to answer. Without an answer it closes and the
main server shows "remote save not confirmed". Micro typed by hand in a Coder
or Docker lab's shell is not saved. M-v enters copy mode. The server stays running
between popups. New sessions inherit its first-start environment with client
updates from `update-environment`. Sync restarts the server when no popup is
open. On x86_64 Linux it runs with a 0.1 ms scheduler slice, which its popups
inherit, so they stay quicker while builds fill the CPU. Use `TMUX= tmux ...`
inside a picker or tool popup to reach the main server.

**Hook `$var` expansion.** tmux expands `$var` in hook commands, even
single-quoted, silently emptying shell loop variables. Inline the commands instead
of looping. Diagnose with `tmux show-hooks -g`, which shows the stored
post-expansion form.

**`run-shell` leaks in hooks.** Into the active pane, with `-b` too: whatever the
command prints, and on a non-zero exit `'<command>' returned N`. Redirecting its
output stops the first, `|| true` the second; a hook needs both
(`cmd >/dev/null 2>&1 || true`). Where native tmux commands do the job, chain them
with `;` in an `if-shell` action instead: no shell, nothing to leak.

**Format expansion.** `run-shell` expands `#{...}` in its shell-command;
`display-popup` does not. The double-expansion trap is
`display-message -p "#{pane_id}"` — escape with `##` to defer expansion.

**Removing a binding.** Just delete the line. Don't add an explicit `unbind -n`; a
stale binding until the next server restart is fine.

**Control bytes escape in format output.** `display-message -p` renders a
non-printable byte in the result as a literal octal escape (`0x1f` → the four
chars `\037`). So packing several fields into one format with a control-char
delimiter and splitting on it fails. Use a printable delimiter token
(`A<SEP>B<SEP>C`), or read option values raw with `show -gv` instead.

**#() jobs.** `#(cmd)` in a status format runs `cmd` via `/bin/sh` and re-runs it
each `status-interval`, caching output; nested `#{...}` args expand first (so
`#(foo #{client_width})` passes the width), `~` expands, and jobs are keyed by the
expanded command string (pass `#{session_name}` to separate per session). First
paint shows stale/empty output until the job returns.

## Reboot recovery

On Linux, tmux hooks maintain one record per server under
`${XDG_STATE_HOME:-~/.local/state}/tmux-state`. Shell cwd changes and Claude
session hooks refresh it too. Records keep pane tags, cwd, layout, the active
window, and exact Claude session IDs. The first snapshot can pick up live
Claudes that started before the hooks were installed. Replay preserves quadrant
tags and skips dispatch panes. It reattaches a lab with `lab-attach.sh --continue`.
In a lab window, replay starts the panes beside Claude as lab shells or
host shells. Kept popup panes return in their own hidden sessions, with Claude
attached when Enter opens the popup. The last terminal closing stops the server
and leaves the record for the next `just go`. Under `--after-update` the lab shells
and attaches wait for the whole sync, which also updates Claude inside the labs.

Inside tmux, run `tmux-state.sh show` or `tmux-state.sh restore --dry-run` to see
what would reopen. `tmux-state.sh restore` appends windows from the newest usable
record from a different server on the same socket path. Ordinary windows reopen
in the current session.
Focus stays on the invoking window; the recorded active window becomes tmux's
last window, so it shows once `just go`'s sync window closes.
Claude uses the effort recorded in its project directory. A pane with an
`@restore` command runs it in its saved cwd. Up-arrow in a replayed host shell
recalls that pane's own commands first, then the shared history; `.bashrc` logs
them per pane under `tmux-state/history`. A Docker or Coder lab's shells have
only the lab's shared history. A missing cwd opens a shell in the
home directory.
