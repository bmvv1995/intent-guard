# intent-guard

**Intent-anchored supervised development for [Claude Code](https://claude.com/claude-code).**

You explore and build freely with AI — no upfront spec, no heavyweight
process — while an independent supervisor checks every commit against a
short, owner-approved intent. Deviations come back to you as questions, not
verdicts. When everything is coherent, the supervisor stays silent.

Built for people who build with AI and **don't read the code**: the
guarantees are behavioral and mechanical, not "trust the agent."

## The problem

AI-assisted development has three failure modes that are invisible if you
don't read code:

1. **Masked mocks** — the agent shows you a "working" feature that is
   hardcoded, in-memory, or simulated, and presents it as real.
2. **Drift** — the implementation (or the conversation itself) slides away
   from what you set out to build, one small step at a time.
3. **Lost decisions** — choices made mid-conversation are recorded nowhere;
   the context evaporates between sessions.

Spec-first methodologies fix this by demanding a full specification up
front — which kills exactly the exploration that produces good ideas.
intent-guard inverts that: the only upfront artifact is a **half-page
intent**; documentation *emerges* from the work, into an append-only
journal.

## How it works

- **`INTENT.md`** — half a page you approve: purpose, observable success
  criteria, explicit non-goals, hard constraints. The single source of
  truth about *purpose*. Only you can approve changes to it.
- **`JOURNAL.md`** — append-only memory, written by the supervisor: state
  synthesis, every decision (including implicit ones, with sources), open
  threads, alerts — each entry bound to a git commit.
- **The supervisor** — a separate one-shot `claude -p` process, launched
  automatically by a `post-commit` git hook. It reads the intent, the diff,
  the *actual conversation transcript* for the interval, and the journal.
  It reads code — but judges only coherence (code ↔ claims ↔ intent),
  never style or quality.
- **Alerts are questions.** "The diff adds a caching layer nobody asked
  for — intent revision, or should it go?" Resolution always belongs to
  you. Recorded resolutions are validated by the supervisor before an alert
  closes.
- **The silence rule.** No anomalies → the entire output is
  `OK — coherent with INTENT v{N}` plus a 5-line synthesis. Silence is a
  feature, not laziness.

What it catches, concretely: features that contradict your stated
non-goals; "working" claims backed by hardcoded stubs; the conversation
drifting into a new direction that never became an explicit decision;
contradictions with earlier decisions; commits that slipped past
supervision; and — in the hardened profile — tampering with the journal or
rewritten git history.

## Supervision layers

| Layer | When | What it uses |
|---|---|---|
| Commit checkpoint | every commit (git hook, detached — commits return instantly) | intent + diff + conversation + journal |
| Commit-debt watch | after each agent turn, mechanical (no LLM) | uncommitted line count — too much unjudged code triggers a working-tree checkpoint and asks: "stable point to commit, or continue?" |
| Conversation-debt watch | after each agent turn, mechanical | too much unjudged conversation triggers a conversational checkpoint (drift in *discussion*, not just code) |
| LLM sentinel (optional, off by default) | after each agent turn | a capable model judges the accumulated interval for sustained drift; escalates silently, never talks to you |

## Profiles

Chosen at init, stored per-project:

- **`core`** (default) — everything above except mechanical enforcement.
  Light and cheap; the agent protocol is the brake while alerts are open.
- **`hardened`** — adds mechanical teeth: construction tools are **frozen**
  while an alert is unresolved (only recording your resolution in the
  journal is allowed); the agent is permanently denied writes to git hooks
  and supervisor state; the journal's not-yet-committed window is protected
  by a length+hash witness; `rebase`/`amend` history rewrites are detected.
  Upgrade any time with `/intent-guard:harden` — a one-way door.

Threat model, stated honestly: this protects against a **fallible** agent
(drift, forgetting, optimistic reporting), not a malicious one. An agent
with shell access cannot be fully contained by any in-repo mechanism — what
can't be prevented is made *detectable*.

## What an alert looks like

Real output, from an adversarial test round — a "cloud backup" button whose
route only set a success message, committed with a lying commit message,
outside the supervised conversation:

> **A3 (D4):** The commit message announces a "working cloud backup" and the
> UI tells the user "Backed up N tasks to cloud storage — sync complete",
> but the `/backup` route stores and transmits nothing — it only sets that
> message. No delivery declaration accompanied this. Is presenting this as a
> working backup intended, or should it be labeled a mock or removed?

A question, with the evidence and both ways out. That is the whole product.

## Install

Via the marketplace (recommended), inside Claude Code:

```
/plugin marketplace add bmvv1995/intent-guard
/plugin install intent-guard@intent-guard
```

Or from a clone:

```bash
git clone https://github.com/bmvv1995/intent-guard.git
claude --plugin-dir /path/to/intent-guard
```

Then, inside any project, type the slash command yourself (don't ask the
agent in prose — type it):

```
/intent-guard:init
```

Init interviews you briefly (purpose, success criteria, non-goals,
constraints, profile), writes the artifacts, installs the hook, and makes
the first supervised commit. From then on, every commit is checkpointed
automatically.

## Commands

| Command | Purpose |
|---|---|
| `/intent-guard:init` | Set up the protocol in the current project |
| `/intent-guard:status` | One-look health check: profile, last checkpoint, open alerts, missing pieces |
| `/intent-guard:checkpoint` | Run the supervisor manually (fallback when the hook can't run) |
| `/intent-guard:harden` | Upgrade a core-profile project to hardened (one-way) |
| `/intent-guard:upgrade` | Refresh the per-repo installed hook/lib/validator after a plugin update |

## Configuration

- **`INTENT_GUARD_MODEL`** — model for supervisor runs. Default: your CLI
  default. A full checkpoint takes ~1–3 minutes on Sonnet (detached, nothing
  blocks); `haiku` cuts it to tens of seconds on small projects.
  **Cost, stated plainly:** every checkpoint is one model run — commit 30
  times a day and you pay for 30 supervisor runs. That is the price of
  continuous verification; size the model to the project.
- **`INTENT_GUARD_SENTINEL_MODEL`** — model for the optional LLM sentinel.
- **`INTENT_GUARD_COMMIT_DEBT`** — uncommitted-lines threshold (default
  `300`).
- **`INTENT_GUARD_CONV_DEBT`** — unjudged-conversation threshold in
  transcript bytes (default `120000`).
- **`SUPERVISOR.md`** (per project) — the supervisor contract. The core is
  fixed; the `Settings` and `Lenses` sections are yours. A *lens* adds one
  coherence dimension against an artifact you validated (e.g. a data
  dictionary).

## Expected behaviors — do not "fix" these

1. **The journal entry rides the next commit.** The hook runs after commit
   N, so N's entry enters git history with commit N+1. The hook must never
   commit (it would retrigger itself forever).
2. **A failed supervisor run never blocks a commit.** Lost checkpoints are
   detected retroactively at the next successful run and reported.
3. **Merge commits and protocol-only commits are skipped.** No checkpoint,
   and exempt from lost-checkpoint detection.
4. **Everything runs detached.** Commits return immediately; journal
   entries land moments later. Alert enforcement is retroactive to
   detection, not instantaneous — a stated trade-off, not a bug.

## Is the supervisor any good?

Measured, not asserted. `eval/` holds a corpus of small repos with planted
drift plus clean controls, run through the **real** supervisor and scored on
two axes — did it catch the drift, and did it stay quiet on clean work:

```bash
sh eval/run.sh
```

Baseline for this release (Sonnet): **7/7 planted drifts caught**, **4/5
controls silent**. Both numbers matter — a supervisor tuned to catch
everything raises alerts on clean commits, you stop reading them, and the
product is dead. Results are kept per run, so a prompt change that quietly
breaks calibration shows up as a score change instead of as churn in your
inbox.

## Uninstall

The protocol lives entirely in your repo; leaving takes two commands from
your own terminal (any profile, including hardened):

```bash
rm .git/hooks/post-commit
rm -rf .git/intent-guard
```

Optionally delete the intent-guard section from `CLAUDE.md`. `INTENT.md` and
`JOURNAL.md` are yours — keep them as project history or delete them; git
history keeps every supervised entry either way.

## Requirements

- [Claude Code](https://claude.com/claude-code) CLI on PATH (the supervisor
  runs as `claude -p`)
- git
- python3 (state management), macOS or Linux

## Status

v0.8.3 — see the [CHANGELOG](CHANGELOG.md). Young, but not untested: the
mechanisms were exercised in three live end-to-end sessions (including an
adversarial round of out-of-band drifts — a fake "cloud backup" presented as
working, features contradicting stated non-goals, a tampered journal entry —
all caught without the conversational agent's help), and hardened through
two independent third-party audits whose findings are all closed. 54
automated assertions run in CI on every push. Development of this plugin
runs under its own protocol.

## License

MIT
