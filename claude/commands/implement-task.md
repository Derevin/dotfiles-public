---
allowed-tools: Bash(taskania *),Bash(task-brief.sh *),Bash(grep *),Bash(git *),Read(~/repos/tasks/**),Edit(~/repos/tasks/**)
description: Pick the next groomed task from planned/ and implement it
---

Pick a groomed task from `planned/` and implement it from its snapshotted plan. The task file plus the context store is your entire brief.

Codex implements by default. With `--claude` in the arguments, Claude does: pass the flag on to every `/forkwc-implement` call below.

The flags set the tier:

- `--light`: `/yolo-task` judged this a light task. Step 6 runs the light review; skip steps 7 and 9, recording no marker for either.
- Neither flag: a medium task. Skip step 7, recording no marker.
- `--full`: pass the flag on in step 6 and run every step.

1. **List.** Run `taskania list --status planned` to see groomed tasks (highest priority first). Skip when an id was given.

2. **Pick.** With a task argument, go straight to step 3. Otherwise take the first listed task, or the one the user names.

3. **Claim.** Run `task-brief.sh --claim planned <task>`. Pass `--ignore-depends` after `planned` only if the user waived the dependencies. On failure, stop and report it. Use the returned filename and task text. Do not reread the task file.

4. **Orient.** Read the referenced glossary and ADRs from the context directory in the brief. If a gap blocks implementation, surface it to the user before writing code.

5. **Implement.** Invoke `/forkwc-implement`. The fork it dispatches takes the plan, the orientation above, and any steer the user has given from this conversation, implements the plan, proves the tests red-green, and returns its rulings and what else the diff can't show. The reading and build output stay behind in the fork, so the review and handoff below run on a context that carries no implementation baggage. If it returns a question instead of an implementation (Codex: `blocked`), the plan had a gap — take it to the user, then dispatch again. If it returns local CI red (Codex: `failed`, its gaps saying why), take that to the user too instead of starting review. Keep every `Ruling:`, `Rulings: not reported`, `Fixed too:`, `Filed:`, `Not filed:` and `Filed: not reported` line a fork returns, from here through the fix rounds below, for the handoff, the rulings as one set: drop a ruling a later round overturned. Keep each gap and each claims-check line it relays too, until a later round, review or exercise closes it.

6. **Deep review.** Invoke `/fork-review` with just the task filename, and `--full` if you carry it. With `--light`, invoke `/fork-review-light` with the filename instead. Either way, reviewing the diff on its own terms is what makes it an independent check. It reviews the diff cold and returns conformance gaps and the judgment calls that survived Apply/Drop/Ask.

   A return without a closing `Triage:` line is `Deep review: no report`. With or without `Triage:`, keep any `Filed:` and `Not filed:` lines with those from step 5. For a no-report return, record the marker and keep any count line that arrived for the handoff's fixed count. Drop the rest, including its `Conformance:` line and criterion items, Ask list and `Gate:` block. In any no-report return, step 7's included, also drop a last line truncated before it names what it reports: the task filename, the fault or the applied number. Do not rerun it. If the first review has no report, skip the conformance fix round and step 7 without recording a `Lessons learned:` line. Continue with local CI and the exercise without indeterminate criterion lines. For each complete return, keep its `Triage:` line for step 7. If it has none of `Filed:`, `Not filed:` or `Filed: none`, keep `Filed: not reported`. A complete return without a `Conformance:` line is `Conformance: indeterminate — not reported`.

   If the return opens with `Conformance: rejected`, invoke `/forkwc-implement` once with the rejected criteria as the fix round's input. Handle a question or local CI red in its return as in step 5. Then recheck those criteria alone; no other reviewer runs again. Write the diff to a file in your scratchpad (`review-diff.sh > <scratchpad>/recheck.diff`), spawn one `conformance-reviewer` with that path, the task file path, the rejected criteria's numbers as the ones to recheck, and `<scratchpad>/recheck.md` as its report path, then read that report. Its verdicts replace the first review's for those criteria: drop an accepted one, carry a rejected or indeterminate one to the handoff, not a second lap. If it leaves no report, carry the rejected items marked unverified. The final `Conformance:` verdict is `rejected` if any item is still rejected or unverified, otherwise `indeterminate` if any item is indeterminate, otherwise `accepted`. The review's Ask list, `Triage:` line and fixed count stand. An indeterminate verdict goes straight to the remaining steps.

   `Conformance: not run — light task` is no verdict: it starts no fix round and stays out of the handoff. When a light review's return carries a verdict instead, the review found the task too big for a light run: drop `--light` from here on, so step 9 judges it as a medium task.

   The verdict is for the tree the reviewers read. Edits by that review fork or by steps 7 and 8 change no plan item, so they don't reopen it.

7. **Lessons learned.** Only with `--full`. When complete review returns count at least one applied finding in total, invoke `/fork-lessons-learned` with the task filename, then each kept `Triage:` line on its own line. Otherwise skip this step without recording a `Lessons learned:` line. Only the reviews' applied findings feed it, never a conformance fix round. It returns `C` lines, `Not written:` lines, and `Filed:` and `Not filed:` lines or `Filed: none`, ending in `Lessons learned: <k> considered, <m> passed the gate`. The single line `Lessons learned: nothing to learn` is also a complete return. With neither ending, record `Lessons learned: no report`, keep any `C` and `Not written:` lines that did arrive, and go on without rerunning it. Either way keep its `Filed:` and `Not filed:` lines with those from steps 5 and 6. If a return ending in the count line has none of `Filed:`, `Not filed:` or `Filed: none`, keep `Filed: not reported`. This step runs before local CI so that run covers any check it wrote.

8. **Local CI.** After review, run `LOCAL_CI_CALLER=post-review local-ci` with Bash's `run_in_background: true` and wait for its completion notification. Slow local CI can exceed the foreground timeout. Exit 3 means the project has no local CI, so skip this step. Green prints one line. On red, invoke `/forkwc-implement` with the failed hooks' excerpts and log path from `local-ci` as the plan (a fix that changes no behaviour owes no new test), then rerun in the background. Never fix inline. If still red after two rounds, hand off anyway.

9. **Exercise.** A medium task is exercised only when tests can't show its result. Judge from the task file, the implementer's return and `git diff --stat`; in doubt, exercise it. Either line is enough:

   - The change affects what is drawn on screen, or how keys or the mouse behave.
   - It depends on how a real outside program behaves, such as tmux, ssh or Claude Code.

   Otherwise record `Exercise: skipped — <why>` and go to step 10. A full task is always exercised.

   Invoke `/fork-exercise` with the task filename, then the criterion lines still indeterminate after step 6, if any. Run it whatever local CI and conformance ended as. It returns `V` (shown), `B` (broken) and `U` (unverified) lines, any `Recipe gap:` lines and a `Transcript:` line, or the single line `Exercise: nothing to exercise — …`. Any other return — the fork died, came back empty, or gave no `Transcript:` line — is `Exercise: no report`; don't rerun it.

   On a `B` line not marked `pre-existing`, invoke `/forkwc-implement` once with the `B` lines and the transcript path as the fix round's input, each bug to get a permanent test proved red-green. Handle a question or local CI red in its return as in step 5. Then invoke `/fork-exercise` again in full, same arguments. `B` lines in its return go to handoff, not a second lap. If that second exercise is `Exercise: no report`, the first exercise stands as the final one: count no bug fixed and carry its `B` lines marked unverified. The fix round's own local CI is its only check: no `/fork-review`, no post-review local CI.

   File each `B` line of the final exercise marked `pre-existing` that clears the **Bar**, from this session, per **Discovered work** in `~/.claude/prompts/implement-steps.md` with no `TASKS_ROOT` override: the body carries the `B` line's command, expected and observed output, and the `Transcript:` path. One below the bar stays in the transcript and the handoff's `broken` count. The exercise fork files nothing: it may not write outward, and its `TASKS_ROOT` may point at a throwaway repo.

10. **Hand off.** Gather everything first, then show only the six blocks below. What you gathered and don't show stays in this session.

   **Gather:**

   - Filter the review's judgment calls. It came in cold, so drop what this conversation already settled — you hold the steers it never saw — and drop what you can now answer yourself. Often nothing survives; that's a clean handoff, not a thin one.
   - Commit the task's work per project conventions. If HEAD is detached and the repo root has an executable `./merge-to-main.sh`, first run `git switch -c <slug>` with the task's slug. Else commit where HEAD stands.
   - In a repo whose root has an executable `./merge-to-main.sh`, rebase the committed branch, so that `/to-main` is less likely to hit a conflict. Run `git fetch origin`, then rebase onto local `main` or `origin/main`, whichever is ahead (`master` where that is the default). If the fetch fails, use local `main` and add a **Trouble** line. Resolve conflicts here, rebuilding a conflicted tracked binary from the merged source. If one needs the user's decision, `git rebase --abort` and carry it to **Needs you**. After resolving conflicts that weren't purely mechanical, run `LOCAL_CI_CALLER=agent local-ci` in the background as in step 8, or on exit 3 the tests covering the conflicted files. On red, don't start a fix round: it goes to **Trouble**. A clean rebase needs no run.
   - Run `handoff-gather.sh <task file path>` once the work is committed and rebased. Use its branch, merge-script status, commits and task and exercise pointers below. Keep its `Gate:` section from the final tree, dropping lines the plan or user explicitly requested. Keep any gather errors for **Trouble**.
   - Add or update `## What's left` in the task file when the branch leaves work the task names unlanded. Remove that section when no such work remains. Publish either edit with `taskania commit "Update: <slug>"`.
   - Pipe the final exercise's `Recipe gap:` text, one per line without the prefix, to `recipe-gaps.sh`. With no gaps, skip the call. Keep its count on success and turn any failure into the recipe **Needs you** item.

   **Show** these blocks in this order and nothing else. Only the last three carry a heading. Omit an empty block, except **Needs you**.

   1. **Pointer lines**, one line per kind, for each kind that has items, for the user to veto:
      - `Light task: <why>` — only while you still carry `--light`: what made `/yolo-task` judge it light.
      - `Docs written: <name>; …` — only under `/yolo-task`, which says what goes on it.
      - `Recipe gaps added: <n>` — the bullets published above.
      - `Fixed too: <file:line> — <fault>; …` — each `Fixed too:` line kept since step 5: small faults outside the plan, fixed in this diff.
      - `Filed: <project>/<filename>; …` — each `Filed:` line kept since step 5 and each task filed in step 9, once per filename, without its fault.
      - `Lessons saved: <where>; …` — the target of each `C` line step 7 returned: its `file:line`, or its doc's term or ADR file.

   2. **Count lines**:
      - `Deep review: <n> items fixed. Skipped: <names>.` — the optional reviewers the review left out, without the `Skipped:` part when it returned `Skipped: none`, and with `Skipped: not reported` when it returned neither. The line is omitted when no review return carried a count.
      - `Exercise: <n> bug fixed.` — only when the exercise's fix round ran and the second exercise reported: the `B` lines of the first exercise absent from the second.
      - `Exercise: <v> shown, <b> broken, <u> unverified — <path>` — the final exercise's `V`, `B` and `U` lines counted, zeros included so a missing kind isn't read as none, with the path from its `Transcript:` line. The `V` lines themselves stay out. A return of `Exercise: nothing to exercise — …` shows verbatim instead. So does a recorded `Exercise: skipped — …`. With no exercise that reported or was skipped, omit the line.
      - `Rulings: <n>, <m> shown` — only when a round returned a ruling: all kept rulings, then those shown under **Decided for you**.

   3. **Trouble**, only when there is any:
      - A final verdict that is rejected or indeterminate: the `Conformance:` line and the criterion items kept in step 6, rejected first, then indeterminate. Drop an indeterminate item a `V` line shows, matched by criterion number, and leave the rest for the user to check by hand. Drop an indeterminate verdict's `Conformance:` line when no item remains, except `Conformance: indeterminate — not reported`, `Conformance: indeterminate — reviewer returned no report`, and `Conformance: indeterminate — no acceptance criteria`, which stay whatever the exercise showed. A rejected item stays whatever the exercise showed.
      - Local CI or the post-rebase tests still red: one line naming the red hook or test. Green adds nothing — no pass lines, test counts or snapshot output.
      - Commit failed: one line naming the red commit hook or other Git error. Leave the work uncommitted.
      - Each `Not written:` line step 7 returned, verbatim: one can carry a failed publish or an unreadable triage file. Likewise a `C` line cut off before its target, which `Lessons saved:` can't name.
      - Gather errors, with the section that failed.
      - Each gap and claims-check line kept since step 5, one line each.
      - Each mark kept or recorded since step 5: `Deep review: no report`, `Exercise: no report`, `Lessons learned: no report`, `Rulings: not reported`, `Filed: not reported`. When only the second exercise has no report, append `(second run)`: the first run's result stands.

   4. **Summary**: at most four bullets of one line each. The first recaps in one sentence the need or fault the task set out to address, not the change, for a reader who has forgotten the task. The rest say how it was solved and how it behaves now: the net of everything since you began implementing, with the review's fixes folded into that single picture.

   5. **Decided for you**: at most three of the kept rulings, as `R<n> <decision> — <why> — <cost if wrong>`, costliest if wrong first by your judgment, numbered from `R1`. Show a ruling only when it changes what the user can observe or departs from the plan, and undoing it takes more than a mechanical edit. That bar is high: fewer than three, or none, is normal. `/yolo-task` puts its `S<n>` lines above them. The labels run apart from the numbers below, so `3` and `R3` each name one thing.

   6. **Needs you**, always last and always under this exact name, since this is where the user enters the loop: one numbered list, so the user can refer to an item by number.
      - What survived the filter: `<file:line> — <one-line description> — <proposed fix> — <strongest case against>`.
      - Every `U` line, every `B` line not marked `pre-existing` left after the fix round, every `pre-existing` one whose filing failed, with the error, and every `Not filed:` line kept since step 5: `<entry point or file:line> — <what's unverified or broken> — <what the user would run, or the fix> — <strongest case against>`.
      - Every `gate-scan.sh` line kept above: `<file:line> — <kind>: <text> — revert it and fix the code — <strongest case against>`.
      - A rebase aborted for a decision: `<file:line> — <how main and the branch disagree> — <proposed resolution> — <strongest case against>`.
      - Recipe gaps that weren't added: `<the gap lines> — add a recipe for this project — <strongest case against>`, or after a failed publish `<the gap lines> — <error> — <the fix> — <strongest case against>`.

      With no item, the single line `Needs you: nothing` replaces the heading and the list.

   Rules for the whole message:

   - Nothing follows **Needs you**, including a closing question.
   - The message as a whole has no word limit: never cut Trouble or **Needs you** to save space.
   - Say nothing about the handoff's age or whether `main` has moved.
   - When the user asks for something you kept back — the `V` lines, the other rulings, the full `C` or `Filed:` lines, the recipe gaps, what a doc says — show the kept lines verbatim. That isn't feedback: no fix round.
   - Leave the task in `active/` without announcing it. The user can give feedback in step 11, land with `/to-main`, or complete the task after a PR merge. Keep `/complete-task` out of the handoff.

11. **Revise.** Follow @~/.claude/prompts/revise-step.md
