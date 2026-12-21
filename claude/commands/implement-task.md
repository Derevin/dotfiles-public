---
allowed-tools: Bash(taskania *),Bash(grep *),Read(~/repos/tasks/**)
description: Pick the next groomed task from planned/ and implement it
---

Pick a groomed task from `planned/` and implement it from its snapshotted plan. The task file plus the context store is your entire brief.

Codex implements by default. With `--claude` in the arguments, Claude does: pass the flag on to every `/forkwc-implement` call below.

1. **List.** Run `taskania list --status planned` to see groomed tasks (highest priority first). Skip when an id was given.

2. **Pick.** An id in the arguments (`039`, `039-some-slug`, or the filename `N039-some-slug`) names the task: resolve it to the filename in `planned/` and go straight to step 3. Otherwise take the first one, or the one the user names.

3. **Claim.** Run `taskania claim <filename>` — syncs, moves planned/ → active/, commits, outputs task content.

4. **Orient.** Read the task file — the recorded plan and status sections are your brief. Read the referenced GLOSSARY.md / ADRs. If the brief has a genuine gap that blocks implementation, surface it to the user before writing code rather than guessing — a well-groomed task shouldn't have one, so a gap is a signal worth raising.

5. **Implement.** Invoke `/forkwc-implement`. The fork it dispatches takes the plan, the orientation above, and any steer the user has given from this conversation, implements the plan, proves the tests red-green, and returns the decisions the diff can't show. The reading and build output stay behind in the fork, so the review and handoff below run on a context that carries no implementation baggage. If it returns a question instead of an implementation, the plan had a gap — take it to the user, then dispatch again. If it returns local CI red, take that to the user too instead of starting review. Keep every `Filed:` and `Not filed:` line a fork returns, from here through the fix rounds below, for the handoff.

6. **Deep review.** Invoke `/fork-review` with just the task filename: reviewing the diff on its own terms is what makes it an independent check. It reviews the diff cold and returns conformance gaps and the judgment calls that survived Apply/Drop/Ask.

   If the return opens with `Conformance: rejected`, invoke `/forkwc-implement` once with the rejected criteria as the fix round's input. Handle a question or local CI red in its return as in step 5. Then run `/fork-review` again in full with the task filename. Carry the second review's Ask list and conformance lines to handoff, and sum the fixed counts; if its conformance reviewer returned no report, carry the first review's rejected items too, marked unverified. A second rejection goes to handoff, not a second lap. An indeterminate verdict goes straight to the remaining steps.

   The verdict is for the tree the reviewers read. Fixes applied by that review fork or by step 7 change no plan item, so they don't reopen it.

7. **Local CI.** After review, run `LOCAL_CI_CALLER=post-review local-ci` with Bash's `run_in_background: true` and wait for its completion notification. Slow local CI can exceed the foreground timeout. Exit 3 means the project has no local CI, so skip this step. Green prints one line. On red, invoke `/forkwc-implement` with prek's output as the plan (a fix that changes no behaviour owes no new test), then rerun in the background. Never fix inline. If still red after two rounds, hand off anyway.

8. **Exercise.** Invoke `/fork-exercise` with the task filename, then the final review's indeterminate criterion lines if it left any. Run it whatever local CI and conformance ended as. It returns `V` (shown), `B` (broken) and `U` (unverified) lines, any `Recipe gap:` lines and a `Transcript:` line, or the single line `Exercise: nothing to exercise — …`. Any other return — the fork died, came back empty, or gave no `Transcript:` line — is `Exercise: no report`; don't rerun it.

   On a `B` line not marked `pre-existing`, invoke `/forkwc-implement` once with the `B` lines and the transcript path as the fix round's input, each bug to get a permanent test proved red-green. Handle a question or local CI red in its return as in step 5. Then invoke `/fork-exercise` again in full, same arguments. `B` lines in its return go to handoff, not a second lap. If that second exercise is `Exercise: no report`, the first exercise stands as the final one: count no bug fixed and carry its `B` lines marked unverified. The fix round's own local CI is its only check: no `/fork-review`, no post-review local CI.

   File each `B` line of the final exercise marked `pre-existing`, from this session, per **Discovered work** in `~/.claude/prompts/implement-steps.md` with no `TASKS_ROOT` override: the body carries the `B` line's command, expected and observed output, and the `Transcript:` path. The exercise fork files nothing: it may not write outward, and its `TASKS_ROOT` may point at a throwaway repo.

9. **Hand off.** Filter the review's judgment calls before showing any. It came in cold, so drop what this conversation already settled — you hold the steers it never saw — and drop what you can now answer yourself. Often nothing survives; that's a clean handoff, not a thin one. Open with one line of counts carried up from the deep review — items fixed — e.g. `Deep review: 2 items fixed.` When the exercise's fix round ran, add the bugs it fixed — `B` lines of the first exercise absent from the second — e.g. `Exercise: 1 bug fixed.`

   Immediately after the counts, if the final verdict is rejected or indeterminate, carry the `Conformance:` line and its items, rejected first, then indeterminate. Drop an indeterminate item a `V` line shows, matched by criterion number, and leave the rest for the user to check by hand; an indeterminate verdict with no item left loses its `Conformance:` line too. A rejected item stays whatever the exercise showed. If local CI is still red, add one line naming the red hook; green adds nothing — no pass lines, test counts or snapshot output.

   Then **Verified behaviour**: the final exercise's `V` lines verbatim and its `Transcript:` line. Without `V` lines, its `Exercise: nothing to exercise — …` or `Exercise: no report` line goes there instead, or nothing when every behaviour came back `B` or `U`.

   Then whatever survived the filter, since the handoff is where the user enters the loop: a numbered list (so the user can refer to one by number), each as `file:line — one-line description — proposed fix — strongest case against`. Every `U` line, every `B` line not marked `pre-existing` left after the fix round, every `pre-existing` one whose filing failed, with the error, and every `Not filed:` line kept since step 5 joins it, filtered and numbered with the review's items, as `<entry point or file:line> — <what's unverified or broken> — <what the user would run, or the fix> — <strongest case against>`. After the list, the exercise's `Recipe gap:` lines under **Recipe gaps**, omitted when there are none; adding one to the project's `EXERCISE.md` is the user's call, then via `context-commit.sh`. Then **Filed tasks**: each `Filed:` line kept since step 5 and each filed in step 8, once per `<project>/<filename>`, as `<project>/<filename> — <fault in one line>`, omitted when there are none. Then summarize the implementation as a whole — the net of everything since you began implementing, folding the review's fixes into a single picture rather than reporting only the step that finished last. Nothing more — do NOT run `/complete-task` or suggest it, and do NOT announce that you're leaving the task in `active/` or that you're not completing it — leaving it there is the silent default; narrating the non-action is noise. What follows is the user's feedback, handled by step 10, then possibly PR creation, review cycles, and merge. Task stays in `active/` until the user explicitly says it's done (typically after the branch is merged into main/master) and runs `/complete-task` themselves.

10. **Revise.** Follow @~/.claude/prompts/revise-step.md
