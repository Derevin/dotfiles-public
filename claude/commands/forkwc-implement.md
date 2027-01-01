---
description: Implement the agreed plan in a fork — inheriting the conversation while it's small, cold from the task file and a handoff once it's big or the session runs below Opus; the reading, build output, and edit churn die there, only its rulings and what else the diff can't show come back
---

A `--claude` anywhere in the arguments is a flag; what remains is what this command takes without it (nothing, or a fix round's input). Without it, Codex implements (**Codex** below). With it, or when Codex is at or near its usage limit — before its run or partway through — a Claude fork does (**Claude** below).

A cold implementer gets a **handoff**: what this conversation settled that the task file doesn't hold — steers, decisions, approaches tried and rejected, where the relevant code is. Write `none` when the task file already holds it all. When the plan lives only in this conversation, the handoff is the plan.

**Codex.** Codex can't inherit a conversation, so it always starts cold from the task file and the handoff, written straight into its prompt. Run this as a background Bash command (`run_in_background`) from this session, with no fork around it — Codex keeps its churn in its own session store. `<project>` is from `taskania project`:

```bash
{ cat ~/.claude/prompts/codex-implement.md; echo; cat ~/.claude/prompts/implement-steps.md
  printf '\n## Task file\n\n%s\n\n## Handoff\n\n' ~/repos/tasks/<project>/active/<filename>
  cat <<'HANDOFF'
<the handoff>
HANDOFF
} | codex-run.sh -l implement -e xhigh -s bypass --max-5h 70 --schema ~/.claude/prompts/codex-implement.schema.json
```

`--max-5h 70` because a run started later in Codex's 5-hour window tends to hit the limit midway, and Claude then pays to pick up the pieces. The bypass matches a Claude session in a lab, which runs without an OS sandbox too. Its first output line is the run id: note it, and use `fork-recover.sh <id>` to check on the run while it goes — there is no time cap. You are re-invoked when it exits. Exit 0: its final message, in `~/.claude/forks/<id>/scratch/final.md`, is the fork's return, a JSON object under that schema: read it per **Codex return** below. Exit 75: Codex is at or near its usage limit and nothing ran; say so in one line and go to **Claude**. Exit 76: Codex hit its usage limit midway, leaving its work in the tree; say so in one line and go to **Claude**, which continues that work. Any other non-zero: stop and report the failure to the user with its stderr, and say that a run which died midway may have left edits in the tree. No fallback there: a Claude fork would build on those edits unseen.

A fix round, or a dispatch after the user answered a question the run returned, forks the newest closed implement session instead of starting cold — the fork holds what that session read, and the session itself stays intact. Pipe in only the new input, again in the background: `codex-run.sh --fork-latest -l implement -e xhigh -s bypass --schema ~/.claude/prompts/codex-implement.schema.json`. Exit 3 means no session to fork: run cold as above, the new input added to the handoff. Exit 75 or 76 goes to **Claude**, as above.

**Codex return.** On exit 0, run `codex-claims.sh <id>`, then act on the final message's `status`:

- `done`: relay `notes` and any `gaps`.
- `blocked`: the run returned a question — relay `questions`; the user's answer is the next round's input.
- `failed`: relay `gaps`, which name a red local CI hook if that is why. Dispatch no retry and no **Claude** fallback.

Whatever the status, relay each `rulings` entry as a `Ruling: <decision> — <why> — <cost_if_wrong>` line, or `Rulings: none` when there are none. Relay its `filed` lines, adding `Filed: none` when none of them is a `Filed:` or `Not filed:` line. Relay every claims-check line that isn't `confirmed`; if `codex-claims.sh` exits non-zero, relay `claims check failed: <its stderr>` instead. Neither changes the status.

**Claude.** An inheriting fork runs on this session's model. On Sonnet or Haiku, invoke `/fork-implement`, as in the second case below. Otherwise run `session-tokens.sh`: it prints this conversation's size in tokens.

- **Under 120000, or the script fails:** spawn one fork with the Agent tool (`subagent_type: "fork"`) and prompt it: *Invoke `/implement-loop` and follow it.* Nothing more — it inherits this conversation, so the plan, the steers, and everything tried and rejected are already in its hands.
- **120000 or more:** an inheriting fork would re-read all of it on every turn. Invoke `/fork-implement` instead. Its argument is the claimed task's filename on the first line, then the handoff.

After exit 76, append to the fork's prompt or the handoff: *Codex run `<id>` hit its usage limit midway; its edits are in the tree. Read `git status`, the diff, and `fork-recover.sh <id>` for where it stopped. If HEAD is its WIP commit, the work is in there and the tree may lack a part removed for red-green: restore that part, then `git reset --soft HEAD~1`. Continue from there — don't start over.*

Dispatching is the work you were given, not a way of passing it on. Don't implement yourself. When the fork returns, relay any blocking question, any gaps it names, its `Ruling:` lines or `Rulings: none` — `Rulings: not reported` when it has neither — the approaches it tried and rejected, and what it says a reviewer should know. Relay its `Fixed too:` lines, then its `Filed:` and `Not filed:` lines or `Filed: none`. If the return has none of the last three forms, relay `Filed: not reported`.
