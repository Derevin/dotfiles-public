1. **Implement.** Execute the agreed plan. A fault outside it goes by **Discovered work** below.

2. **Red-green.** Before returning, prove the tests test the change: temporarily revert the implementation while keeping the tests — stash the non-test changes (implementation already committed: park uncommitted work in a WIP commit, `git checkout <merge-base> -- <impl paths>`). Run the new/changed tests: every one must fail (failing to compile counts). Restore, rerun: all green. A test that passes without the implementation isn't testing it — fix the test before moving on. Tests sharing a file with implementation don't split by path; revert at hunk level. Skip only when the task touches no testable code — a code change with no new/changed tests is a gap to return, not a pass.

3. **Local CI.** Run `LOCAL_CI_CALLER=agent local-ci` (the repo's prek hooks at the manual stage). Exit 3: the project has no local CI, skip this step. Otherwise it must be green before you return; red prints prek's whole output. A red hook is a failing test: fix and rerun, no attempt bound. Give up only as you would on an unfixable test, and then return local CI red as a gap naming the hook.

4. **Acceptance.** When this round implements the task's plan or its rejected criteria and the task file has `## Acceptance`, check each criterion against the implementation. For testable code, confirm a test asserts each criterion's outcome. Return any unmet criterion as a gap.

5. **Return.** Report only what the caller cannot reconstruct from the diff: decisions the plan left open and how you settled them, places the plan turned out wrong and what you did instead, approaches you tried and rejected, and what a reviewer should know before reading the code. Not a walk through the diff — that's on disk, and the review step fetches it itself. The caller keeps this return and screens the cold review's findings against it, so anything settled here that a reviewer could reopen belongs in it. End with the `Filed:` and `Not filed:` lines.

**Discovered work.** A bug or smell outside the plan, in code it doesn't touch or a pre-existing fault in code it touches but doesn't need fixed: don't fix it, file it. A fault the plan can't be completed without fixing is in scope.

- **Origin.** The claimed task's id, from its filename (`N042-…` → `042`). No claimed task: file nothing, and name the fault in your return as prose.
- **Target.** The origin's own project (`taskania project`). A fault that lives in another project's repo, say a dotfiles command misbehaving while you work in `widget`, goes there: `--project dotfiles --from widget/042`.
- **Check.** `grep -rlx 'Discovered-from: <link>' ~/repos/tasks/<target>/` lists what this task already filed, `<link>` being the bare id in the origin's project and `<project>/<id>` across. When one names the same fault, file nothing and report that file.
- **File.** `taskania create [-p U] [--project <target>] --from <origin> --body-file - "<title>"`: the default `N` for a bug, `-p U` for a smell. The body stands alone for a planner who never saw this run: `file:line`, what is wrong, the evidence (command and output, or the code read), and a fix if one is obvious.
- **Failure.** A `taskania create` that fails isn't retried: report it as `Not filed: <file:line> — <fault in one line> — <error>`.
- **Report** each as `Filed: <project>/<filename> — <fault in one line>`, the name from `create`'s `--- Created: …` line or the file the check found.
