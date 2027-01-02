# Claude Code config

Gotchas for editing `claude/` (settings, hooks, commands) and the fork
registry those hooks feed. No command, agent, skill or prompt loads this file:
a rule a run must follow goes in a file the run loads or is told to read.
Copies here only explain.

## File permission rules

`**/x` matches only under the session's working directory. `//**/x`
matches anywhere on disk. Use `//**/` for secret-file patterns that apply
regardless of directory.

File denies also block Bash commands Claude Code recognises as touching
matching paths. Scripts and interpreters can still access those paths.

## Bash permission rules

Trailing `*` matches the argless command too (`git push *` matches bare
`git push`) but respects word boundaries (`gh pr create *` ≠ `gh pr checks`).
Precedence deny > ask > allow (category, not specificity), so a deny can't have
an exception: recursive `rm`, allowed inside `/tmp`, is denied by the hook under
[Gate guard](#gate-guard). Compound commands
match per-segment — a prompt on a pipeline may be gating a sibling segment
(`sleep`, `grep`), not the headline command. Rule/hook changes in settings.json
need a session restart; hook *script* edits apply immediately, but a new
*command* file takes a minute to register.

## Shell scheduling

`CLAUDE_CODE_SHELL_PREFIX` wraps Bash tool calls, shell-form hooks, the status
line and stdio MCP server startup. `idle-run.sh` runs the command and its
children at `SCHED_IDLE` when `chrt` can set it. Sustained normal-class load,
such as a build started in a pane, can nearly stall agent commands.

Claude Code takes a prefix path literally, with no `~` or `$HOME` expansion.
An argument-carrying prefix breaks stdio MCP startup. The bare name
`idle-run.sh` resolves through `PATH`. The installer links it in
`~/.local/bin`. Bash calls exit 127 wherever these settings load without the
script on `PATH`.

Add `IDLE_RUN=0` before a command to keep the session's CPU class. The wrapper
looks for the literal `IDLE_RUN=0 ` anywhere in the assembled line because
Claude adds shell setup before the command. The configured hooks opt out so
the five-second gate guard can finish. `/continue-labs` opts out on reopen, and
host lab launches, claims and rebuilds from an idle-class shell refuse and
print the rerun.

On WSL2, a nice-5 probe did a few milliseconds of CPU work, slept 20 ms, and
read runqueue wait from `/proc/self/schedstat`. Each condition ran for five
seconds. The two loaded conditions alternated order across rounds, with 36
busy loops through `idle-run.sh` or at nice 10. Times are in milliseconds.

| Round (starting load) | Load beside probe | Mean wait | p99 wait | On-CPU p50 | Wall p50 |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 (0.50) | None | 0.000 | 0.008 | 3.454 | 3.496 |
| | Idle | 0.597 | 9.162 | 4.061 | 4.164 |
| | Nice 10 | 4.241 | 19.277 | 4.040 | 5.315 |
| 2 (2.85) | None | 0.003 | 0.056 | 3.594 | 3.607 |
| | Nice 10 | 4.539 | 21.625 | 3.990 | 5.161 |
| | Idle | 0.612 | 6.242 | 4.172 | 4.389 |
| 3 (2.95) | None | 0.031 | 0.027 | 3.643 | 3.631 |
| | Idle | 0.411 | 7.027 | 3.889 | 3.938 |
| | Nice 10 | 4.041 | 13.618 | 3.938 | 4.710 |

Idle load cost 10–14% as much mean wait as nice-10 load in these rounds. A
separate diagnostic run measured about 4× the on-CPU time with 36 busy loops
of either class. CPU contention can still slow the work itself.

With `RLIMIT_NICE=0`, leaving `SCHED_IDLE` requires privilege. A daemon started
from an idle-class shell keeps that class for its lifetime. An sccache server
started before the prefix applied stays normal-class; `sccache --stop-server`
lets the next agent build restart it idle-class. For Claude, check
`ps -eo pid=,cls=,args= | grep '[d]aemon run'`. `IDL` is idle-class, `TS` normal.
To recover an idle-class Claude daemon, stop its sessions so it exits, then
start a lab from a pane.

The unprivileged way out is `systemd-run --user` without `--scope`: the user
manager starts the service at `SCHED_OTHER`. Running Claude sessions pick up the
prefix when restarted.

## Landing with `/to-main`

`/implement-task` commits the task at handoff. Revise commits its fixes. In a
repo with `./merge-to-main.sh`, both then rebase onto the newest `main`, so a
conflict surfaces there instead of stopping the landing hook. When
work named by the task remains unlanded, the task file carries a `## What's left`
section.

An executable `./merge-to-main.sh` at the repo root opts in. A typed `/to-main`
without arguments lands a clean branch with one matching active lab task and
no `## What's left`. The `UserPromptExpansion` hook records the landing in the
task, completes it, and reports the result without a model call.

The repo's `./merge-to-main.sh` exits 0 after its landing steps succeed,
leaves HEAD on the landed commit, and prefixes warning lines with `warning:`.
A later step can fail after the branch lands. The hook passes that output to
Claude and leaves the task active. The hook skips the project rules on a status
change, so a project with such rules must not ship the script.

Arguments, repos without the script, and landings that need attention reach
Claude. The hook passes on errors and says how far it got. If the task gains a
`## What's left` during the merge wait, it stays active. The hook waits for
the merge, including its lock, for up to an hour. Esc or the timeout can kill
the hook mid-merge.

## Task workflow scripts

- `task-brief.sh` reads the task and lists its context files for planning,
  implementation, review and exercise. Its claim mode checks dependencies
  and hands back the task's new path.
- `codex-run.sh --report` gives the implement relay the claims check and
  final message after the run ID. Review and cold-read callers use ID-only output.
- `task-complete.sh` checks the PR, records the Resolution, completes the task
  and cleans up the branch for `/complete-task`. Rerun from the same branch, it
  finishes a completion whose publish or cleanup failed.
- `handoff-gather.sh` reads gates, Git state and task pointers for the handoff.
  `recipe-gaps.sh` adds exercise bullets and publishes the recipe.

Claude runs these as ordinary Bash calls so it can handle failures. With
skill input preloading, a nonzero exit or a denied call in a fork can abort
the skill before its instructions run.

## Fork recovery

`context: fork` commands run as subagents, so a fork that dies leaves its edits in
the tree and its reasoning nowhere. `SubagentStart`/`SubagentStop` hooks
(`scripts/fork-registry.sh`, wired in `claude/settings.json`) log every
run under `~/.claude/forks/<agent_id>/` — **a dead fork is an entry that never
closed.** `fork-recover.sh` lists open entries and reconstructs one from its
transcript and scratchpad; `/recover-fork` folds that together with the working tree;
`fork-recover.sh --tokens` rolls up what a session's forks kept out of the caller's
context.

The registry is also the only channel a fork has to its own children: a dispatching
subagent is not reliably notified when a child finishes, `TaskOutput` doesn't exist
inside a fork, and a child's return goes to the top-level session instead. So a child
writes its report to a file and returns only that path, and the dispatcher waits on
`fork-collect.sh <report-dir> <agent-id>:<file>...`, which gives up rather than hanging
when an entry never closes. When reading
entries: `TaskStop` doesn't fire `SubagentStop`, so a killed fork looks exactly like a
dead one, and `started` is rewritten on resume.

## Change exercise

The `/fork-exercise` command runs the branch's change the way its user would —
the command, script or service call, not the tests — and returns what it showed,
what broke and what it couldn't show. It is the step after Local CI in
`/implement-task`, whose handoff counts what was shown, broken and unverified,
names the transcript, and lists what is unverified or still broken as needing
the user, except pre-existing bugs, which it files or drops (**Discovered tasks**). Each run that serves as evidence goes through
`exercise-run.sh <file> -- <command>`, which appends the command, its verbatim
output and exit code as a numbered entry; the transcript is `evidence.md` in the fork's scratchpad, pruned with
it by the registry once closed past its retention period. Each project's entry points and off-limits runs live in `EXERCISE.md`
in its context store dir. At the handoff, `recipe-gaps.sh` publishes the gaps
the exercise reported and `/implement-task` shows how many it added, for veto.

## Return contracts

A required field has three states, so an omission is never read as none. The
callee writes entries or an explicit none: `Rulings: none`, `Filed: none`, `Skipped: none`, or
`Conformance: accepted` for an accepted verdict. Only the relay marks what is missing:

- `<Field>: not reported` when the return omits the field: `Rulings: not reported`,
  `Filed: not reported`, `Skipped: not reported`, `Conformance: indeterminate — not reported`.
- `<Step>: no report` when the fork died, returned nothing or omitted the closing
  line it owes: `Lessons learned: no report`, `Exercise: no report`, `Deep review: no report`.
  The marker means the return is incomplete. Beside it, keep only the side-effect
  lines that arrived (`Filed:` and `Not filed:` from any step, the deep review's
  count line, and the lessons learned fork's `C` and `Not written:` lines). Only
  the last line can arrive truncated. Keep a truncated side-effect line only if
  it still names what it reports, such as the task filename, the fault, or the
  number of findings applied.

Every later drop or omit rule must except the marker so it reaches the user.
A relay that closes its output ("these blocks and nothing else") or caps a block
gives every line its callees' return formats allow, partial and failed returns
included, a place or an explicit drop, and a cap over lines that must all appear
says how to combine them.

## Task tiers

Most of a yolo run's cost is fixed: planner, cold read, reviewers and exercise cost
about the same for a 20-line change as for a 500-line one. `/yolo-task` sizes the task
at the claim into a tier. Local CI and red-green are the same in all three.

| | Light | Medium | Full |
| --- | --- | --- | --- |
| Flag | `--light` | none | `--full` |
| Planner | none | Opus | Fable |
| Cold read | no | no | yes |
| Review | one Opus reviewer | the always-run reviewers and conformance | those, the triggered optional ones and a verifier |
| Lessons learned | no | no | yes |
| Change exercise | no | when tests can't show the result | yes |

Medium is the default, in `/implement-task` and `/fork-review` too. A medium review
still runs the security or Codex reviewer when the diff meets its trigger, and its
orchestrator checks the findings itself. `/review-branch` run by hand is the full
line-up unless given `--core`.

`review-diff.sh` prints `Error handling touched: yes|no` above the diff. On `no` the
silent-failure reviewer is skipped: every changed file is source or prose, and no
changed line looks like an error path. Shell, prompts, config and unknown file types
always count as `yes`.

Reviewers on one model share one reading of the diff. The Sonnet orchestrator reads it,
then forks the test, comment and conformance reviewers; the Opus code reviewer forks
the silent-failure one. A fork's first request reads its parent's cache instead of
paying for the diff again. It also runs on the parent's model, effort and tools, so a
forked reviewer is read-only by its prompt alone. Where a fork can't run, the named
agent does. The diff shows each changed Rust, C++ and Python function whole, so
reviewers open fewer files.

Dispatched by name, the silent-failure, test and conformance reviewers start without `CLAUDE.md`
(`omitClaudeMd`), so a rule one of them needs goes in its brief or is grepped for. The
code and comment reviewers judge against `CLAUDE.md` and load it.

The planner finishes the plan on its own recommendations before it returns questions.
Taking them all parks the plan without waking it: a planner resumed more than five
minutes later pays for its whole context again. `claude/prompts/keep-cache-warm.md` has
the same limit for waits inside a fork.

The review is the backstop for a task misjudged as light: a diff over its limit, or one
that meets an optional reviewer's trigger, gets the medium review and is exercised like a medium task.
The handoff's `Light task:` line gives the reason, so a bad call is visible.

`/yolo-task` and `/implement-task` labs run their session on Sonnet, and so does the
review orchestrator. The Claude implementer stays on Opus: below Opus,
`/forkwc-implement` always dispatches `/fork-implement`, which sets its own model,
since an inheriting fork runs on the session's. The light review has its own command,
`/fork-review-light`, for the same reason: its one reviewer runs on Opus.

## Rulings

An implementer returns each choice it settled alone, below the bar for asking, as
`Ruling: <decision> — <why> — <cost if wrong>` (Codex: the schema's `rulings`
field). `/implement-task` keeps them across every implement round. Its handoff counts
them all and shows at most three, costliest if wrong first: those that change what the
user can observe or depart from the plan, and take more than a mechanical edit to undo.
The rest are shown when the user asks.

## Lessons learned step

The `/fork-lessons-learned` command turns each lesson of a run — a finding the deep
review applied, a correction the user made in Revise — into the cheapest form
that stops a future agent repeating it. A lesson the current tree already
guards, or that only this task could hit, writes nothing. The rest go down a
ladder, first form that holds: a test or lint rule, kept only if it passes on
the tree and fails on the defect in a throwaway copy; one line in the nearest
existing project `CLAUDE.md`; a glossary term or ADR in the context store. A
lesson whose fix lives in the agent harness itself is filed as a dotfiles task
instead, if the mistake reached the user or lost work. `/implement-task` runs it between the deep review and Local CI, and
Revise after a fix round; the handoff or report names, for veto, where each check,
`CLAUDE.md` line or doc went on its `Lessons saved:` line and each filed task on `Filed:`. The deep review names its `triage.md` in its
return so the step reads only this run's findings: the registry keeps every past review's triage.

## Sweeps

After writing its done marker, `sync.sh` starts the sweep runner detached.
It runs every due sweep, most overdue first, across the projects in
`~/.config/dotfiles/sweeps.conf` (one project per line, `#` comments).
An absent or empty config disables scheduled runs. Each project has a
`qa-context` and a `quality` sweep, each kind due seven days after its last
run. A project's sweep of one kind waits while two or more tasks it filed
are open. A `qa-context` run files at most one task, listing every
contradiction no task covers yet. Quality sweeps require a clean default
branch. Before each run the runner refreshes usage and stops above 80% of the
all-models weekly limit. It tries each sweep at most once per launch.

A `claude-md` sweep, due seven days after its last run, covers only projects
that opt in with a tracked `.claudesweep` at the repo root. The sweep needs a
clean default branch. Every run reads every tracked `CLAUDE.md` and the tracked
files they `@`-import. The marker lists what else to judge, files read only on
demand such as skills, commands, agents, prompts and docs: one repo-relative
path per line, a `.md` file or a directory, with `#` comments. With no path lines
the run reads only the `CLAUDE.md` files and their imports; a path that matches
no tracked `.md` file fails it. Of the listed files a run takes a slice of about
600 lines, whole files, never-read files first, then the least recently read. It
looks for rules that are outdated, duplicated, already enforced by a check or
enforceable by one, vague or, in an always-loaded file only, too narrow for it. It
also names at most three rules per run, in files named `CLAUDE.md` only, that no
trial has measured; whoever works the "Prune agent instructions" task runs them
through a with/without trial. A project has at most one open "Prune agent
instructions" task and, for the rules a check could enforce, one open "Enforce
agent instructions" task: a run adds new findings to it, and files one only if
none is open. With both open, the sweep waits. The sweep never edits what it
reads, adds a check or runs a trial itself.

A `test-bloat` sweep, due 14 days after its last run, covers only projects that
opt in with a tracked `.testsweep` at the repo root. The file's text is the
project's proof method: how to show that a rebuilt suite catches everything the
old one did. An empty file means breaking the code by hand. The sweep needs a
clean default branch, inventories the tests of up to three areas and files at
most one "Rebuild tests" task per run. Echo tests it lists are exempt from the
proof. It never rewrites tests itself.

A `test-echo` sweep, due seven days after its last run, looks for echo tests:
the expected value is copied from the source or computed by the same logic, with
no independent reason for it. It covers the projects `test-bloat` does, by the
same tracked `.testsweep`, and needs a clean default branch. A run takes a slice
of about 3000 lines, whole test files, never-read files first, then the least
recently read. Each finding says to drop the test or replace it with a test of
the effect. A project has at most one open "Drop echo tests" task: a run adds
new findings to it, and files one only if none is open. A test a task already
lists as an echo test isn't filed again, even once that task is closed. One
added while someone was working on the task counts only while the task is open.
The sweep never edits tests itself.

A `build-cost` sweep, due 28 days after its last run, looks for the project's
own functions and macros that make its build slow. It is Rust only and covers
only projects that opt in with a tracked `.buildsweep` at the repo root. The
file names the build targets to measure, one per line, each as cargo's flags for
it (`--lib`, `--test all`, `--lib --profile test`), with `#` comments; no target
lines means `--lib`. The sweep needs a clean default branch. It compiles in
`~/.cache/sweep-build-cost/<project>`, a scratch directory it keeps between
runs, and installs `cargo-llvm-lines` and `cargo-expand` itself if they are
missing. It files at most three "Trim build cost" tasks per run and never edits
code itself.

An `implicit-state` sweep is due 28 days after its last run. It needs a tracked
`.statesweep` at the repo root and a clean default branch. It dispatches one
finder over the whole project, then one verifier if the finder reports defects.
A project has at most one open "Judge and fix implicit state findings" task.
Each run adds new findings to it or files one if none is open. The sweep skips
defects a task already covers, including canceled tasks and "not worth it"
verdicts, and behaviour the glossary or an ADR records as intended. A defect
recorded as fixed that returns is new unless another task covers it. The sweep
never edits code itself.

`~/repos/context/<project>/SWEEPS.md` records finished runs and drives
quality module rotation, `claude-md` and `test-echo` file rotation, `test-bloat`
area ranking and `build-cost` hotspot ranking. Findings go to the project's task
queue. Run output goes to `~/.local/state/sweeps/<project>-<kind>-<date>.log`.
The runner records failures and skips in `runner.log` there. Each run's
verdict, duration and Claude token counts go in `runs.log`.

A tracked `.nosweep` file opts its directory and everything below it out of
every kind. Put the reason in the file.

Use `just sweep <project> <kind>` or `sweep.sh <project> <kind>` to force
`qa-context`, `quality`, `claude-md`, `test-bloat`, `test-echo`, `build-cost` or
`implicit-state`. Forced runs bypass scheduling and usage gates. The applicable
`.claudesweep`, `.testsweep`, `.buildsweep` or `.statesweep` opt-in and clean
default branch requirements still apply.

## Discovered tasks

A fault met outside the plan while implementing, reviewing or exercising a task
counts only if someone using the project as intended would hit it, or it loses data or
leaks a secret; the rest is dropped. The implementer fixes a small one in the same
diff, since every filed task costs a whole run, and the handoff names it on its
`Fixed too:` line. Anything bigger is filed, and so is whatever the review or the
exercise finds. `taskania create --from <id>` writes a `Discovered-from:` line naming
the task whose work turned it up. The rule is **Discovered work** in
`claude/prompts/implement-steps.md`. The implement, review and lessons learned forks
file their own. `/implement-task` files the exercise's `pre-existing` bugs, since
the exercise fork writes nothing outward, and its handoff names every filing on
its `Filed:` line.

## Gate guard

Green Local CI should mean the gate ran unweakened. Two scripts, neither a
security boundary; the first also holds Bash rules that have nothing to do with the
gate, since they need its tokeniser:

- `scripts/gate-guard.sh`, a `PreToolUse` hook on `Bash` and `Edit|Write`.
  Bash: **denies** a command that skips git or prek hooks — `--no-verify` on any
  git subcommand, `git commit -n`, a `core.hooksPath` override (`git -c`,
  `--config-env`, `git config`), a `SKIP=`/`PREK_SKIP=` assignment. It
  tokenises the command, so a flag inside quotes or a heredoc body (a commit
  message, a grep pattern) passes. Edit/Write: **asks** you before an existing
  gate file changes; creating one passes. Anything it can't read is allowed.
  It also **denies** a recursive `rm` of an absolute, `~` or `$HOME` path unless
  the path names something inside `/tmp`: `/tmp/*` and `/tmp/$X` are denied, since
  either can be all of `/tmp`. `rm -rf "$D"` passes, unresolved.
  Two more Bash **denials** apply in every project:
  - a `git commit -m` whose title is over 50 characters or starts with a lowercase
    letter, the message given inline or as `"$(cat <<'EOF' …)"`. A title holding a
    variable, a `fixup!`/`squash!`/`amend!` one, and a message from `-F` or an
    editor pass.
  - an `mv` or `git mv` with either side in `<project>/<status>/` of the tasks repo
    (`$TASKS_ROOT`, else `~/repos/tasks`): `taskania` verbs commit and push. A path
    that starts with a variable other than `$HOME`, or is relative after a `cd` in
    the same command, passes.
- `scripts/gate-scan.sh` scans the branch diff for gate weakening (silenced
  lints, ignored or deleted tests, `todo!`, gate-file and `[lints]` edits).
  It reads the diff, not tool calls, so it covers what the hook can't see:
  edits made through Bash and Codex's edits, which bypass Claude hooks.
  `/fork-review` returns its lines under `Gate:`. `handoff-gather.sh` runs it on
  the final tree for `/implement-task`.

The gate-file list lives in `gate-guard.sh` (`GATE_FILES`); the scan reads it
through `gate-guard.sh --gate-files`.
