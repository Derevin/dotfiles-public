# Labs

A **lab** is a provisioned place for one piece of work — `hlab` (host worktree),
`dlab` (docker over a worktree), `clab` (Coder workspace) — created on demand and
outliving any pane that shows it.

- The lab core in `scripts/` has no tmux dependencies. Its `lab-lib.sh`
  owns lab names, project resolution and the Claude launch command.
- The tmux front end calls the core. In `tmux/`, `lab-drop.sh`,
  `lab-claim.sh`, `lab-start.sh` and `lab-reconstruct.sh` coordinate views and
  delegate to `lab-destroy.sh`, `lab-rename.sh`, `lab-for-task.sh` and
  `lab-rebuild.sh`, respectively. The view library `lab-view-lib.sh` owns caller
  pane lookup.
- `~/.config/dotfiles/lab.conf` (optional, not shipped) declares projects, five
  keys each, named `LAB_<PROJECT>_<KEY>`. `<PROJECT>` must be `find-project.sh`'s
  answer uppercased, non-alphanumerics mapped to `_`, or cwd resolution never
  matches. Keys: `CHECKOUT` (main checkout; a lab's worktree is
  `<CHECKOUT>-<lab-name>`), `CONTAINER_PREFIX` (docker container / Coder
  workspace name prefix), `PROVISIONER`, `BASE` (base-branch override),
  `BACKEND` (default backend).
- A repo the conf doesn't list still gets labs — host ones, beside its main
  checkout, which only a cwd inside it can locate. So the lab recipes work in any
  repo; declare a project only for a provisioner, a prefix or another default.
  Undeclared labs are listed and resolved only from inside their repo.
- Creation delegates the backend body to the project's `PROVISIONER`, called as
  `<PROVISIONER> <backend> <lab-name> <worktree>`; the scripts here own only the
  flow.
- A docker or coder backend is provisioned only under a name the backend was
  asked about and does not hold; an unreachable backend stops creation. That is
  why a failed provisioner's leftovers under that name can be removed.
- `launchpad.sh` opens a labs window of launchpads, one per project rather than
  per backend: a launchpad is a plain host shell, and which backend a lab lives
  in is decided when it is created. Each call opens an empty window (`labs`,
  then `labs2`, …). Labs in quadrants come back only through `go`'s tmux replay,
  so closing a labs window forgets what it showed; the labs keep running.
- The backend comes from the argument, then the caller's lab, then the project's
  `BACKEND` in lab.conf. The view reads the caller's lab and hands that value to
  `lab_backend_fallback`, which falls back to the project's. The chooser
  `tmux/lab-backends.sh` leads with that answer and omits backends the
  project cannot provision. So `new-lab`, `plan-task` and `implement-task` don't
  ask, and the picker's preview names what they will use (ctrl-o there to pick
  another). Without a provisioner host is the only backend, so it is the default;
  a project with one that declares none is asked every time — nothing is guessed.
- `lab-list.sh` asks docker and Coder only about projects whose `PROVISIONER` is
  an executable on this machine. Other labs are listed by their worktrees alone.
- Legacy fixtures can be attached to and dropped but never claimed — no task.
- Alt+Home opens the M-j popup on the `attach` recipe's lab picker, which tags
  each claimed lab with its task's status.
- Alt+Insert opens the M-j popup on the `yolo-task-bg` recipe's task picker.
- Alt+i opens the task of the pane's lab in a popup editor. `taskania edit` commits
  and pushes the edit once the popup closes; the status line shows the result.
- Alt+End drops the lab in the current pane through `lab-drop.sh --finished`,
  which also refuses a lab whose task isn't done or canceled: anonymous, todo,
  groomed and deleted-task labs stay. The status line shows the result or the refusal.
- A drop destroys the backend but keeps the conversation
  (`~/.claude/projects/<encoded>`, keyed on the worktree path).
  `lab-reconstruct.sh` rebuilds a dropped lab around that surviving conversation —
  recovery, not undo; the `reconstruct` recipe's chooser (`--list`) offers only ids
  a rebuild can recover.
- A drop refuses, `--force` included, while docker or Coder can't be asked: it would
  strand a container or workspace nobody knows is there.
- A docker lab whose container is gone, after a prune or a failed claim, still
  holds its task by its worktree. `lab-for-task.sh` provisions a container over it.
- A lab owns one Claude Code background session, the **lab session**.
  It runs on the host, in the container, or in the Coder workspace. Every view
  runs `claude attach <id>` on that session. Release disconnects the view while
  running turns and background shells carry on. Drop and claim stop the
  session. After a claim, the next attach copies the conversation under the
  claimed name, including in Coder where the cwd stays `/workspace`.
