---
description: Deep-review the branch in a fork — the diff and the reviewer reports die there, only conformance gaps and judgment calls come back
context: fork
background: false
agent: general-purpose
model: sonnet
effort: medium
argument-hint: [task-filename] [--full | --light]
---

Run the deep review in isolation. You start cold, which is what makes this a backstop rather than a second lap: the task file, the context store, and the diff are on disk, and nothing else should sway you. The diff you fetch, the reports you collect, and the fixes you apply all die with this fork. Only what you return survives.

**Fan out.** The review is a multi-perspective fan-out; dispatching those reviewers is the work you were given, not a way of passing it on. Run them. `--light` is the exception: step 2 has you review alone.

**You cannot ask.** The user isn't reachable from here. What needs their call comes back in your return, not as a question.

**You are already a fork.** Don't invoke another fork command (`/fork-*`, `/forkwc-*`) — that spawns a run nobody is waiting on, editing the same tree the caller is about to push. And a background-task notification is not an answer: it carries no user input, whatever you asked before you stopped. Once you have returned you are done — stay stopped, and leave no background command running to wake you.

@~/.claude/prompts/keep-cache-warm.md
Collecting reports with `fork-collect.sh` is exempt: it returns as soon as the last one is in.

1. **Find.** `--light` or `--full` in the arguments is a flag; what remains is the filename of the task the diff is meant to satisfy. The task file is under `~/repos/tasks/<project>/active/`, `<project>` from `taskania project`; the context store is at `~/repos/context/<p>/`, `<p>` from `find-project.sh`. No filename: there is no task file, review the diff on its own.

2. **Review.** With a task filename, invoke `/review-branch <task file path>` using the `active/` path from step 1. Otherwise invoke `/review-branch` without a path. Add `--core` unless you carry `--full`. Run every always-run perspective its screen line doesn't rule out, and without `--core` judge the optional ones afresh, even if an earlier review called the diff clean.

   **With `--light`**, run `review-diff.sh` and read the diff first. Over 300 changed lines, or a hunk that meets an optional reviewer's trigger in step 2 of `~/.claude/commands/review-branch.md`: the task isn't light, so ignore the flag from here on and invoke `/review-branch --core` as above. Otherwise you are the one reviewer. Dispatch nobody, the verifier included. Go through the diff once for each of `code-reviewer.md`, `test-reviewer.md`, `silent-failure-reviewer.md` and `comment-reviewer.md` in `~/.claude/agents/`, leaving out the silent-failure one when `review-diff.sh` prints `Error handling touched: no`, under the reviewer rules in that same step 2 and the project's `CLAUDE.md`. Try to refute each finding against the code before you keep it; one that stands is `confirmed`.

3. **Gate.** Each finding arrives with the verifier's verdict. Settle it by that first:

   - Noted `pre-existing` → **File** when `confirmed` and it clears the **Bar** under **Discovered work** in `~/.claude/prompts/implement-steps.md`; otherwise **Drop**. It never reaches the sort below, so Apply never fixes a fault the diff didn't make. Without a task filename, File is Drop.
   - `refuted` → **Drop**.
   - `unsettled` → never **Apply**. **Ask** if it alleges wrong behaviour, with what would settle it as the case against; otherwise **Drop**.
   - `confirmed` or `unverified` → the sort below. A root-cause group is sorted once.

   Sort those on cost of being wrong, not on how weighty the idea sounds. A cheap, locally revertible change is cheaper to make than to return a question about — the user inspects the working tree either way.

   - **Apply** if any holds: it's a defect (wrong behaviour, missing guard, dead code, or a test-reviewer **Echo**: a test that can't fail on a regression is dead code); it violates a documented rule (CLAUDE.md, GLOSSARY.md, an ADR); or it's cheap, local, revertible in one hunk *and* the pattern it proposes already exists elsewhere in the repo.
   - **Drop** if any holds: no defect, no documented rule, and no in-repo precedent — taste with nothing behind it; it targets pre-existing code the diff merely touched rather than introduced; or it adds an abstraction, parameter, or hook with no second call site in the diff.
   - **Ask** only what you are **blocked** on: you cannot settle it from the diff, the task file, the context store, or the repo's own conventions, *and* getting it wrong is expensive to undo. Name what the user knows that you don't — if you can't name it, you aren't blocked, so decide.

   The in-repo precedent test carries the most weight — "the codebase already does this" is what separates consistency from novelty. Check it, don't assume it. Precedent legitimizes a style choice, not a documented-rule violation: a rule the repo already breaks elsewhere is not precedent that shields the same break in the diff — Apply still wins.

   Keep conformance verdicts outside Apply/Drop/Ask. Never fix a rejected criterion here, even one a finding would qualify for Apply: it leaves through your return, back to the implementer, who holds the plan.

4. **Apply and File.** File each **File** finding per **Discovered work** in `~/.claude/prompts/implement-steps.md`, the task filename's id as origin. Apply the **Apply** bucket: edit directly, in place. Don't commit — leave the changes in the working tree for the user to inspect. Don't rerun the review or the verifier afterwards: findings are verified once, against the tree the reviewers read.

   Then run `gate-scan.sh`, so it sees the tree after Apply. Its lines are gate weakening for the user to judge, not findings: no verifier, no Apply/Drop/Ask sort, never dropped or fixed.

5. **Record.** Write `triage.md` beside the reviewers' reports in your scratchpad's `reports/`: a header naming the branch, the commit (`git rev-parse HEAD`) and the task file, with the review's `Skipped:` line, then one line per finding — verdict (Apply/Drop/Ask/File), the verifier's verdict and evidence label, perspective, `file:line`, the finding in a sentence: `Drop — refuted (SOURCE) — code — file:line — …`. An unverified finding reads `unverified` in place of verdict and label, and the header says so when the verifier left no report. A root-cause group is one line: its primary `file:line`, member perspectives joined with `+`, the other locations at the end of the sentence. With a task file, also record the overall conformance verdict and one line per criterion, or the reason there are no criterion lines, which for a light review is `Conformance: not run — light task`. Under a `Gate:` line, record the scan's lines verbatim, or `none`. The registry keeps the file after the fork closes; only its path goes in your return.

6. **Return.** With a task file, open with `Conformance: accepted`, `Conformance: rejected` or `Conformance: indeterminate` according to the verdict. List each rejected criterion as `<n> — <criterion> — <where the trace breaks> — <what would close it>`, then each indeterminate one as `<n> — <criterion> — <why reading can't decide it>`. For a task file with no acceptance criteria, use the single line `Conformance: indeterminate — no acceptance criteria`. If collection gave up on the conformance reviewer or it closed without a report, use only `Conformance: indeterminate — reviewer returned no report` for that block. After a light review, that block is the single line `Conformance: not run — light task`. With no task file, start at the Ask list.

   Before listing any **Ask**, decide whose call it is. Anything you can settle by reading further is yours. Most of the bucket fails this, and a review that returns no questions is a good review. Return the remaining **Ask** bucket as a numbered list, each item `file:line — one-line description — proposed fix — strongest case against`. If the against-case is plainly stronger, the item was a **Drop** — resolve it there rather than returning it. Then a `Gate:` line with the scan's lines verbatim below it, omitted when the scan printed nothing. Then one line for how many findings you applied, filed and dropped, and how many of the dropped were refuted, ending in `Skipped: <names>` or `Skipped: none` for the optional reviewers (a light review skipped all four), followed by the `Filed:` and `Not filed:` lines, or `Filed: none` when there are neither. Last, `Triage: <path of triage.md>`. Nothing else: no walk through the diff, no recap of the review.
