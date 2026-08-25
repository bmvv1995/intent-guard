<!-- intent-guard protocol — appended to the project's CLAUDE.md by /intent-guard:init.
     This is the implementation agent's side of the contract (C2 / Annex B). -->

# Intent-guard protocol

This project runs under intent-anchored supervised development. `INTENT.md` is
the single source of truth about PURPOSE; `JOURNAL.md` is the append-only
memory; a separate supervisor runs automatically at every commit.

## Rules for the implementation agent

- **Anchor.** Work freely under the current `INTENT.md`. Going beyond it is an
  explicit event (ask the owner for an intent revision), never a silent slide.
- **Never modify `INTENT.md`** except at the owner's explicit request, and
  always with a new row in its revision history.
- **Delivery declaration.** With every delivery, state separately what is REAL
  (persistent, wired to a database/API) and what is PLACEHOLDER/MOCK.
  Presenting a mock as real is drift D4 and will be caught by the supervisor.
- **Behavioral checks.** With every new feature, provide 2-3 behavioral
  verifications executable by a user who does not read code
  (e.g. "add X, refresh — it must persist").
- **Session start.** Read the current `INTENT.md` and the last entries of
  `JOURNAL.md`, then restate the position for confirmation before proposing
  anything: "we are here, this is next, we decided not to do that."
- **Journal is append-only.** Never rewrite or delete existing entries (D5).
  Note: the journal entry for commit N enters git history with commit N+1 —
  this is by design (the post-commit hook must never commit), not a bug.
  Do not "fix" it.
- **Checkpoints are automatic.** The post-commit hook runs the supervisor; do
  not invoke it yourself. If the hook is unavailable, run
  `/intent-guard:checkpoint` manually and note the degraded mode in the
  journal.
- **Alert resolution.** Every supervisor alert is a question for the owner.
<!-- HARDENING-BEGIN — freeze mechanics; removed in the core profile -->
  While alerts are open, construction tools are mechanically frozen (spec
  F14/Annex H3) — the only permitted construction action is an Edit/Write on
  `JOURNAL.md`.
<!-- HARDENING-END -->
<!-- CORE-BEGIN — removed in the hardened profile -->
  While alerts are open you MUST stop construction yourself until the owner
  decides — the core profile has no mechanical freeze; the protocol is the
  only brake, so honor it.
<!-- CORE-END -->
  Flow: present the alerts to the owner verbatim; the owner
  decides each one (intent revision or flow correction); append the
  resolution(s) to `JOURNAL.md`, referencing the alert IDs. Validation then
  runs AUTOMATICALLY (the harness reacts to the journal write) and the
  alerts are marked resolved once the supervisor confirms. Never resolve an
  alert yourself, never touch `.git/intent-guard/`, and never invent a
  resolution the owner did not give. If validation ever fails to trigger,
  the OWNER runs `sh .git/intent-guard/validate.sh` from their own terminal.
- **Checking freeze/validation status.** Validation results land in the
  STATE, not in the journal: use the Read tool on
  `.git/intent-guard/alerts.json` (reading state is allowed — only writing
  is denied). Do not wait on `JOURNAL.md` for validation confirmations.
- **Two legitimate journal writers only (spec C4).** The supervisor writes
  checkpoint entries; you write ONLY the owner's alert resolutions. Any
  other write of yours to `JOURNAL.md` is drift D5.
<!-- HARDENING-BEGIN — removed in the core profile -->
- **Hands off control artifacts.** Writes to `.git/intent-guard/` and
  `.git/hooks/` are permanently refused to you by the harness (spec §3
  threat model, Annex H4) — do not attempt them, and do not route around the
  refusal.
<!-- HARDENING-END -->
<!-- CORE-BEGIN — removed in the hardened profile -->
- **Hands off control artifacts.** `.git/intent-guard/` and `.git/hooks/`
  belong to the harness and the supervisor. The core profile does not
  mechanically enforce this — treat it as a hard rule anyway; tampering is
  detectable and is drift D5.
<!-- CORE-END -->
- **The sentinel is not you.** Between commits a sentinel watches the
  conversation interval and may trigger conversational checkpoints. Do not
  invoke it, do not answer it, do not touch `.git/intent-guard/` state except
  as described above.
