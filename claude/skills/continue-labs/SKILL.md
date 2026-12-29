---
name: continue-labs
description: Continue the labs a power-off stopped mid-work
disable-model-invocation: true
---

Get every **stalled lab** working again after the PC was off, on the host, in docker or in a Coder workspace, so that its session is already underway when the user attaches. Invoking this is the go-ahead: ask for no confirmation, and open no pane. A lab whose turn the user stopped waits for them, so it is not stalled and the script does not list it: leave it alone.

1. **Reopen.** Run `IDLE_RUN=0 lab-stalled.sh --reopen` once, with a 10-minute timeout. Each stdout line is one lab, tab-separated: kind, lab, session name, short id, told, what it was doing. An `unchecked` line is a Coder workspace that is not running. By exit status:
   - `0`: go on. With no line on stdout but `unchecked` ones, say "No stalled labs", name those as not checked, and end.
   - `1`: each stderr line is a lab that could not be checked or reopened, or `docker` or `coder` as a whole, with the reason. Go on with the stdout lines.
   - anything else: show stderr as the failure and end, with nothing sent.

2. **Tell.** `SendMessage` to the session name on each `died` and `reopened` line whose told column is `-`:

   ```
   continue
   The PC was switched off and your background work died with it, so check first what survived.
   ```

   A line that reads `told` is a docker or Coder lab: the script gave it that message already, and `SendMessage` does not reach it. An `idle` lab may be between steps of a loop and an `unknown` one may have been waiting for the user's OK, so those two get no message.

3. **Check.** If any lab was told, by you or by the script, run `sleep 60; lab-stalled.sh --status <lab>...` once with all of them, with a 10-minute timeout. It prints each lab with its session's status.

4. **Report** every lab from step 1, by name:
   - told and `busy`: underway;
   - told and anything else, or the send failed: to attach to, since a message is held when the permission modes differ;
   - `idle` and `unknown`: left alone, with which of the two it is and what it was doing;
   - not reopened, or not checked: with its reason.
