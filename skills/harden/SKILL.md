---
name: harden
description: Upgrade an intent-guard project from the core profile to hardened (Annex H — mechanical freeze, control-artifact denylist, journal prefix-witness, rewritten-history detection)
disable-model-invocation: true
---

# intent-guard: harden

Upgrade the current project from the `core` profile to `hardened` (spec v2.0
Annex H). One-way door by design: once hardened, the harness permanently
denies you writes to `.git/hooks/` and `.git/intent-guard/` — including the
profile file itself. Downgrading is the owner's terminal operation, not
yours.

## Steps

1. Verify the project runs the protocol (`INTENT.md` + `SUPERVISOR.md`
   exist) and read `.git/intent-guard/profile`: if it already says
   `hardened` (or the file is missing — legacy installs are hardened), stop
   and say so.
2. Confirm with the owner: hardening adds the mechanical construction freeze
   on open alerts, the permanent denylist on control artifacts, the journal
   prefix-witness and rewritten-history detection. Ask whether to also
   enable the LLM sentinel (Annex H5, default off — the most expensive
   component).
3. Restore the hardening blocks in the project artifacts from the plugin
   templates (the core-profile init stripped them):
   - `SUPERVISOR.md`: re-copy `${CLAUDE_PLUGIN_ROOT}/templates/SUPERVISOR.template.md`
     WITHOUT deleting the `HARDENING` blocks, then re-apply the project's
     own `Settings` and `Lenses` sections from the old file (preserve the
     owner's configuration — diff the two and carry it over).
   - `CLAUDE.md` intent-guard section: replace the CORE variant bullets with
     the HARDENING variants from
     `${CLAUDE_PLUGIN_ROOT}/templates/PROTOCOL.template.md`.
4. LAST, arm it: `echo hardened >.git/intent-guard/profile` (and
   `echo on >.git/intent-guard/sentinel` if the owner opted in). This is
   your final permitted write there — from the next tool call on, the
   denylist applies to you.
5. Tell the owner the journal prefix-witness baselines at the next
   checkpoint (the first hardened checkpoint records it; tampering is
   detectable from then on), and record in `JOURNAL.md`? No — you are not a
   journal writer for this (spec C4): the next checkpoint's supervisor will
   record the profile change it sees in the state.
