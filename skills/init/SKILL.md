---
name: init
description: Set up intent-anchored supervised development in this project (INTENT.md, SUPERVISOR.md, JOURNAL.md, protocol, post-commit checkpoint hook)
disable-model-invocation: true
---

# intent-guard: init

Set up the intent-guard protocol in the current project. Speak to the owner in
their language; all generated artifacts are written in English unless the owner
asks otherwise.

## 1. Preconditions

- If `INTENT.md` already exists in the project root, STOP and tell the owner
  the project is already initialized (suggest `/intent-guard:checkpoint`, or an
  intent revision if that is what they want).
- If the project is not a git repository, run `git init` and say so.
- Verify the `claude` CLI is on PATH (`command -v claude`); if not, warn that
  the automatic checkpoint hook will not work until it is.
- Verify `python3` is on PATH (`command -v python3`); if not, STOP and tell
  the owner to install it first — without it, alert state cannot be managed
  (the harness fails closed, but that is a degraded experience, not a way to
  run).

## 2. Intent interview

Ask the owner, in one short round (use the AskUserQuestion tool if available,
otherwise plain questions):

1. **Purpose** — what problem, for whom (1-2 sentences).
2. **Success** — 2-3 observable criteria verifiable WITHOUT reading code.
3. **NOT doing** — explicit non-goals (the most valuable section; push gently
   if the owner leaves it empty).
4. **Hard constraints** — technologies, deadlines, non-negotiables.
5. **Data model lens** — does the project have (or want) an owner-validated
   data dictionary the supervisor should check coherence against?
6. **Profile** (spec v2.0) — `core` (RECOMMENDED default: supervisor at every
   commit, mechanical debt thresholds, alert injection — light and cheap) or
   `hardened` (adds Annex H: mechanical construction freeze, permanent
   denylist on control artifacts, journal prefix-witness, rewritten-history
   detection — for projects where the protocol must survive its own
   subversion). Also ask about the **LLM sentinel** (Annex H5, independent of
   profile): a drift check after every turn — the single most expensive
   component; default OFF (the mechanical conversation-debt threshold still
   escalates long intervals either way).

## 3. Create the first artifacts — NOT `SUPERVISOR.md` yet

- Write `INTENT.md` from `${CLAUDE_PLUGIN_ROOT}/templates/INTENT.template.md`,
  filling in the interview answers, today's date for `{{DATE}}` and the owner's
  name for `{{OWNER}}`. Keep it under half a page — cut, don't pad.
- Copy `${CLAUDE_PLUGIN_ROOT}/templates/JOURNAL.template.md` to `JOURNAL.md`.
- Append the content of `${CLAUDE_PLUGIN_ROOT}/templates/PROTOCOL.template.md`
  to the project's `CLAUDE.md` (create it if missing), FILTERED by profile:
  for `core`, delete every block between `<!-- HARDENING-BEGIN` and
  `HARDENING-END -->`; for `hardened`, delete every block between
  `<!-- CORE-BEGIN` and `CORE-END -->` (e.g. with
  `sed '/<!-- HARDENING-BEGIN/,/HARDENING-END -->/d'`). Skip if an
  "# Intent-guard protocol" section is already present.

## 4. Install the control artifacts — BEFORE `SUPERVISOR.md` exists

ORDER MATTERS (bootstrap window): the harness gate permanently denies you
writes to `.git/hooks/` and `.git/intent-guard/` once BOTH `INTENT.md` and
`SUPERVISOR.md` exist. Install the control artifacts now, while the gate is
still inert — after step 5 you will never be able to touch them again.

- Copy `${CLAUDE_PLUGIN_ROOT}/templates/post-commit.sh` to
  `.git/hooks/post-commit` and `chmod +x` it.
- Create `.git/intent-guard/` and copy:
  - `${CLAUDE_PLUGIN_ROOT}/templates/lib.sh` to `.git/intent-guard/lib.sh`
    (shared helpers — the hook and validator source it);
  - `${CLAUDE_PLUGIN_ROOT}/templates/ig-parse.py` to
    `.git/intent-guard/ig-parse.py` (hook-payload parser);
  - `${CLAUDE_PLUGIN_ROOT}/templates/validate-resolution.sh` to
    `.git/intent-guard/validate.sh`, then `chmod +x` it — the harness script
    that validates alert resolutions and lifts the construction freeze.
- Stamp the installed version: read `version` from
  `${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json` and write it to
  `.git/intent-guard/version` (used by `/intent-guard:status` and
  `/intent-guard:upgrade`).
- If `.git/hooks/post-commit` already exists and is not intent-guard's, do NOT
  overwrite it: show the owner the one line to add to their existing hook
  (`sh <path-to-plugin>/templates/post-commit.sh`) and note that until they do,
  checkpoints are manual (`/intent-guard:checkpoint`).
- Write the profile choices into state (still inside the bootstrap window):
  `echo core >.git/intent-guard/profile` (or `hardened`), and
  `echo off >.git/intent-guard/sentinel` (or `on`).
- Verify: `test -x .git/hooks/post-commit && test -x .git/intent-guard/validate.sh`.

## 5. Write `SUPERVISOR.md` — last; in the hardened profile this arms the gate

- Copy `${CLAUDE_PLUGIN_ROOT}/templates/SUPERVISOR.template.md` to
  `SUPERVISOR.md`, FILTERED by profile: for `core`, delete every block
  between `<!-- HARDENING-BEGIN` and `HARDENING-END -->`. If the owner
  declined the data model lens, remove the "Lens: data model coherence"
  section (keep the "Lenses" header and its rules comment). If they
  accepted, create a skeleton `DATA_MODEL.md` with whatever entities they
  name, and tell them the lens only counts once THEY have validated that
  file.
- From this point on the protocol is live: checkpoints run at every commit,
  debt thresholds watch the interval; in the hardened profile the gate now
  also guards the control artifacts and freezes construction on open alerts.

## 6. Intent assumption (spec F1)

Show the owner the final `INTENT.md` and ask for explicit validation. Nothing
starts before the intent is assumed. If they amend it, update the file, keep
v1 in the revision history (it is the initial version, not a revision).

## 7. First commit

After validation, commit the setup on the current branch:
`git add INTENT.md SUPERVISOR.md JOURNAL.md CLAUDE.md DATA_MODEL.md` (as
applicable) with message `chore: intent-guard setup`. NOTE: this commit
touches only protocol artifacts, so the hook correctly SKIPS it — no
checkpoint fires on setup, and that is by design, not a failure. The
proof-of-life is the FIRST REAL COMMIT: tell the owner that the first commit
touching project code will produce a supervisor run (visible in
`.git/intent-guard/supervisor.log`) and, at the commit after it, a journal
entry bound to its hash. Remind them: each entry enters git history with the
NEXT commit — also by design.

## 8. Delivery declaration (dogfooding, spec F2)

Close by declaring what is REAL in this setup (all of it — files on disk, an
executable hook) and what is PLACEHOLDER (nothing, unless the hook could not
be installed — then say exactly that), plus the behavioral check: "make any
small commit — a journal entry bound to its hash must appear."
