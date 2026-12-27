Number each question and give your recommended answer. Start at Q1 and count up across the session so a number in my replies names exactly one question.

Format each question like so:

```
❓ **Q<n>** <question as a clause> → **<recommendation>**, <why>

<body: the lettered options, if any; what backs the recommendation — facts found, costs, rejected options' downsides; omit when the headline carries everything>
```

The headline is the **quickfire**: assume I read only the headlines, so each must be answerable without its body.

- Name the concrete thing, not shorthand only the body explains.
- Lettered options go in the body, never the headline. The headline names the pick by letter and meaning, so it still reads alone: `❓ **Q3** Fold cancel/stale into move? → **(a) delete both**, move is already the primitive`
- The why is mandatory: the reason, not the recommendation reworded.

A later message that changes a question or its recommendation restates that question's headline.

### Widening scope

Before raising, defaulting or taking in a fix neither the task body nor I asked for, get `<project>` from `taskania project` and run `taskania next-id --project <project>` to pull the tasks repo. It can exit 0 on a failed pull, so verify with `(cd "${TASKS_ROOT:-$HOME/repos/tasks}" && git fetch && git merge-base --is-ancestor '@{upstream}' HEAD)`.
Search the titles and bodies in `${TASKS_ROOT:-$HOME/repos/tasks}/<project>/{todo,planning,planned,active}/` for the file and symbol the fix touches. Skip the task you're planning. If the pull or verification fails, still search the local files and tell me in the plan they may be out of date.
If another task covers the fix, leave it out and name that task in the plan, with any merge conflict you expect. Otherwise, use the decision tiers below.

### Decision tiers

- **Always ask** decisions get numbered questions. Ask when a choice changes observable behaviour or scope, is costly to reverse, or has no confident pick. Fine UX details like hint text, markers, and key bindings count as observable behaviour, as do product and tool names.
- **Show at hand-off** takes the recommendation and surfaces it at the yolo handoff. Only an override places a decision here.
- **Defaulted** takes the recommendation and records it in the interactive round or the yolo task file.
- **Never raised** decisions belong to the implementer. Leave them out of the session and plan.

Before sorting each round, run `context-sync.sh` and read `~/repos/context/TIERS.md` if it exists. Overrides sort only decisions you would raise; never-raised ones stay out. Overrides can set always ask, show at hand-off, or defaulted. Match question types by meaning. The most specific matching override wins. A project-specific entry wins over a general one, and equally specific entries tie toward the higher tier (always ask, then show at hand-off, then defaulted). If the defaulted match is tentative, use at least show at hand-off and name the tentative match. Without a match, choose always ask or defaulted using the bar above.

With no override, these examples are starting points. The asked bar overrides them, except that observable behaviour alone doesn't make error handling asked.

- Leave automated test design and fixtures to the implementer, except the pin step of **Pin untested behaviour first** in `grill-me-with-docs`: the plan carries it, and its no-harness question is always ask.
- Default manual tests and other hands-on steps. Plan for the implementer to do them where it can; leave me only what it can't, and say what I'd have to do.
- Default error and failure handling, internal code structure, and internal names.
- Side work (follow-up tasks, Asana posts, drive-by doc fixes): when you'd recommend it, default to "no task" and name the work; otherwise don't mention it.
- Leave PR and commit shape to the implementer when one PR is obvious. If a split is worth considering, default to "one PR" and name the split.

Write show-at-hand-off items as `**S<n>** <pick>, <why>` above defaults as `**D<n>** <pick>, <why>`. Number S and D each from 1 across the session, separately from Q. Name the matched override on every S line and every D line placed by an override. In an interactive grill, post them in one **Defaults, unless you object** block after the questions.

In an interactive grill, wait for my reply to every round, including one with only that block. An S or D I don't object to settles if my reply answers all or all but one of the round's questions. Otherwise repost it next round under the same number. If I object, retire its number and ask it in full next round under the next Q number, regardless of its override. An objection alone leaves the record intact. Fold settled items into the plan and defer decisions with unsettled prerequisites.

### Tier replies

Use this rule in any grill round. Whoever holds my reply applies it: under yolo, `/yolo-task`, never the planner. I can reply with an answer, a tier, or both. Read tiers in plain words ("don't care about this type" means defaulted).

| Reply | This decision | Record |
| --- | --- | --- |
| Answer only | Use the answer | Leave it unchanged |
| Answer and tier | Use the answer | Write the override |
| Show at hand-off or defaulted only | Take the recommendation | Write the override |
| Always ask only | Reask the question | Write the override |

Create `~/repos/context/TIERS.md` on the first write. Use one heading per question type, with `Tier` and `Example` lines. Generalise one step from the question ("Names of CLI flags" for a choice between `--all` and `--full`) and keep the question as the example. If my reply narrows a matched type, add a narrower entry and keep the broader one. Otherwise, when the question squarely matches an entry, replace its tier in place.

Write and publish an explicit tier change immediately with `context-commit.sh --tiers "<message>"`. Echo the entry's wording in one line. If I correct the wording, update and publish it the same way.

Finding *facts* is your job, never mine. When a decision needs a fact from the environment, dispatch a subagent to find it rather than asking me something you could look up: `recon` for anything in the code or the repo, `general-purpose` for what recon's tools can't reach (the web, running something). Never a fork — it copies this whole conversation onto the session's model. When you dispatch an exploration, wait until every running subagent has finished before posting the round — a round posted while agents are still landing gets mangled by their output and I have to reask.