- `lab-start.sh --detach` starts a task's lab session on its prompt with no view,
  and the `-bg` recipes do it for several tasks at once. `attach` gets you there
  later; rerunning a task recipe on that lab would restart its session instead.
  A container without the private mounts below can't run detached.
  A host launch, claim or rebuild from `SCHED_IDLE` refuses and prints the `IDLE_RUN=0` rerun.
- Docker and Coder launches put `~/.local/bin` on the daemon's `PATH`. If
  the lab sees the shell prefix in its settings before its installer runs,
  the launch links `idle-run.sh` from beside the settings file's target.
- Docker labs need private mounts at `~/.claude/{daemon,jobs,sessions}` to
  isolate their session roster from the host. A container missing any mount
  uses a pane-owned Claude with agent view disabled. Releasing that pane stops
  its Claude. To pick up the mounts after updating the provisioner, drop and
  recreate the lab. For a claimed lab with conversation history, run
  `lab-rebuild.sh <task-id> docker` from the project checkout after dropping it.
  Restarting a container clears its private roster. The next resume attach
  copies the latest conversation from the shared transcript directory.
- `/shutdown-when-idle` runs `shutdown-when-idle.sh`, a detached watcher that
  powers the machine off once no Claude session on it is working, on the host or
  in a docker lab. Its `--status` also names the host and docker labs
  `lab-stalled.sh` lists; those don't hold the shutdown back. Coder labs aren't
  watched.
- `/continue-labs` gets labs working again after the PC was off, without opening
  a pane. `IDLE_RUN=0 lab-stalled.sh --reopen` reopens each session that died
  mid-work. Those continue, as do already-reopened labs with no turn since. It only
  names a lab that sits idle mid-work, which may be between steps of a loop,
  and one that died with no record of what it was doing. A session that waits for
  you is not listed: one that died that way, or one whose turn you stopped, until
  you prompt it again.
  - The skill tells a host lab to continue with `SendMessage`, which reaches only
    the host's daemon. A docker or Coder lab gets the message as the prompt of its
    reopen. One already reopened and idle is stopped for that, so a view on it has
    to be attached again.
  - A docker lab whose roster is gone is judged by its conversation: it died if
    its last turn has no end, or if background work started since the last prompt
    never reported back. Listing starts no container; `--reopen` starts those of
    stalled labs only.
  - A Coder workspace that isn't running is named as not checked, never started.
  - Docker and Coder labs come from the projects in `lab.conf`. A backend that is
    installed but doesn't answer is reported, and the other labs go on.
- What to expect from a lab session:
  - It takes the daemon's environment, not the attaching pane's, so the label,
    the lab's `.envrc` and blanked pane variables go in through `--settings`.
    Claude's own shells there see no `TMUX`/`TMUX_PANE`.
  - The daemon stops a session about an hour after its last turn ended, even one
    holding a background shell; the next relaunch reopens the conversation. A
    background shell outlives any stop, orphaned — drop and claim don't hunt it.
  - `/exit` and `ctrl+d` in a view go to agent view; the session keeps running.
    `←` lists the sessions on that backend.
  - Views of one lab share one terminal size; the last resized wins.
  - Without a view attached, a permission prompt rings no bell.
  - In a host lab, drop or claim typed with `!` hands off to a `setsid` copy
    before the session stops and says `dropping` or `claiming`.
    `lab-destroy.sh`, `lab-rename.sh` and a fresh attach refuse there.
- A relaunch (an attach passing `--continue`) resumes at the session's last
  effort. `claude/statusline.sh` records the live level as `.effort`
  beside the transcript; `lab_claude_cmd --recorded-effort` reads it back in the
  lab's own shell, falling back to medium. A replayed workspace uses that same
  lookup. Scripted workspace launches default to medium. A lab's stopped
  session reopens with the options it was launched with.

## Labania

Labania's source is in `labania/`. Run `./dotfiles_install.py` from the
checkout first to put `find-project.sh` and `lab-lanes.sh` on `PATH`.
Labania needs both to start. The installer's Cargo config wraps the compiler in
`sccache`, so that must be on `PATH` too. Build from the checkout with Cargo:

```sh
cargo build --release --manifest-path labania/Cargo.toml
```

Copy `labania/target/release/labania` to a directory on `PATH`, such as
`~/.local/bin`.

`lab-lanes.sh` gives each of the current project's labs a lane: what needs
doing. Its ten tab-separated fields are lane, lab name, backend, task status,
session state, dirty flag, commits ahead of `origin/<base>`, lab status, reason
and the task's slug. It reads each backend in place and leaves stopped workspaces stopped.
When `docker ps` or `coder list` fails, a Broken row named `docker` or `coder`
stands in for the labs it could not list.

