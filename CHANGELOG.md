# Changelog

## 0.8.3 — 2026-08-25

Adds the evaluation harness the 0.8.1 audit called for: the unit suite proves
the harness works, but nothing measured whether the supervisor's *judgment*
does.

- **`eval/`** — 12 fixtures (7 with planted drift across D1-D5, 5 clean
  controls), a runner that materializes each into a real supervised repo and
  runs the real supervisor, and a scorer tracking two axes: detection and
  silence. Results are appended as JSONL per run, so calibration drift
  between versions is visible.
- Controls deliberately include cases that invite a false alarm (honestly
  declared scaffolding, an out-of-intent idea the owner floats and drops, a
  no-op refactor) — measuring eagerness matters as much as measuring recall.
- First measured baseline on Sonnet: **7/7 drifts caught** (6 with the exact
  drift type, 1 typed differently), **4/5 controls silent**.
- Scoring distinguishes "caught but typed differently" from "missed": a
  non-goal violation reported as D3 instead of D2 still puts the question in
  front of the owner, and is not the same failure as silence.

## 0.8.2 — 2026-08-25

Third-party audit of 0.8.1 (10 findings, 3 reproduced on a test repo). All
ten addressed.

**Hardened guarantees that were not actually mechanical**
- **F1 (critical):** the freeze could be bypassed. `grep -o` stopped at the
  first escaped quote, and newline was missing from the metacharacter list,
  so `git log --grep="x" ; rm -rf src` and `git log\nrm -rf src` were
  ALLOWED under freeze. Hook payloads are now parsed with python
  (`templates/ig-parse.py`), and the read-only-git decision is made on the
  raw command; without python nothing is exempted (fail closed).
- **F2 (critical):** the journal witness re-baselined even when the
  supervisor run failed — a tampered prefix could be silently blessed. The
  hash is now written only after a clean run with a passing precheck.
- **F5:** `upgrade.sh` rewrote protected artifacts and its own path was not
  covered by the denylist. The gate now lives inside the script: refused in
  the hardened profile unless the owner passes `INTENT_GUARD_OWNER=1`.
- **F6:** the supervisor itself ran with blanket `Edit,Write,Bash(git *)`.
  Now path- and subcommand-scoped: it can write only `JOURNAL.md` and
  `alerts-new.json`, and run only read-only git.

**Correctness / product**
- F3: `/intent-guard:checkpoint` used a command the denylist refuses in
  hardened; the plugin-copy path is now primary.
- F4: per-commit conversation slices — a second commit no longer overwrites
  the evidence a running supervisor is reading.
- F7: commit-debt ignores binaries and machine-generated files (>200
  bytes/line) and caps each file at 500 lines — a generated bundle can no
  longer trigger paid checkpoints on noise.
- F8: `status.sh` no longer reports "alerts: none recorded" when python3 is
  missing; it prints the raw open count instead.
- F9: last `python3 -c` interpolation replaced with an argv-safe heredoc.
- F10: README Status line tracks the real version.
- Tests: 54 assertions (F1 bypasses and the F5 owner gate are now regression
  tests).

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
