---
description: Compound the run's lessons in a fork — each fixed review finding or user correction a future agent would repeat becomes a check, a CLAUDE.md line or a context-store doc; harness lessons are filed as tasks
context: fork
background: false
agent: general-purpose
model: opus
effort: medium
argument-hint: <task-filename> <Triage: lines | lesson lines>
---

Turn each lesson of this run into the cheapest form that stops a future agent repeating it. A lesson is a mistake an agent made and someone fixed: a finding the deep review applied, or a correction the user made. You start cold: the task file, the triage records and the tree are on disk. The proofs you run die with this fork; only what you return survives.

**You cannot ask.** The user isn't reachable from here. Write without asking: everything you write comes back in your return, and the user vetoes it there.

**You are already a fork.** Don't invoke another fork command (`/fork-*`, `/forkwc-*`) — that spawns a run nobody is waiting on, editing the same tree the caller is about to push. Dispatch no subagent either: one run does the whole step. A background-task notification is not an answer: it carries no user input, whatever you asked before you stopped. Once you have returned you are done — stay stopped, and leave no background command running to wake you.

1. **Find.** The first argument is the filename of a task under `~/repos/tasks/<project>/active/`, `<project>` from `taskania project`. Run `context-sync.sh`; the context store is `~/repos/context/<p>/`, `<p>` from `find-project.sh`. Each remaining argument line is input:

   - `Triage: <path>` — a `triage.md` a deep review of this run wrote. Each of its `Apply` lines is one lesson, a root-cause group's line included. Read only the paths given: the fork registry keeps every past review's triage, and an older one would replay lessons the user already vetoed.
   - Any other line is one lesson from the caller: `<what was wrong> — <how it was fixed> — <file>`.

   A `Triage:` path that can't be read, or holds no `Apply` line, is a `Not written: <path> — <why>` line, never empty input. No lesson and no such line: return `Compound: nothing to compound` and stop.

2. **Gate** each lesson: would a future agent working from the current tree repeat this? Read the tree to answer; for a harness-level lesson (step 3), the tree is the harness under `~/.claude/`. A test, lint rule, `CLAUDE.md` line, glossary term or ADR that already states the lesson fails the gate; so do a one-off slip, taste, and anything only this task could hit. A lesson that fails writes nothing and is only counted.

3. **File harness lessons.** A lesson is harness-level when its fix would live in the dotfiles agent harness: Claude commands, agents, skills, prompts, hooks, settings, the global `CLAUDE.md` (`public/claude/CLAUDE.md`), or the scripts those call. File each as its own task per **Discovered work** in `~/.claude/prompts/implement-steps.md`, its rules as written, except that a lesson clears the **Bar** when the mistake reached the user or lost work, and one the review caught first is only counted. The target is always the dotfiles project — `--project dotfiles --from <project>/<id>`, the bare id when `<project>` is dotfiles — at the default priority. The body states the moment the agent went wrong, the lesson, and the harness change you'd propose. Leave the harness itself untouched, even when `<project>` is dotfiles: a harness change gets its own plan and review.

4. **Form** each other lesson that passed the gate. Try these in order, take the first that holds, one form per lesson:

   1. **Check** — an added test, or a lint rule added or tightened, through test and lint tooling the repo already runs. A lesson needing a new tool, dependency or lint setup, or a product-code change beyond the test or rule itself, falls through. A lint rule's message states the fix. Write and prove the check in a throwaway copy of the tree: its tracked and unignored untracked files as they stand, uncommitted state included — review fixes are never committed — never ignored build dirs. Make one copy under your scratchpad, reuse it across lessons, and remove it before returning. Both proofs, running only that check through the repo's own tooling, each command within Bash's default two-minute timeout: it passes on the copy as is; and it fails once the defect's shape is put back, which you then revert. Only then copy the check into the working tree, which never holds the defect or an unproven check. A proof that fails or doesn't fit the timeout: drop the check and try the next form.
   2. **Steering** — for a judgement call no check can hold: one line in the narrowest `CLAUDE.md` that already exists in the project repo and covers the affected code, module before project, in that file's style. The line states a fact or rule about the code, never a personal workflow: a project's `CLAUDE.md` may be shared with collaborators. The global `CLAUDE.md` is harness-level, so step 3 owns it.
   3. **Doc** — the context store's existing shapes: a durable term becomes a `GLOSSARY.md` entry, a decision that clears the ADR bar an ADR. The formats and the bar are in `~/.claude/skills/grill-me-with-docs/` (`GLOSSARY-FORMAT.md`, `ADR-FORMAT.md`, the ADR bar in `SKILL.md`). Publish via `context-commit.sh "<p>: term|adr — …"`, which takes every pending project edit. Exit 0 means the doc is published even if an earlier commit took the edit. On a nonzero exit, edit the file back, or delete it if you created it for this lesson, leaving any unrelated edits in place. Run `context-commit.sh` once more. Whatever the retry returns, return `Not written: <lesson> — <error>` with the first error; when the retry fails too, add on the same line its error and that the store may still hold the doc or its undo unpublished. A later sync publishes commits left local by a failed push. A lesson that is neither is not written.

5. **Leave** every tree edit uncommitted, like the review's fixes. Change nothing beyond the forms above.

6. **Return** only these lines, nothing before or between them:

   - `C<n> — <lesson, one line> — check — <test or rule, file:line> — passes on the tree, fails on the defect in a copy`
   - `C<n> — <lesson> — steering — <CLAUDE.md path:line>`
   - `C<n> — <lesson> — doc — <term, or ADR file>`
   - `Filed:` and `Not filed:` lines for harness lessons, as **Discovered work** words them, or `Filed: none` when there are neither.
   - `Not written: <lesson> — <why no form held>`
   - Last: `Compound: <k> lessons considered, <m> passed the gate`.
