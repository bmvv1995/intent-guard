# Changelog

## 0.8.1 — 2026-08-25

Fixes from live test #3 (marketplace install, core profile):

- **Resolution validation could deadlock (live finding #10b):** the
  validator's conversation evidence was composed at checkpoint time and
  ended before the resolution dialogue — a legitimate owner decision could
  never be corroborated, leaving alerts open forever. Evidence is now
  composed FRESH at validation time and includes the post-alert exchange.
- **Contradictory verdicts no longer resolve (live finding #10a):** a
  verdict line containing both RESOLVED and UNRESOLVED is treated as a
  refusal (it once flipped an alert to resolved by prefix match).
- Init no longer promises a checkpoint on the setup commit (finding #9):
  the setup commit is protocol-only and is skipped by design; proof-of-life
  is the first real commit.
- Two new regression tests (49 total).

## 0.8.0 — 2026-08-25

Second batch of fixes from the independent v0.7.0 audit, plus the product
gaps it named.

**Security / correctness**
- Supervisor, sentinel and validator now run with `--permission-mode dontAsk`
  instead of `--dangerously-skip-permissions`. The validator is mechanically
  read-only (`--disallowed-tools Write,Edit,MultiEdit,NotebookEdit,Bash`) —
  it can no longer touch state, closing the audit's concrete exploit (B1).
- The resolution validator now receives the conversation interval slices as
  evidence: an owner resolution must correspond to an actual user turn, not
  just journal text (B2).
- Acknowledged refs are verified with `git cat-file -e` before being
  permanently exempted — random hex words no longer qualify (B5).
- Without `python3`, alert folding now fails CLOSED: a system alert arms the
  gate instead of alerts silently disappearing (B3); init refuses to set up
  without `python3`.

**Architecture**
- One shared `templates/lib.sh` replaces the five hand-synced helper copies
  that had already diverged (A2). Installed per repo as
  `.git/intent-guard/lib.sh`; hooks source it.
- Version stamp in state + `/intent-guard:upgrade` to refresh the per-repo
  installed copies (D3). `/intent-guard:status` for one-look health
  diagnosis (D2).

**Behavior**
- `git commit --amend` no longer costs a freeze cycle: the hook acknowledges
  the replaced hash mechanically and briefs the supervisor (D1).
- Under freeze, read-only git (`status`/`log`/`diff`/`show`, no shell
  metacharacters) is allowed — the agent can show the owner the context of
  the question it just asked (D5).
- Stale locks are broken by age (5 min), not by iteration count (C5);
  detached supervisor runs ignore HUP/TERM so hook cleanup cannot kill them
  (C4); `python3 -c` interpolations replaced with argv-safe heredocs (C2);
  cheaper check ordering in the gate (C7).

**Packaging**
- `.claude-plugin/marketplace.json`: install via
  `/plugin marketplace add bmvv1995/intent-guard` + `/plugin install` (E2).
- This changelog (E4).

## 0.7.1 — 2026-08-25

Hotfixes from the independent v0.7.0 audit: post-commit hook crash on an
undefined variable (A1, blocker), format-tolerant alert-state detection
(B4), portable SHA-256 (C1), slice truncation keeping records whole (C3),
consistent protocol-artifact exclusions (C6). Added the packaged test suite
(31 assertions, stubbed `claude`) and GitHub Actions CI.

## 0.7.0 — 2026-08-25

First public release. Core/hardened profiles, optional LLM sentinel,
commit + conversation debt thresholds, alert gate with supervisor-validated
resolutions, journal prefix-witness, bidirectional history witness.