The first matching lane wins. **Broken** means the session died mid-work, died
with no record of what it was doing, or was cut off by a restart, or that a fact
needed to place the lab is missing or ambiguous: a source didn't answer, a
workspace isn't running, the task id matches two files, or the session state is
unrecognized. The reason field says which. **Working** means the session reports
work in progress. **Drop** means a clean lab whose task is done or canceled and
whose session is over or gone. **Your turn** holds the rest: nothing moves until
you look. That includes an idle session Claude still lists as `working`, which
has either finished or stopped early.

`labania --watch [--with <project-or-checkout>]` shows these lanes live:
Your turn, even when empty, then Working, Drop and Broken. Pinned labs sort
first within their lane. In Your turn, each group orders questions first,
marked `ASKS`, then unlanded work, then the rest.
A row is the lab's number, its task's slug, and only what the heading leaves
open: the task status when it isn't the usual one, why a lab is
broken, and outside Working `*` for uncommitted changes and `+N` for commits
ahead. The first column shows where tmux has the lab: `W` in a window
named after it, `P` attached in a pane of another window, `S` with panes kept
in its popup, and `?` when tmux can't say. `S` takes precedence over `W` and
`P`. A host lab's pane counts for `P` only while Claude runs in it.
A lab whose task is stale is hidden, whatever its lane, and heading
counts leave it out. `+N hidden` on a column's last line counts that project's
hidden labs. Press `a` to show all in both columns: each stale lab in its lane
marked `STALE`, and before an `hlab`, `dlab` or `clab` row its backend letter,
`h` for host, `d` for Docker or `c` for Coder. Press it again to hide both.
Arrow keys move the cursor, Esc hides it, and `q` or Ctrl+C quits. With the cursor
hidden, Down starts at the first lab and Up at the last, in the first column that
shows any.
Press `p` on a lab to pin or unpin it. The row shows `↑` before the number
while pinned, or `?` when Labania can't read the pins. The cursor stays at
its row as the list reorders. Pins survive restarts and claims, and a drop
removes the pin. Removing a lab outside the drop command can leave its pin
for the next lab with that name.
Press `s` for the start menu: each project's todo and planned
tasks in its own column, under a row that creates a tmp lab. Arrow keys move
between them. The open menu lists the tasks again every 5 seconds, and the cursor
stays on its task. If a listing fails, its error shows on the column's last line,
below the tasks of the last listing that succeeded, if any. The menu stays open
after a start, until Esc, `q` or a minute without a key. Enter starts a task with
its project's default backend, or creates the tmp lab.
A started task leaves the list at once and returns if its start fails.
Press `p` on a todo task to plan it. Press Enter to view the selected lab's session
in a tmux popup. Alt+- and Alt+= split it, and Alt+j runs recipes in it.
A stopped session shows `Opening <lab>…` while it reopens, or an error if it
fails. Closing the popup keeps its extra panes and their running commands.
Claude detaches on close and reattaches on Enter. Alt+w on Claude hides the
popup. On another pane it closes that pane, subject to the editor save rules.
A zoomed pane unzooms first. Alt+Shift+w hides the popup from any pane.
Press Shift+Enter to bring a kept popup's panes into Labania's session as a
regular tmux window. If no popup is kept, Shift+Enter jumps to an ordinary pane
showing the lab or opens a new window. The window uses the task number and first
two slug words (`276-redesign-the`), or the whole lab name for an anonymous lab.
Enter on that lab moves the window back into the popup. The terminals send Shift+Enter as
the byte of Ctrl+J, so Ctrl+J does the same. Press `d` on a lab to
drop it. The lab leaves the list at once and returns if the drop fails or a guard
refuses it. The cursor takes the next lab, or the previous one at the end of the
list. Press `g` to jump to an ordinary pane showing the selected lab, or see
an error if none does.

Actions overlap: no key waits for a running one, except that Enter opens one popup
at a time and Shift+Enter ignores a lab whose window is still opening. The bottom line shows
the newest action's progress or the latest result, and ` · N more running` counts the others still going. A success doesn't replace a failure shown there.
When a guard refuses a drop, the bottom line asks whether to force it: `y`
forces, `n` or Esc declines, and every other key keeps its usual job. Several
refusals are asked one at a time, oldest first. With nothing running and no
prompt up, the line returns to key hints after 5 seconds for successes and 30
seconds for errors. Quitting waits for everything running and prints how each
ended.

Labania opens in the bottom-right of the dotfiles workspace when installed.

## Tests

The lifecycle test builds throwaway repos and puts the working tree ahead of
`~/.local/bin` on `PATH`, so it exercises what you just edited rather than what
was last installed.

Run Labania's tests with `cargo test --manifest-path labania/Cargo.toml`.
