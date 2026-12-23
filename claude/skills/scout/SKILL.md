---
name: scout
description: Scout external sources (repos, essays, docs) for ideas worth adopting into the agentic flow, then file the user's picks as tasks
disable-model-invocation: true
argument-hint: "[focus] [--sources N]"
---

Run a **scouting** pass: one cheap scout per external source, each returning the few ideas worth adapting into the user's agentic flow. You coordinate — pick sources, brief, dispatch, verify, synthesize — then turn the user's picks into tasks. The arguments may narrow the focus or set the source count (default 50).

The memory between runs is the **scouting records** in `~/repos/context/scouting/`, one per run, used like ADRs. `~/.claude/skills/grill-me-with-docs/ADR-FORMAT.md`, section **Scouting records**, has their format, numbering and supersede rule. Run `context-sync.sh` before reading the context store. A rejected offer comes back only with a reason its rejection doesn't cover. No `scouting/` yet: nothing to read, step 9 creates it.

## Steps

1. **Map the setup.** Scouts propose only deltas, so they need the harness as it is on disk: the `description` of every command, agent and skill under `~/.claude/`, the hooks and permission rules in `~/.claude/settings.json`, and the task template in `~/repos/tasks/CLAUDE.md`. The projects in play are the dirs of `~/repos/context/` except `scouting/`, narrowed to the ones the focus or the user names, if any. Read each one's glossary intro and ADR titles there, plus the flow, CI and testing parts of its `CLAUDE.md` when the repo is checked out. Then list `scouting/` and open the records whose file names match the focus; without a focus, the agentic flow is the topic. Done when you hold a setup summary of facts checked on disk (≤40 lines), one line per project (stack, how it ships, where it hurts), and the rejections of the opened records.

2. **Pick sources.** Start from what's popular now — a few web searches for skill repos, agentic workflow repos and practitioner essays from recent months — then grep all records and the in-play projects' `adr/` for each candidate, by name and URL. Prefer sources no record lists or that changed since the latest record that does; pass over one that offers only what an ADR decided against. Cover:
   - skill and plugin repos
   - Claude Code's own changelog and docs, for built-ins released since the latest record that lists them — always one scout
   - workflow and spec frameworks; orchestrators and task tools
   - practitioner essays
   - one targeted search per project stack
   - two **sweepers**, over an awesome list and a skills registry, each told in its focus note to skip this list's other sources and any that a grep of `~/repos/context/scouting/` finds

   Search queries stay generic: no project names, employer or personal details. Done when you have a numbered list: `NN`, name, URL, slug, one-line focus note.

3. **Brief.** Fill [BRIEF.md](BRIEF.md) into `/tmp/scout-<date>/BRIEF.md`. Done when no `{{…}}` placeholder remains.

4. **Dispatch.** All scouts in one message: `Agent` with `subagent_type: general-purpose`, `model: opus`, `effort: low` — the user's chosen trade of depth for breadth. The prompt is three lines: read the brief and follow it exactly; scout `NN` and its slug; the source URL and focus note. Then wait for completion notifications, with a one-line tally as batches land. Mark a report **weak** when it admits writing from memory or skimming only an index.

5. **Verify.** Scouts skim, so their overlap and feature claims are guesses until checked. For every candidate you might offer, confirm what it rests on: a built-in against `claude --version` and the changelog or docs page; "the user has no X" against the files; a project claim against the project repo; a package version against its registry. Done when each surviving candidate's load-bearing claim is confirmed or carries a stated caveat.

6. **Synthesize.** Cluster candidates by mechanism across reports — independent scouts converging on one mechanism is the strongest signal. Grep all records and the in-play projects' `adr/` for each candidate's mechanism, under its other names too: a rejection in a record you didn't open counts as much. Drop what the setup already does, and what was rejected or decided against, unless there is a reason that decision doesn't cover. Number the **offers** globally, grouped by theme, each as:
   - **N. Short title** — sources · cost S/M/L · projects
   - **What:** the mechanism and how it's used
   - **Solves:** the concrete gap in this setup
   - **Why:** the payoff in oversight, speed or quality

   Open with the top five; close with a one-line-each dropped list and the caveats. Done when every candidate from every report sits in an offer, a merge, or the dropped list.

7. **Triage.** The user answers by number. Every time you refer to an offer, pair its number with its short title — the user won't remember which is which. Answer their questions before filing.

8. **File.** One task per accepted offer via `taskania create`, in the project where the work lands. Group offers that touch the same files, add `Depends:` between dependents, give lukewarm accepts priority `U`. The body carries the gap, the mechanism, the user's constraints from their reply, and upstream URLs with file paths (the `/tmp` clones are gone by planning time). Done when every accepted offer maps to a task.

9. **Record.** Write this run's record as the next number in `scouting/`, per the format file. If the run overturned an earlier outcome, mark that offer's line in the old record. Route what the user revealed about how they work as the format file says: a rule for one project that fits a glossary entry or an ADR into that project's context store dir, never into a code repo's `CLAUDE.md`; the rest stays in the record. Publish with `context-commit.sh --project scouting "scouting: run — <slug>"`, and any glossary entry or ADR with `context-commit.sh --project <project> "<project>: term|adr — …"`.
