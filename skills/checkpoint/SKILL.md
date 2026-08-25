---
name: checkpoint
description: Manually run the intent-guard supervisor checkpoint on the last commit (degraded fallback when the post-commit hook is unavailable)
disable-model-invocation: true
---

# intent-guard: checkpoint (manual fallback)

Manually trigger the supervisor checkpoint. This is the DEGRADED trigger mode
(spec F10): the normal path is the automatic post-commit hook. The degraded
mode is declared in the journal entry automatically via the trigger flag.

## Steps

1. Verify `INTENT.md` and `SUPERVISOR.md` exist in the project root; if not,
   stop and point the owner to `/intent-guard:init`.
2. The checkpoint runs on the LAST COMMIT. If there are uncommitted changes
   relevant to the interval, tell the owner they will not be seen by the
   supervisor until committed — do not commit on your own initiative here.
3. Run the checkpoint, marking the manual trigger. Use the PLUGIN's copy —
   any command mentioning `.git/hooks` is refused by the harness denylist in
   the hardened profile, so this is the working path there (and it works in
   core too). That refusal is expected: do not try to "fix" it.

   ```bash
   INTENT_GUARD_TRIGGER=manual sh "${CLAUDE_PLUGIN_ROOT}/templates/post-commit.sh"
   ```

   In the CORE profile you may instead run the installed hook directly:

   ```bash
   INTENT_GUARD_TRIGGER=manual sh .git/hooks/post-commit
   ```

4. The supervisor runs DETACHED — the hook returns immediately and the entry
   lands in `JOURNAL.md` a little later (progress in
   `.git/intent-guard/supervisor.log`). Wait for it to complete, then show
   the owner the new entry — the `OK — coherent with INTENT v{N}` line or the
   alerts, verbatim. Do not paraphrase alerts: they are the owner's questions
   to answer.
5. If the supervisor reported alerts, construction freezes (spec F14). Remind
   the owner of the two resolutions (intent revision or flow correction) and
   record their decision in `JOURNAL.md` referencing the alert IDs —
   validation then runs automatically (the harness reacts to the journal
   write) and the freeze lifts once the supervisor confirms. Check the
   outcome with the Read tool on `.git/intent-guard/alerts.json` (validation
   writes to STATE, not to the journal — do not wait on `JOURNAL.md` for
   it). If it ever fails to trigger, the OWNER can run
   `sh .git/intent-guard/validate.sh` from their own terminal — you cannot.
