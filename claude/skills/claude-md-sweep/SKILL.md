---
name: claude-md-sweep
description: Read a project's always-loaded CLAUDE.md files and file one task to prune or relocate rules that don't earn their place
disable-model-invocation: true
argument-hint: "<project>"
---

Review the main checkout without editing it. Read and judge everything yourself,
without subagents. If context refresh fails, or the context directory or the
`.claudesweep` marker is missing, file nothing, leave the ledger untouched and
end with `Sweep failed: <why>`.

1. **Resolve.** Require the project argument. Resolve its checkout as in
   `/qa-context` step 1 (read its skill). Run `context-sync.sh` and read
   `~/repos/context/<project>/`. Require a clean checkout on its default branch.
   Run code searches from there. Require `.claudesweep` tracked at the repo root
   (`git ls-files --error-unmatch .claudesweep`); its content doesn't matter. Note
   the commit hash.

2. **Files.** Use `git ls-files` to find every tracked file named `CLAUDE.md`, at
   the root or nested. Add every tracked file one of them imports with
   `@<path>` outside code spans and code blocks. Resolve the path relative to the
   importing file and follow imports inside imported files. Skip an import that
   is untracked or outside the repo. Exclude everything under a directory that
   holds a tracked `.nosweep`. Name each file by its repo-relative path and use
   that name verbatim in the ledger and the task. A file's size is its line
   count (`wc -l`). With no file, skip to step 5.

3. **Judge.** Read every file whole, rule by rule: a bullet, a paragraph or a
   table row is one rule. Read only the project's own tracked files. The user's
   global `~/.claude/CLAUDE.md` is judged and compared against only in the
   project that tracks it, where the link resolves to one of the files from
   step 2. Elsewhere a rule that repeats it is no finding: collaborators on a
   shared `CLAUDE.md` don't have the global one.

   A rule is a finding when one of these holds, checked against the tree and not
   assumed:

   - **outdated**: it names a path, command, script, flag or tool the tree no
     longer has, or states behaviour the code contradicts. Propose deleting or
     correcting it.
   - **duplicate**: another file from step 2 that is loaded whenever this one is
     says the same thing. Keep the copy in the file loaded more widely: the
     global file over a project root, a root over a nested file, an importing
     file over its import. Propose deleting the other. The finding belongs to
     the file that loses its copy, with the kept copy's `file:line` as evidence.
     Files in sibling directories don't load together, so a rule both need is
     no duplicate.
   - **enforced**: a test, lint rule, hook or permission rule already holds it, so
     the line is never what stops the mistake. Propose deleting it and name the
     check.
   - **narrow**: it matters only for work on one directory, one tool or one kind
     of task, and the file is loaded for more than that. First find every place
     it applies: `git grep` the tracked tree with no pathspec, so every language
     and subtree counts, for what the rule is about (the command, call, file or
     pattern it names). A place is a file where that work is done, not a line
     that only states, quotes or points at the rule. Skip places under a
     directory that holds a tracked `.nosweep`. If the search finds no place, or
     the places share no one directory, tool or kind of task, the rule stays.
     Propose moving it to the nested `CLAUDE.md` for that directory, to an
     on-demand doc the file points at with a one-line "read before" pointer
     (extend an existing doc and pointer where one fits), or to a skill when it
     is a procedure. Work in every place needs a route to the destination: the
     destination is loaded there, or a file that work already loads or is sent to
     has a "read before" pointer to it that names that work. For a place with no
     route, the finding also proposes a pointer in a file that work already loads
     or is sent to. If no such file exists, the rule stays. Then, once every
     finding of the run has its proposal, read each moved rule as someone with
     only its destination open. Where it uses a term, table or command explained
     only in text that is not loaded there, because that text stays behind or
     moves elsewhere, the finding also proposes a one-line link at the
     destination to where that text ends up. Text in a file loaded wherever the
     destination is read needs no link, and neither does text another finding
     proposes deleting.
   - **vague**: it names no action a reader could take or check. The evidence is
     what a reader still can't tell after reading it. Propose deleting it, or
     sharpening it with the sharper wording written out.

   A rule that fits no class stays. When in doubt, no finding.

   For each finding, find the commit that first added the rule: the first hit of
   `git log --reverse -S '<distinctive phrase>' --format='%h %s'`, with a phrase
   from one line of the rule. Give no pathspec: a path-limited search stops at
   the commit that moved the file. Check that the hit's diff adds the rule to
   this file, or to the path it was moved from; otherwise take the next hit that
   does. Keep that commit with the finding. A rule that looks arbitrary often
   records a past lesson, and the planner needs the why to decide.

4. **File.** Read titles and bodies in every status directory under
   `${TASKS_ROOT:-$HOME/repos/tasks}/<project>` (`todo/`, `planning/`, `planned/`,
   `active/`, `stale/`, `done/` and `canceled/`). A task covers a finding if it
   quotes the same rule from the same file, whatever its status and however far
   the rule's line number has shifted. A rule edited since is the same rule while
   its claim is the same. Treat doubtful matches as covered. Two exceptions:

   - An **outdated** finding is covered only if the task reports the same missing
     path or contradiction: a rule kept on purpose can still go stale later.
   - A section headed `while active` covers its findings only while its task is
     open: whoever was working on the task may never have seen it.

   With no finding left, go to step 5. Otherwise all of them go into one task: a
   project has at most one open task from this sweep. It is the one in `todo/`,
   `planning/`, `planned/`, `active/` or `stale/` that is titled
   `Prune CLAUDE.md` or whose ID a `claude-md` line in `SWEEPS.md` names after
   `filed:`. Compare IDs by number, since the priority letter can change. If
   several are open, take the highest number.

   - **None open**: file one with
     `taskania create --project <project> --body-file - "Prune CLAUDE.md"`
     and record the ID Taskania returns.
   - **One open**: add to it and create nothing. Look up its path again right
     before editing, since a claim moves the file. Append a section headed
     `## Added by the sweep YYYY-MM-DD`, or
     `## Added by the sweep YYYY-MM-DD while active` if the task is in `active/`.
     Leave the text above it alone. Publish with
     `taskania commit "Sweep: <task slug>"`. If that fails, a section committed
     locally counts; remove an uncommitted one.

   The body or section holds the commit hash read, then for each file with
   findings a heading with its path and size in lines, and under it per finding:
   the rule quoted verbatim with its line number, its class, the evidence, the
   origin commit, and the proposal with its destination. The evidence is the
   missing path, the contradicting code's or the kept copy's `file:line`, the
   check that enforces the rule, or what a vague one leaves open. For a narrow
   rule it is the directory, tool or kind of task the rule is confined to, every
   place by the `file:line` of its first hit, each place's route to the
   destination, existing or proposed, and each link the moved rule needs: what it
   leans on, by `file:line`, and where that text ends up. Where that text belongs
   to a finding dropped as covered, the link names where it is now, and is added
   if step 3 proposed none and the destination doesn't load that place; where a
   remaining finding proposes deleting it, the evidence names it instead.

5. **Record.** Append a line to the project's `SWEEPS.md` using the local date.
   Use `- YYYY-MM-DD claude-md — files: <path> (<n> lines), … — filed: <ID or none>`.
   Name every file read with its size, even when nothing was filed. Use
   `files: none` if the project has none. `filed:` names the task whether this run
   created or added to it, and is `none` if it did neither. Publish with
   `context-commit.sh --project <project> "<project>: sweep — claude-md"`.
   If publication fails, a line committed locally counts. Check the committed
   file before removing an uncommitted line you appended. If filing or committing
   fails, end with `Sweep failed: <why>` and leave no uncommitted sweep line.
