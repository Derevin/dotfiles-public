---
name: scout
description: Scout external sources (repos, essays, docs) for ideas worth adopting into the agentic flow, then file the user's picks as tasks
disable-model-invocation: true
argument-hint: "[focus] [--sources N]"
---

Run a **scouting** pass: one cheap scout per external source, each returning the few ideas worth adapting into the user's agentic flow. You coordinate — pick sources, brief, dispatch, verify, synthesize — then turn the user's picks into tasks. The arguments may narrow the focus or set the source count (default 50).

The **ledger**, `~/repos/context/SCOUTING.md`, is the memory between runs: sources already scouted, offers adopted and rejected with the user's reasons, and standing context on how the user works. Run `context-sync.sh` before reading it. A rejected offer comes back only with a reason its rejection doesn't cover. No ledger yet: start one at step 9.

## Steps

1. **Map the setup.** Scouts propose only deltas, so they need the harness as it is on disk: the `description` of every command, agent and skill under `~/.claude/`, the hooks and permission rules in `~/.claude/settings.json`, the task template in `~/repos/tasks/CLAUDE.md`, and the flow, CI and testing parts of each project's CLAUDE.md (projects from the ledger, plus any the user names). Read the ledger. Done when you hold a setup summary of facts checked on disk (≤40 lines), one line per project (stack, how it ships, where it hurts), and the ledger's rejections and standing context.

2. **Pick sources.** Start from what's popular now — a few web searches for skill repos, agentic workflow repos and practitioner essays from recent months — then fold in the ledger, preferring sources it hasn't seen or that changed since its last run. Cover:
   - skill and plugin repos
   - Claude Code's own changelog and docs, for built-ins released since the last run — always one scout
   - workflow and spec frameworks; orchestrators and task tools
   - practitioner essays
   - one targeted search per project stack
   - two **sweepers**, over an awesome list and a skills registry, each handed the covered sources to skip

   Search queries stay generic: no project names, employer or personal details. Done when you have a numbered list: `NN`, name, URL, slug, one-line focus note.

3. **Brief.** Fill [BRIEF.md](BRIEF.md) into `/tmp/scout-<date>/BRIEF.md`. Done when no `{{…}}` placeholder remains.

4. **Dispatch.** All scouts in one message: `Agent` with `subagent_type: general-purpose`, `model: opus`, `effort: low` — the user's chosen trade of depth for breadth. The prompt is three lines: read the brief and follow it exactly; scout `NN` and its slug; the source URL and focus note. Then wait for completion notifications, with a one-line tally as batches land. Mark a report **weak** when it admits writing from memory or skimming only an index.

5. **Verify.** Scouts skim, so their overlap and feature claims are guesses until checked. For every candidate you might offer, confirm what it rests on: a built-in against `claude --version` and the changelog or docs page; "the user has no X" against the files; a project claim against the project repo; a package version against its registry. Done when each surviving candidate's load-bearing claim is confirmed or carries a stated caveat.

6. **Synthesize.** Cluster candidates by mechanism across reports — independent scouts converging on one mechanism is the strongest signal. Drop what the setup already does or the ledger rejected. Number the **offers** globally, grouped by theme, each as:
   - **N. Short title** — sources · cost S/M/L · projects
   - **What:** the mechanism and how it's used
   - **Solves:** the concrete gap in this setup
   - **Why:** the payoff in oversight, speed or quality

   Open with the top five; close with a one-line-each dropped list and the caveats. Done when every candidate from every report sits in an offer, a merge, or the dropped list.

7. **Triage.** The user answers by number. Every time you refer to an offer, pair its number with its short title — the user won't remember which is which. Answer their questions before filing.

8. **File.** One task per accepted offer via `taskania create`, in the project where the work lands. Group offers that touch the same files, add `Depends:` between dependents, give lukewarm accepts priority `U`. The body carries the gap, the mechanism, the user's constraints from their reply, and upstream URLs with file paths (the `/tmp` clones are gone by planning time). Done when every accepted offer maps to a task.

9. **Ledger.** Record the run in the ledger. It has two sections: `## Standing context` — what the user revealed about how they work, merged in rather than appended per run — and `## Runs`, one `###` entry per run (date, source count, focus) listing sources scouted, adopted offers with their task titles, rejected offers with the user's reason, offers not picked, and candidates dropped before offering. Publish it with `context-commit.sh --scouting "Scouting: <what changed>"`.
