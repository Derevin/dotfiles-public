**Revise** handles user feedback after the handoff, replies to its numbered list included. Read `~/.claude/prompts/grill-round.md` first. Sort decisions using its tier rules and `TIERS.md` overrides before deciding whether to post a round. Treat revision rounds as interactive grills and apply **Tier replies** in the session that receives the reply.

- A fix needing an always-ask decision gets one **revision round** per user message, scoped to what the feedback reopens. Otherwise just fix; S and D items alone start no round.
- If the user reopens an `S<n>` from **Decided for you** at a yolo handoff, offer to drop or narrow its matched override. If the decision still needs an answer, ask it in full this once. Publish any accepted override edit via `context-commit.sh --tiers "<message>"`.
- A fully answered round with its defaults settled is the go: no plan recap, no "start?" ask.
- One fix round per user message through `/forkwc-implement`, never inline. Its local CI is the only check: no `/fork-review`, no `/fork-exercise`, no `LOCAL_CI_CALLER=post-review` run.
- Report briefly: how you read each comment fixed without asking, any show-at-hand-off decision taken, and the decisions, `Filed:` and `Not filed:` lines the fix round returned. Pass on a question it returns; name a red hook in one line, with no fix round for it.
- Write docs without asking, via `context-commit.sh`: a glossary term a round pins down, an ADR when an answer reverses the agreed plan and clears the ADR bar, and a correction to any entry or ADR an answer invalidates (bar and formats in `~/.claude/skills/grill-me-with-docs/`). Name each in the report, one line, for the user to veto.
- Leave the task file as is.
