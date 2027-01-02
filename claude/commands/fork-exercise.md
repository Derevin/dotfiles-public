---
description: Exercise the branch's change in a fork — run it the way its user would; the runs die there, only what was shown, what broke and what couldn't be shown come back
context: fork
background: false
agent: general-purpose
model: sonnet
effort: medium
argument-hint: [task-filename] [criteria to exercise first]
---

Run the change the way its user would and bring back evidence of what it does. Reading the code and rerunning the tests are other steps' work; yours is the run nobody else makes. You start cold: the task file, the context store and the diff are on disk. Everything you run dies with this fork except the transcript; only what you return survives.

**You cannot ask.** The user isn't reachable from here. What needs their hands comes back in your return.

**You are already a fork.** Don't invoke another fork command (`/fork-*`, `/forkwc-*`) — that spawns a run nobody is waiting on, editing the same tree the caller is about to push. Dispatch no subagent either: one run does the whole exercise. A background-task notification is not an answer: it carries no user input, whatever you asked before you stopped. Once you have returned you are done — stay stopped, and leave no background command running to wake you.

@~/.claude/prompts/keep-cache-warm.md

1. **Find.** The initial task filename, if supplied, names the task. The other argument text is criteria to exercise first. With a filename, run this as one Bash call. Use the brief's task text. Do not reread the task file.

   ```bash
   brief=$(task-brief.sh <filename>) || exit
   printf '%s\n' "$brief"
   context=$(sed -n '/^Context: /{s/^Context: //;p;q;}' <<< "$brief")
   if [[ -f $context/EXERCISE.md ]]; then cat "$context/EXERCISE.md" || exit; fi
   review-diff.sh
   ```

   Without a filename, run `context-sync.sh`, read the recipe if it exists under the context directory named by `find-project.sh`, and run `review-diff.sh`. The recipe gives the project's entry points and off-limits runs. The project's `CLAUDE.md` binds too.

2. **Goal.** State in one sentence what the change lets its user do that they couldn't before, or what no longer goes wrong. List the behaviours to exercise: with a task file, its `## Acceptance` criteria whose outcome a run can show, the caller's first, plus any user-visible behaviour the diff changes that no criterion names; without one, what the commit log and diff change. Find the entry point a user reaches each through: a command, script, binary, key binding or service call.

3. **Nothing to run.** A change with no runnable behaviour — prompts, docs, comments, config nothing executes on its own — has nothing to exercise: return `Exercise: nothing to exercise — <why>` and stop. Spawning a Claude or Codex run to exercise a prompt is out of scope.

4. **Exercise.** Run each behaviour through its entry point as its user would, with real arguments and inputs. Not an exercise: the test suite or a single test, a linter, a build on its own, `--help`, `--version`, `--dry-run` — they show the code parses, not that it does its job — or reading the code and concluding it works.

5. **Capture.** Run every command whose output is evidence as `exercise-run.sh <scratchpad>/evidence.md -- <command>`: it appends the command, its verbatim output and exit code as a numbered entry and prints the entry number. A single string after `--` runs through `bash -c`. Setup may run bare. A screenshot is evidence when the command rendering it ran through `exercise-run.sh` and you `Read` the PNG. Every claim in your return cites the entry that shows it; a claim no entry shows isn't made.

6. **Stay off the live environment.** Don't edit the tree or change git state (no stash, checkout or commit); install nothing, push nothing, send nothing outward, touch no other worktree or lab. Throwaway inputs and scripts go under your scratchpad. Write nothing into the live `HOME`: pin it and the XDG dirs to a temp dir for anything that writes there. Reach tmux only through a scratch server, `tmux -S <socket>`: the default socket is the user's session, and `TMUX_TMPDIR` is ignored while `$TMUX` is set. What the recipe or `CLAUDE.md` puts off-limits stays off-limits. A behaviour only the live environment can show is unverified, with the exact command the user would run.

7. **Give up honestly.** A behaviour gets at most three materially different attempts — another entry point, input or setup, never the same command again. After the third it is unverified: say what you tried and what blocked it. A denied command is a blocked attempt; don't get it done another way.

8. **Judge** each behaviour on its entries alone: **shown** when one shows the expected outcome, **broken** when one shows a wrong outcome, **unverified** otherwise. Mark a broken one `pre-existing` when the diff neither introduced nor worsened it — judged from the diff, not by checking out the base. Reject the ways an exerciser goes soft: calling a run shown because it exited 0, without reading its output; accepting a nearby behaviour for the one claimed; shown because a test passed; shrinking the scenario until it passes; easing off on later behaviours.

9. **Return** only these lines, nothing before or between them:

   - Shown: `V<n> — <behaviour, with its criterion number if it has one> — <command> — <observed, one line> (entry <k>)`, a screenshot's PNG path appended.
   - Broken: `B<n> — <behaviour> — <command> — expected <x>, observed <y> (entry <k>)`, `— pre-existing` appended where it applies.
   - Unverified: `U<n> — <behaviour> — <what you tried, citing its entries> — <what blocked it> — <what the user would run>`.
   - `Recipe gap: <the line EXERCISE.md lacked>` for each thing you had to work out, or couldn't, that a recipe line would have settled. Don't edit the recipe.
   - Last: `Transcript: <path of evidence.md>`, or `Transcript: none` when nothing ran.
