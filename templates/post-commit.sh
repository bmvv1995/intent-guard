#!/bin/sh
# intent-guard post-commit hook — runs the supervisor checkpoint.
# Installed by /intent-guard:init; refreshed by /intent-guard:upgrade.
#
# PROHIBITION: this hook must NEVER commit anything — a commit from
# post-commit would re-trigger the hook forever. It only APPENDS to
# JOURNAL.md, in the working tree. The journal entry for commit N therefore
# enters git history with commit N+1 — by design, not a bug.
#
# The supervisor runs DETACHED: post-commit executes synchronously inside
# `git commit`, so an inline run would put the supervisor's latency inside
# the agent's tool call. A failed detached run is covered by lost-checkpoint
# detection. This hook must never block or fail the commit.

set -u

# Re-entry guard: the supervisor's own session must not trigger a nested checkpoint.
[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$REPO_ROOT" || exit 0
[ -f INTENT.md ] || exit 0
[ -f SUPERVISOR.md ] || exit 0

COMMIT_HASH=$(git rev-parse HEAD)

# Skip merge commits and commits touching only protocol artifacts
# (journal-riding commits, intent revisions) — exempt from coverage checks too.
if [ "$(git rev-list --no-walk --merges HEAD | wc -l)" -gt 0 ]; then exit 0; fi
NON_PROTOCOL=$(git diff-tree --root --no-commit-id --name-only -r HEAD \
  | grep -v -E '^(JOURNAL\.md|INTENT\.md|SUPERVISOR\.md|CLAUDE\.md|DATA_MODEL\.md)$' | head -1)
[ -z "$NON_PROTOCOL" ] && exit 0

if ! command -v claude >/dev/null 2>&1; then
  echo "intent-guard: claude CLI not found — checkpoint skipped; it will be reported as lost at the next successful checkpoint."
  exit 0
fi

STATE_DIR="$(git rev-parse --git-dir)/intent-guard"
mkdir -p "$STATE_DIR"
TRIGGER="${INTENT_GUARD_TRIGGER:-hook}"
PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)

# Shared helpers — installed by init/upgrade next to the state.
if [ -f "$STATE_DIR/lib.sh" ]; then
  # shellcheck source=lib.sh
  . "$STATE_DIR/lib.sh"
else
  echo "intent-guard: $STATE_DIR/lib.sh is missing — checkpoint skipped. Run the upgrade from the owner's terminal: sh <plugin>/bin/upgrade.sh (the lost checkpoint will be reported at the next successful run)."
  exit 0
fi

# Amend detection (audit D1): amending is routine history rewriting — the
# hook acknowledges the replaced hash mechanically so the reverse history
# witness does not raise D5 for it, and tells the supervisor what happened.
AMEND_NOTE=""
if git reflog -1 --format=%gs 2>/dev/null | grep -q "^commit (amend)"; then
  _OLD=$(git rev-parse -q --verify 'HEAD@{1}' 2>/dev/null || echo "")
  if [ -n "$_OLD" ]; then
    grep -qxF "$_OLD" "$STATE_DIR/acknowledged" 2>/dev/null || printf '%s\n' "$_OLD" >> "$STATE_DIR/acknowledged"
    AMEND_NOTE="NOTE: this commit is an AMEND — it replaced $_OLD (already acknowledged in state; do not raise D5 for that ref, treat prior journal references to it as superseded by $COMMIT_HASH)."
  fi
fi

