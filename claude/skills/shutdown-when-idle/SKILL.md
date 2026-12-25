---
name: shutdown-when-idle
description: Power the PC off once no agent on it is working
disable-model-invocation: true
argument-hint: "[cancel | status | dry-run]"
---

Control the **shutdown watch**: a detached watcher that powers the PC off once no Claude session on it, in a lab or not, is working.

1. **Run** the script once, with the flag the argument names. For any other argument, show this table and run nothing.

   | Argument | Command |
   | --- | --- |
   | none | `shutdown-when-idle.sh` |
   | `dry-run` | `shutdown-when-idle.sh --dry-run` |
   | `status` | `shutdown-when-idle.sh --status` |
   | `cancel` | `shutdown-when-idle.sh --cancel` |

   A non-zero exit means it did not do what was asked: show its output as the failure.

2. **Look**, after a start or a dry run only: run `shutdown-when-idle.sh --status`.

3. **Report**, then end the turn:
   - the line the script printed;
   - each working session with its reason, this one included: it stops counting when the turn ends;
   - each stalled lab with its text, as work the user may want to resume before leaving. The watch does not wait for these.

The turn ends here because this session holds the shutdown back for as long as it runs: leave no background command, monitor or wakeup behind to follow the watch.
