---
name: implicit-state-sweep
description: Find and verify implicit state defects and keep the project's open task current.
disable-model-invocation: true
argument-hint: "<project>"
---

Review the main checkout without editing it. Write reports outside the checkout.
If context refresh fails, the context directory or `.statesweep` marker is
missing, or the finder or verifier leaves no usable report, file nothing,
leave the ledger untouched and end with `Sweep failed: <why>`.

1. **Resolve.** Require the project argument. Resolve its checkout as in
   `/qa-context` step 1 (read its skill). Run `context-sync.sh` and read
   `~/repos/context/<project>/`. Require a clean checkout on its default branch.
   Run code searches from the repo root. Require `.statesweep` tracked there
   (`git ls-files --error-unmatch .statesweep`). The file's presence is consent.
   Note the commit hash.

2. **Find.** Make a temporary report directory outside the checkout. Save the
   tracked file list from `git ls-files` there. Stop with `Sweep failed: <why>` if
   the listing fails. List excluded paths as directories or globs. Exclude
   vendored code identified by project instructions, docs,
   licenses or upstream notes. Exclude generated files such as lock files, build
   output and files a tracked script writes. Exclude everything under a directory
   that holds a tracked `.nosweep`. Keep doubtful paths in scope.

   Dispatch one **implicit-state-finder** over the whole project with the
   tracked file list, exclusion list and a report path. Collect with
   `fork-collect.sh <report-dir> <agent-id>:<file>` as in `/quality-sweep` step 3.
   Stop if collection fails. A usable report gives findings with `file:line`
   for each, or explicitly says it found none. Reject an empty or cut-off report.
   With no findings, skip to step 5 with zero new and zero covered.

3. **Verify.** Send the finder report and a report path to one
   **finding-verifier**. There is no diff or commit log. The cited files are the
   change under review. Require a report with a verdict for each finding. Keep the checkout untouched and
   put any repro scripts in the verifier's own scratch directory outside it.
   Collect with `fork-collect.sh`. Stop if collection fails or any verdict is missing.

   Drop refuted findings. Keep unsettled findings with what would settle them.
   When the verifier groups findings that share a root cause, use the group's
   primary location under **Where** and list each member's location and path.
   The group is one finding for IDs and counts.

4. **File.** Run `taskania next-id --project <project>` to pull the tasks repo.
   Ignore its output. It exits 0 even when the pull failed, so then run
   `(cd "${TASKS_ROOT:-$HOME/repos/tasks}" && git fetch && git merge-base --is-ancestor '@{upstream}' HEAD)`.
   If either fails, stop with `Sweep failed: <why>` before filing.
   Read titles and bodies in `todo/`, `planning/`, `planned/`, `active/`, `stale/`,
   `done/` and `canceled/` under `${TASKS_ROOT:-$HOME/repos/tasks}/<project>`.
   Match by the same file or symbol and the same defect. Ignore shifted line
   numbers. Treat doubtful matches as covered.

   - **Open or canceled** tasks cover matches.
   - **Done** tasks cover matches except findings recorded as fixed and findings
     with no verdict in a `while active` section. Read verdicts in the Resolution,
     including grouped verdicts under headings such as `Fixed`. Name the earlier
     task in the entry for a returned defect.
   - One covering task is enough. An open or canceled match still covers a
     defect a done task records as fixed. A finding is also covered if the
     glossary or an ADR records the behaviour as intended.

   With no uncovered findings, go to step 5. Find the open task for this kind in
   `todo/`, `planning/`, `planned/`, `active/` or `stale/`. It is titled
   "Judge and fix implicit state findings", or its ID appears after `filed:` on an
   `implicit-state` line in `SWEEPS.md`. Compare IDs by number. If several tasks
   match, take the highest number.

   - **None open.** Use
     `taskania create --project <project> --body-file - "Judge and fix implicit state findings"`
     and record the ID Taskania returns.
   - **One open.** Look up its path again right before editing. Append
     `## Added by the sweep YYYY-MM-DD`, or
     `## Added by the sweep YYYY-MM-DD while active` in `active/`. Leave the text
     above intact. Publish with `taskania commit "Sweep: <task slug>"`. If that
     fails, a section committed locally counts. Remove an uncommitted section.
     Record the open task's ID.

   Both the new body and an added section open with the commit hash. In a new
   task, tell the reader to reproduce each defect before fixing it, with a failing
   test that walks its Path where the area has tests. Ask them to judge whether
   each is worth fixing and give one verdict per ID in the Resolution,
   `- <id>: fixed` or `- <id>: not worth it: <reason>`.

   Give each finding a heading `### F<n> — <one-line title>` with **Where**
   (`file:line`), **State** (the state variables), **Problem**, **Path** (how the
   problem is reached) and **Evidence** (the verifier's label and lines). Include
   what would settle an unsettled finding. Start at `F1` in a new task. In an added
   section, continue after the task's highest ID.

   If filing fails, end with `Sweep failed: <why>` before adding a ledger line.

5. **Record.** Append a line to the project's `SWEEPS.md` using the local date.
   Use `- YYYY-MM-DD implicit-state — findings: <n> new, <n> covered — filed: <ID or none>`.
   `new` counts findings filed this run. `covered` counts confirmed or unsettled
   findings already covered by a task or record. Use `filed: none` if no task was
   created or added to. Publish with
   `context-commit.sh --project <project> "<project>: sweep — implicit-state"`.
   If publication fails, a line committed locally counts. Check the committed
   file before removing an uncommitted line you appended. If committing fails,
   end with `Sweep failed: <why>` and leave no uncommitted sweep line.