# Compose the interval's conversation slice from the transcripts registered
# by the session hooks; fall back to newest-file guessing only if nothing was
# registered (that guess can pick a supervisor's own transcript).
SINCE=$(cat "$STATE_DIR/last-checkpoint" 2>/dev/null || echo "0")
# Per-commit slice path (audit F4): a fixed name is recomposed by the next
# commit while the previous detached supervisor still reads it — the lock
# serializes runs, not files. Old slices are pruned after a week.
SLICE="$STATE_DIR/interval-commit-$COMMIT_HASH.jsonl"
find "$STATE_DIR" -maxdepth 1 -name 'interval-commit-*.jsonl' -mtime +7 -delete 2>/dev/null || true
FALLBACK=""
if [ ! -s "$STATE_DIR/transcript-paths" ] && [ ! -f "$STATE_DIR/transcript-path" ]; then
  ENC=$(printf '%s' "$REPO_ROOT" | sed 's|[/._ ]|-|g')
  FALLBACK=$(ls -t "$HOME/.claude/projects/$ENC"/*.jsonl 2>/dev/null | head -1)
fi
ig_compose_slice "$SINCE" "$SLICE" "$FALLBACK"

if [ -s "$SLICE" ]; then
  TRANSCRIPT_NOTE="The conversation interval since the last checkpoint ($SINCE) is at: $SLICE (JSONL, composed across session transcripts)."
else
  TRANSCRIPT_NOTE="DEGRADED MODE: no conversation content was found for this interval — declare this in the journal entry; conversation-based detection (D2, D3, implicit decisions, open threads) is limited."
fi

if [ "$PROFILE" = "hardened" ]; then
  PRECHECK_RESULT=$(ig_journal_precheck)
  PRECHECK_NOTE="Journal integrity precheck (mechanical): $PRECHECK_RESULT. If FAIL, raise a D5 alert."
else
  PRECHECK_RESULT="PASS (core)"
  PRECHECK_NOTE="Core profile: no journal prefix precheck (hardening not enabled)."
fi

PREV_COMMIT_DATE=$(git log -2 --format=%cI | tail -1)

# --- detached supervisor run ------------------------------------------------

echo "intent-guard: supervisor checkpoint for $COMMIT_HASH launched in background (log: $STATE_DIR/supervisor.log)."
(
  trap '' HUP TERM
  ig_lock || exit 0
  _RUN_OK=1
  INTENT_GUARD_SUPERVISOR=1 claude -p "Read SUPERVISOR.md in this project and apply the supervisor contract exactly, including its silence rule and question-form alerts.
Inputs: INTENT.md; the interval diff (run: git diff HEAD~1..HEAD — if HEAD~1 does not exist, use git show HEAD); JOURNAL.md; the conversation interval. $TRANSCRIPT_NOTE
The interval starts at the previous commit ($PREV_COMMIT_DATE). Current commit: $COMMIT_HASH. Trigger mode: $TRIGGER — if 'manual', declare the degraded trigger in the entry. $AMEND_NOTE
$PRECHECK_NOTE
For checkpoint coverage, consult $STATE_DIR/acknowledged (if present): refs listed there were already reported and resolved — do not re-raise them.
Append exactly ONE journal entry to JOURNAL.md, bound to $COMMIT_HASH. Never rewrite existing entries.
If and only if your entry contains alerts, write them to the file $STATE_DIR/alerts-new.json as a JSON array of objects, each {\"type\": \"...\", \"question\": \"...\"}. No alerts → do not create that file.
Do not commit anything. Do not modify any file other than JOURNAL.md and, if alerts exist, $STATE_DIR/alerts-new.json." \
    ${INTENT_GUARD_MODEL:+--model "$INTENT_GUARD_MODEL"} \
    --permission-mode dontAsk \
    --allowed-tools "Read,Glob,Grep,Edit(JOURNAL.md),Write(JOURNAL.md),Write(.git/intent-guard/alerts-new.json),Bash(git diff:*),Bash(git show:*),Bash(git log:*),Bash(git status:*)" \
    || { _RUN_OK=0; echo "intent-guard: supervisor run failed — checkpoint lost; it will be reported at the next successful checkpoint."; }
  ig_merge_alerts "$COMMIT_HASH"
  # Re-baseline the journal witness ONLY on a clean run (audit F2): a failed
  # run over a tampered prefix must NOT overwrite the hash, or the tamper
  # would silently pass at the next checkpoint.
  if [ "$_RUN_OK" = 1 ] && [ "${PRECHECK_RESULT#FAIL}" = "$PRECHECK_RESULT" ]; then
    ig_journal_hash_write
  fi
  ig_unlock
) >> "$STATE_DIR/supervisor.log" 2>&1 </dev/null &

# Advance the sentinel's interval boundary (the window restarts at every
# checkpoint) and reset the commit-debt trigger (the commit paid the debt).
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "$TS" > "$STATE_DIR/last-checkpoint"
MSGID=""
TRANSCRIPT=$(cat "$STATE_DIR/transcript-path" 2>/dev/null || echo "")
[ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ] && \
  MSGID=$(tail -1 "$TRANSCRIPT" | grep -o '"uuid"[ \t]*:[ \t]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
printf '%s %s %s\n' "$TS" "${MSGID:-unknown}" "$COMMIT_HASH" > "$STATE_DIR/interval"
rm -f "$STATE_DIR/last-debt-fired"

exit 0
