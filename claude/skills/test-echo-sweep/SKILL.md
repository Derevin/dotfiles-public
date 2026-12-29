---
name: test-echo-sweep
description: Read a rotating slice of a project's test files and file one task to drop or replace the tests that only echo the source
disable-model-invocation: true
argument-hint: "<project>"
---

Review the main checkout without editing it. Read and judge everything yourself,
without subagents. If context refresh fails, or the context directory or the
`.testsweep` marker is missing, file nothing, leave the ledger untouched and end
with `Sweep failed: <why>`.

1. **Resolve.** Require the project argument. Resolve its checkout as in
   `/qa-context` step 1 (read its skill). Run `context-sync.sh` and read
   `~/repos/context/<project>/`. Require a clean checkout on its default branch.
   Run code searches from there. Require `.testsweep` tracked at the repo root
   (`git ls-files --error-unmatch .testsweep`). Note the commit hash.

2. **Files.** Use `git ls-files` to find tracked files that hold tests, source
   files with tests written inside them included. Exclude vendored and generated
   files, and everything under a directory that holds a tracked `.nosweep`. Name
   each file by its repo-relative path and use that name verbatim in the ledger
   and the task. A file's size is its line count (`wc -l`), the whole file's even
   when only part of it is tests. With no test files, skip to step 5.

   **Slice**: a file's last date is that of the latest `test-echo` line in
   `SWEEPS.md` whose `files:` list names its path. Rank never-read files first,
   by path. Then the least recently read, ties by path. Take whole files in that
   order while the slice stays within about 3000 lines. Always take the first,
   however long. Stop at the first that doesn't fit.

3. **Judge.** Read every file of the slice whole, and the source a test exercises
   as far as needed to see where its expected value comes from. Judge test by
   test: a test function, one assertion case or one table row.

   An **echo test** has an expected value copied from the source or computed by
   the same logic, with no independent reason for it to be that value. It fails
   only when someone changes that source on purpose: a constant is 45 and the
   test says 45. A test that searches the project's own prose (docs, prompts,
   instructions) is an echo test too, unless a script parses that text or
   another prompt is handed it.

   These look like echo tests and are not:

   - one value that must agree across files, or a reference that must resolve
   - text or a token that a script parses, or that one prompt hands to another
   - a wire format, an on-disk key, or a value a protocol or spec sets
   - a named past bug
   - a layering rule, such as which module may use which

   Each finding holds:

   - the test by `file:line`, with its name or, where it has none, its assertion
     quoted verbatim: step 4 matches on that, not on the line number
   - the source line it echoes, by `file:line`
   - a verdict: `drop`, or `replace` naming the effect a real test would observe.
     Use `replace` only when the behaviour behind the echoed value has no other
     test and can be run.

   When in doubt, no finding. List a file whose every test is a finding as
   `drop the file`, still naming or quoting each test.

4. **File.** Read titles and bodies in every status directory under
   `${TASKS_ROOT:-$HOME/repos/tasks}/<project>` (`todo/`, `planning/`, `planned/`,
   `active/`, `stale/`, `done/` and `canceled/`). A finding is covered when a task
   of any status, a `Rebuild tests` one included, lists the same test of the same
   file as an echo test, by name or quoted assertion, however far its line has
   shifted. A test in the same file that no task names or quotes is not covered.
   A section headed `while active` covers its findings only while its task is
   open: whoever was working on the task may never have seen it. With no finding
   left, go to step 5.

   A project has at most one open `Drop echo tests` task. It is the one in
   `todo/`, `planning/`, `planned/`, `active/` or `stale/` that has that title, or
   whose ID a `test-echo` line in `SWEEPS.md` names after `filed:`, since a task
   can be retitled. Compare IDs by number: the priority letter can change. If
   several are open, take the highest number.

   - **None open**: file one with
     `taskania create --project <project> --body-file - "Drop echo tests"` and
     record the ID Taskania returns.
   - **One open**: add to it and create nothing. Look up its path again right
     before editing, since a claim moves the file. Append a section headed
     `## Added by the sweep YYYY-MM-DD`, or
     `## Added by the sweep YYYY-MM-DD while active` if the task is in `active/`.
     Leave the text above it alone. Publish with
     `taskania commit "Sweep: <task slug>"`. If that fails, a section committed
     locally counts; remove an uncommitted one.

   If filing fails, end with `Sweep failed: <why>` and write no ledger line.

   The body or section holds the commit hash read, then one line for whoever does
   the work: "Dropping an echo test needs no proof that something else catches
   what it caught. See each replacement test fail once against a broken source."
   Then comes, for each file with findings, a heading with its path and size in
   lines, and its findings under it.

5. **Record.** Append a line to the project's `SWEEPS.md` using the local date.
   Use `- YYYY-MM-DD test-echo — files: <path> (<n> lines), … — filed: <ID or none>`.
   Name every file of the slice with its size, even when nothing was filed: the
   rotation reads this list. Leave out a source file read only to judge a test.
   Use `files: none` if the project has no test files. `filed:` names the task
   this run created or added to. Publish with
   `context-commit.sh --project <project> "<project>: sweep — test-echo"`.
   If publication fails, a line committed locally counts. Check the committed
   file before removing an uncommitted line you appended. If committing fails,
   end with `Sweep failed: <why>` and leave no uncommitted sweep line.
