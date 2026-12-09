---
name: qa-context
description: Lint the project's context store — autofix the glossary and ADRs against their format rules, report ADRs the code contradicts
disable-model-invocation: true
context: fork
background: false
agent: general-purpose
argument-hint: [project]
---

Lint one project's context store. Entries land unreviewed, so this pass is their review: the format rules are the lint rules, a fix a rule settles is an autofix, and only an ADR the code contradicts goes back to the user. You run in a fork — settle everything yourself; the user sees only your return.

The rules live in `~/.claude/skills/grill-me-with-docs/GLOSSARY-FORMAT.md` and `ADR-FORMAT.md` beside it. Read both first. The pass fixes and removes; rules that ask for new content (example dialogue, relationships) are for authoring and stay out of it.

Each editing step ends in one `context-commit.sh --project <project> "<project>: qa — <kind>"` holding only that step's edits: the user vetoes by reverting a commit, so a commit holds one kind of change. A step with no edits commits nothing.

1. **Resolve.** The argument names `<project>`; without one, `find-project.sh` in the current repo does. Its code is the current repo when `find-project.sh` there agrees, else the checkout `LAB_<PROJECT>_CHECKOUT` (uppercased) names in `~/.config/dotfiles/lab.conf`; run every code search from inside it. No checkout on this machine: skip steps 2 and 6, and say so in the return. Run `context-sync.sh`. No `~/repos/context/<project>/`: stop and name the projects the store holds. A `GLOSSARY-MAP.md` lists several glossaries and `adr/` dirs — lint each.

2. **Stale terms.** A term is stale when the code has no trace of it — any casing or separator form, identifiers and UI strings alike — yet `git log -S` shows it once had one. A term the code never named is a concept, not stale. Remove each stale entry and every mention of it elsewhere in the store. Commit `stale terms`.

3. **Glossary rules.** Check every entry against every rule, editing it until it passes. Stripped spec is dropped — the code and tests hold it — unless it records a trade-off that clears the ADR bar and no ADR covers it; then write that ADR. A merge keeps the better name and lists the other under _Avoid_. Done when every entry passes every rule. Commit `glossary rules`.

4. **Below-bar ADRs.** Delete an ADR that plainly records the obvious path, with no real alternative behind it. A deliberate deviation stays however cheap it is to reverse: it is what stops the next reader "fixing" it. A doubt keeps it: deleting loses the why. Rewrite each reference to a deleted ADR elsewhere in the store so none dangles. Commit `below-bar ADRs`.

5. **Superseded ADRs.** An ADR a later one reverses gets a `superseded by` status per `ADR-FORMAT.md`; a line a later ADR overturns is amended to agree. Commit `superseded ADRs`.

6. **Code contradictions.** Check every remaining ADR against the code: does it still do what the ADR decides? Edit nothing here — with no later ADR explaining the drift, you can't tell whether the code drifted or the decision changed. An ADR an unmerged branch implements (`git log --all -S`), or an open task in `~/repos/tasks/<project>/` still plans, is in flight, not contradicted. Done when every ADR is checked.

**Return** one line per commit — its kind and how many entries or ADRs it touched — then each contradiction as `ADR-NNNN — what it decides — what the code does — file:line`, then each in-flight ADR as `ADR-NNNN — <branch or task>`. A clean store returns `Clean.`
