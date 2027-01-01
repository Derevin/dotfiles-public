---
name: prototype-round
description: A round of drastically different prototypes of one thing, as inspiration the user picks from.
disable-model-invocation: true
---

The subject can be anything: a UI, names, a game mechanic, pictures, an API. The user picks and shapes the real thing by hand, so a round is worth how far apart its prototypes are, not how finished.

Ask nothing before the reply. Look facts up; where one can't be found, assume and write the assumption down.

## Steps

1. **Facts first.** Before any idea, write down:
   - what the real medium allows, with its true limits and sizes;
   - how the thing is today;
   - what is already decided, from the conversation or the task being worked on;
   - the **required pieces** every prototype must contain. A subject with no parts, such as a name, has constraints instead: length, tone, what it must say.

   Done when each of the four is written down as a fact, as an assumption, or as "none".

2. **Organising ideas.** An **organising idea** is one concept that dictates the whole prototype, not an arrangement of its parts. For a help screen, "a conversation" is one; "the same list with examples first" is an arrangement. List the ideas of all prototypes as one-liners, as many as the request says, ten when it gives no count. Replace one of any two that a single one-liner could describe.

   Then, before making any prototype, create the output file with that list in it, one line per idea, and nothing made yet. It goes outside the repo, at `~/.local/state/<project>/prototypes/<subject>.<ext>`:
   - `<project>` is from `find-project.sh`, or the working directory's name when that fails.
   - If the name is taken, use the next free one (`<subject>-2`, `<subject>-3`): the user may still be working from the earlier round.
   - A medium that can't be one file, such as pictures, gets a directory `<subject>/` there by the same rule, with the list in its `index.md`.

   Done when the full list is on disk, no such pair is left and no earlier round changed.

3. **Make each** in the cheapest form that contradicts no fact from step 1. Polish only what tells the ideas apart. For an ASCII plan of anything spatial, read [ascii-plans.md](ascii-plans.md) first.

   Done when every prototype exists and holds every required piece, or meets every constraint.

4. **Put the same card on each:**
   - **Name**
   - **Idea**: its organising idea.
   - **Feel**: what using or meeting it is like.
   - **Cost**: its honest drawback.
   - **Measurements**: whatever the medium can measure, such as size, counts, steps to reach something or lines of calling code. Take the same measures on every card, counted or computed, never by eye. Leave the line off every card when nothing can be measured.

   Done when every card has the same fields, all filled.

5. **Check every caption.** Reread each claim in Idea, Feel and Cost beside the finished prototype, and reword what it doesn't bear out. If a reworded Idea would also describe another prototype, remake this one to its listed idea instead, then recheck its required pieces or constraints, its measurements and its claims. Otherwise reword its line in the list to match.

   Done when every claim on every card has been checked, no two Ideas match and the list agrees with the cards.

6. **Finish the file** from step 2. At the top, once: whatever all prototypes share (assumptions, constraints, key, scale, conventions) and the list of ideas. Below it, each prototype with its card. In a directory, `index.md` holds the top and the cards.

   Done when the file or `index.md` holds all of that.

7. **Reply, then stop.** In this order:
   - one line per prototype;
   - what the medium can't do yet, only if step 1 found such a limit;
   - one recommendation, which may combine prototypes;
   - the path; on WSL also its Windows form, from `wslpath -w`.

   The pick is the user's: change nothing in the project. A second round runs only when the user asks for it, with their picks as decided facts in its step 1.
