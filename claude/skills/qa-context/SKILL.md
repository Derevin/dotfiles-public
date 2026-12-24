---
name: qa-context
description: Lint the project's context store, autofix format issues, and check its claims against the code
disable-model-invocation: true
context: fork
background: false
agent: general-purpose
argument-hint: "[project] [--file]"
---

Lint one project's context store. Apply the format rules and report claims the code contradicts. With `--file`, also file the contradictions and record the sweep. The caller sees your fork's return.

The rules live in `~/.claude/skills/grill-me-with-docs/GLOSSARY-FORMAT.md` and `ADR-FORMAT.md` beside it. Read both first. The pass fixes and removes; rules that ask for new content (example dialogue, relationships) are for authoring and stay out of it.

Each editing step ends with one `context-commit.sh --project <project> "<project>: qa — <kind>"` to publish every pending project edit. It's fine if the commit carries other edits or an earlier commit took this step's edits and left nothing to commit. Count each step's own edits under its kind in the return and `SWEEPS.md`, whichever commit carried them.

1. **Resolve.** Accept an optional project and `--file` in either order. Without a project, use `find-project.sh`. Use the current repo if `find-project.sh` there names that project. Otherwise source `~/.config/dotfiles/lab.conf` if present and use `LAB_<PROJECT>_CHECKOUT` or fall back to `~/repos/<project>`. Uppercase the key and replace each non-alphanumeric with `_`. Run code searches from inside that checkout. Run `context-sync.sh` and look for `~/repos/context/<project>/`. If refresh fails or the directory is absent, stop. For a missing context directory, name the projects the store holds. If the code checkout is absent, skip steps 2 and 6 and say so in the return. In `--file` mode, a missing checkout also stops the run; on any of these, file nothing, leave the ledger untouched and end with `Sweep failed: <why>`. If `GLOSSARY-MAP.md` lists several glossaries and `adr/` dirs, lint each.

2. **Stale terms.** A term is stale when the code has no trace of it — any casing or separator form, identifiers and UI strings alike — yet `git log -S` shows it once had one. A term the code never named is a concept, not stale. Remove each stale entry and every mention of it elsewhere in the store. Commit `stale terms`.

3. **Glossary rules.** Check every entry against every rule, editing it until it passes. Stripped spec is dropped — the code and tests hold it — unless it records a trade-off that clears the ADR bar and no ADR covers it; then write that ADR. A merge keeps the better name and lists the other under _Avoid_. Done when every entry passes every rule. Commit `glossary rules`.

4. **Below-bar ADRs.** Delete an ADR that plainly records the obvious path, with no real alternative behind it. A deliberate deviation stays however cheap it is to reverse: it is what stops the next reader "fixing" it. A doubt keeps it: deleting loses the why. Rewrite each reference to a deleted ADR elsewhere in the store so none dangles. Commit `below-bar ADRs`.

5. **Superseded ADRs.** An ADR a later one reverses gets a `superseded by` status per `ADR-FORMAT.md`; a line a later ADR overturns is amended to agree. Commit `superseded ADRs`.

6. **Code contradictions.** Check every remaining ADR, glossary definition, glossary `## Relationships` line and `EXERCISE.md` entry point against the code. Report only claims that conflict with what the code does. Skip claims about code under a directory that holds a tracked `.nosweep`. A claim implemented on an unmerged branch (`git log --all -S`) or planned by an open task under `${TASKS_ROOT:-$HOME/repos/tasks}/<project>` is in flight. Exempt it from contradictions. Edit nothing in this step.

7. **File and record** when `--file` is set. Enumerate the project's task files under `${TASKS_ROOT:-$HOME/repos/tasks}` across `todo/`, `planning/`, `planned/`, `active/`, `stale/`, `done/` and `canceled/`. Read titles and bodies. Skip a contradiction a task already covers, regardless of status or shifted line numbers. File one priority-N task for all remaining contradictions with `taskania create --project <project> --body-file - "Settle context contradictions"`; file none if nothing remains. Give each contradiction its own numbered item: the record, the contradicted claim, what the code does, and `file:line`. State above the list that every item needs its own ruling on which side is right, then the record amended or the code changed. Record the ID Taskania returns.

   As the last step, append `- YYYY-MM-DD qa-context — commits: <kind (count), …> — filed: <ID or none>` to the project's `SWEEPS.md`. Use the local date and `commits: none` if there were no autofixes. Publish with `context-commit.sh --project <project> "<project>: sweep — qa-context"`. If publication fails, a line committed locally counts. Check the committed file before removing an uncommitted line you appended. If filing or committing fails, end with `Sweep failed: <why>` and leave no uncommitted sweep line.

**Return** one line per kind of autofix with its count. Give each contradiction its own line of the form `ADR-NNNN — what it decides — what the code does — file:line`, using `GLOSSARY:<term>` or `EXERCISE:<entry point>` for the other claims. Report each in-flight claim as `<claim> — <branch or task>`. Include the ID filed in `--file` mode. A clean store returns `Clean.`
