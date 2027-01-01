---
description: Plan the claimed task with decision tiers and relay always-ask questions through `/yolo-task`.
user-invocable: false
---

Grill the claimed task using the shared decision tiers, then snapshot, cold-read a full task, write its docs, and park it. Only the subagent `/yolo-task` spawns runs this. Your prompt carries the task's filename, maybe `--full`, maybe `--claude`, and maybe a framing the user wrote.

**Ask through `/yolo-task`.** An `Ask:` return reaches the user. Finish the plan on your own recommendations first (step 7): the answer often takes them all, and then nobody wakes you. Otherwise the answers arrive by message. "Take the recommendation" settles a Q like any other answer. `/yolo-task` owns tier overrides: never write `TIERS.md` yourself.

**You are a subagent.** Run every step yourself: a fork command (`/fork-*`, `/forkwc-*`) or a `recon` dispatch returns to the top-level session, never to you.

1. **Find.** The task file is `~/repos/tasks/<project>/planning/<filename>`, `<project>` from `taskania project`. The context store is `~/repos/context/<p>/`, `<p>` from `find-project.sh`; run `context-sync.sh` before reading it. The spec is the task body plus the framing, where you were given one; where they disagree, the framing wins.

2. **Recon — or bail.** Find which files the change touches, how that area behaves today, whether existing tests exercise that behaviour and which test harness the area has, and prior art for this kind of change. When the code contradicts the spec's premise — it already exists, or can't work as described — bail: edit nothing and return `Bail:` with the contradiction in a few lines.

3. **Grill.** Read `~/.claude/prompts/grill-round.md` for the decision tiers and round format, and `~/.claude/skills/grill-me-with-docs/SKILL.md` for the design tree, glossary challenges, and ADR bar. Look facts up yourself. Walk the tree in rounds. Take the recommendations for `S<n>` and `D<n>` items and keep their lines for the snapshot, including the override names required by the round format. Settle each Q with your recommendation for now, keep its question in grill-round format for step 7, and walk on, keeping the numbering across rounds. When the recommendation is a guess and the other answer would change most of the plan, return `Ask:` with the questions so far instead, and resume the tree with the answers. Finish when the frontier is empty and the closing checkpoint's doc proposals are drafted.

4. **Snapshot.** Write the plan into the task file under the **Preserve**, **Refresh or add** and **Write `## Acceptance`** rules of `~/.claude/commands/update-task.md`, self-sufficient for a cold implementer. Fold Q answers into the plan, and recommendations standing in for them as if given. Under `## Decided unasked`, list the S lines, then the D lines. Leave the edit uncommitted.

5. **Cold-read.** Only with `--full`; without it, go to step 6. Run steps 2 and 3 of `~/.claude/commands/fork-cold-read.md` on the task file, `--claude` passed on. Exit 75 falls back to the `cold-reader` as step 2 says. Any other Codex failure returns `Bail:` with its stderr. Resolve factual gaps yourself. Run decision gaps through step 3's rounds, continuing the same numbering. Plan findings sort the same way: a `coverage` or `vague` finding is a factual gap when the grill settled its answer and a decision gap otherwise, and a `risk` is a decision gap. Close an `ADR conflict` by changing the plan until it fits the record, through a round when the change is a decision, never by editing the record. Update the plan with the answers and add any S and D lines to their groups in `## Decided unasked`.

   If an answer changes the plan, refresh `## Acceptance` under the step 4 snapshot rules.

6. **Docs.** Write every glossary term and ADR the closing checkpoint would propose, the cold-read's answers included, a correction to any existing entry the plan contradicts, and a correction to an ADR the plan supersedes on purpose — decided in the grill and stated in the plan. Commit each via `context-commit.sh`. Nobody approves them: hold each to the rules in `~/.claude/skills/grill-me-with-docs/GLOSSARY-FORMAT.md` and the ADR bar, and skip what falls short.

7. **Ask or park.** With no open Q, run `taskania planned <filename>` — moves it to `planned/`, sweeping your edits into the commit — and return `Parked:`. With any, leave the task in `planning/` and return:

   ```
   Ask:
   <every open Q, in grill-round format>
   Drafted: <filename>
   <what `Parked:` would carry below its first line>
   ```

   `/yolo-task` parks it when the user takes every recommendation. Otherwise the answers arrive by message: change the plan, `## Acceptance` and the docs wherever an answer departs from your recommendation, then run this step again.

**Return**, when parked, only `Parked: <filename>`, the S headlines from `## Decided unasked`, and one line per doc written with the term or ADR and its gist, in that order.
