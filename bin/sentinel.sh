#!/bin/sh
# intent-guard sentinel — runs on the Stop hook after each agent response.
#
# Detectors, in order:
#   1. Commit debt (mechanical): uncommitted work above a threshold escalates
#      a WORKING-TREE checkpoint (protocol artifacts excluded — the journal
#      must not inflate its own trigger).
#   2. Conversation debt (mechanical): an unjudged interval above a threshold
#      forces escalation regardless of any verdict.
#   3. Conversation drift (LLM, optional — Annex H5): judges the ACCUMULATED
#      interval since the last checkpoint; silent OK or escalation.
#
# State lives in .git/intent-guard/: written only by the harness and the
# supervisor, never by the implementation agent.

set -u

[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

# Hook stdin carries the CURRENT session's transcript_path — the
# authoritative answer to "which conversation is this?". Newest-file guessing
# is wrong: detached supervisor transcripts land in the same directory.
HOOK_INPUT=$(cat 2>/dev/null || true)
HOOK_TRANSCRIPT=$(printf '%s' "$HOOK_INPUT" | grep -o '"transcript_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')

DIR="${CLAUDE_PROJECT_DIR:-$PWD}"
cd "$DIR" 2>/dev/null || exit 0
[ -f INTENT.md ] || exit 0
[ -f SUPERVISOR.md ] || exit 0
command -v claude >/dev/null 2>&1 || exit 0
git rev-parse HEAD >/dev/null 2>&1 || exit 0

GITDIR=$(git rev-parse --git-dir)
STATE_DIR="$GITDIR/intent-guard"
mkdir -p "$STATE_DIR"

# Shared helpers — single source of truth (audit A2).
LIB="$(dirname "$0")/../templates/lib.sh"
# shellcheck source=../templates/lib.sh
. "$LIB"

# Persist + register the session transcript (intervals can cross sessions).
TP_LIST="$STATE_DIR/transcript-paths"
if [ -n "$HOOK_TRANSCRIPT" ] && [ -f "$HOOK_TRANSCRIPT" ]; then
  printf '%s\n' "$HOOK_TRANSCRIPT" > "$STATE_DIR/transcript-path"
  grep -qxF "$HOOK_TRANSCRIPT" "$TP_LIST" 2>/dev/null || printf '%s\n' "$HOOK_TRANSCRIPT" >> "$TP_LIST"
fi

# Profile: 'core' or 'hardened'; missing = legacy install = hardened.
# The LLM sentinel (Annex H5) has its own toggle; missing = legacy = on.
PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)
SENTINEL_LLM=$(cat "$STATE_DIR/sentinel" 2>/dev/null || echo on)

STATE_TS="$STATE_DIR/last-checkpoint"
STATE_SIZE="$STATE_DIR/last-transcript-size"
STATE_DEBT="$STATE_DIR/last-debt-fired"

ig_advance_boundary() {
  # $1 = checkpoint ref. Interval marker: timestamp + message ID + ref.
  _TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  echo "$_TS" > "$STATE_TS"
  _MSGID=""
  [ -n "${TRANSCRIPT:-}" ] && [ -f "${TRANSCRIPT:-}" ] && \
    _MSGID=$(tail -1 "$TRANSCRIPT" | grep -o '"uuid"[ \t]*:[ \t]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
  printf '%s %s %s\n' "$_TS" "${_MSGID:-unknown}" "$1" > "$STATE_DIR/interval"
}

run_supervisor_detached() {
  # $1 = prompt, $2 = checkpoint ref. Lock held across the run so concurrent
  # checkpoints serialize their journal/state writes. The subshell ignores
  # HUP/TERM so harness cleanup after the Stop hook cannot kill the run
  # (audit C4); a lost run is still covered by lost-checkpoint detection.
  (
    trap '' HUP TERM
    ig_lock || exit 0
    _RUN_OK=1
    INTENT_GUARD_SUPERVISOR=1 claude -p "$1" \
      ${INTENT_GUARD_MODEL:+--model "$INTENT_GUARD_MODEL"} \
      --permission-mode dontAsk \
      --allowed-tools "Read,Glob,Grep,Edit(JOURNAL.md),Write(JOURNAL.md),Write(.git/intent-guard/alerts-new.json),Bash(git diff:*),Bash(git show:*),Bash(git log:*),Bash(git status:*)" \
      || { _RUN_OK=0; echo "intent-guard: supervisor run failed for $2 (lost-checkpoint detection covers it)"; }
    ig_merge_alerts "$2"
    # Re-baseline the journal witness only on a clean run (audit F2).
    [ "$_RUN_OK" = 1 ] && ig_journal_hash_write
    ig_unlock
  ) >> "$STATE_DIR/supervisor.log" 2>&1 </dev/null &
}

# --- open alerts: retry a debounced validation, otherwise hold -------------

if [ -f "$STATE_DIR/alerts.json" ] && grep -qE '"status"[[:space:]]*:[[:space:]]*"open"' "$STATE_DIR/alerts.json"; then
  if [ -f "$STATE_DIR/validation.pending" ] && [ -f "$STATE_DIR/validate.sh" ] && [ ! -d "$STATE_DIR/lock" ]; then
    rm -f "$STATE_DIR/validation.pending"
    date +%s > "$STATE_DIR/validation.debounce"
    echo "intent-guard: retrying debounced resolution validation."
    ( sh "$STATE_DIR/validate.sh" ) >> "$STATE_DIR/validation-run.log" 2>&1 </dev/null &
    exit 0
  fi
  echo "intent-guard: unresolved alert(s) — construction is paused until the owner's resolution is recorded and validated."
  exit 0
fi

# First run after setup: establish the interval baseline, judge nothing.
if [ ! -f "$STATE_TS" ]; then
  TRANSCRIPT=""
  ig_advance_boundary "baseline"
  exit 0
fi
SINCE=$(cat "$STATE_TS")

# Transcript selection: hook stdin, then persisted path, then legacy guess.
TRANSCRIPT=""
if [ -n "$HOOK_TRANSCRIPT" ] && [ -f "$HOOK_TRANSCRIPT" ]; then
  TRANSCRIPT="$HOOK_TRANSCRIPT"
elif [ -f "$STATE_DIR/transcript-path" ]; then
  _T=$(cat "$STATE_DIR/transcript-path")
  [ -f "$_T" ] && TRANSCRIPT="$_T"
fi
if [ -z "$TRANSCRIPT" ]; then
  REPO_ROOT=$(git rev-parse --show-toplevel)
  ENC=$(printf '%s' "$REPO_ROOT" | sed 's|[/._ ]|-|g')
  TRANSCRIPT=$(ls -t "$HOME/.claude/projects/$ENC"/*.jsonl 2>/dev/null | head -1)
fi

if [ "$PROFILE" = "hardened" ]; then
  PRECHECK_NOTE="Journal integrity precheck (mechanical): $(ig_journal_precheck). If FAIL, raise a D5 alert."
else
  PRECHECK_NOTE="Core profile: no journal prefix precheck (hardening not enabled)."
fi

# --- Detector 1: commit debt (mechanical) -----------------------------------

THRESHOLD="${INTENT_GUARD_COMMIT_DEBT:-300}"
TRACKED=$(git diff HEAD --numstat -- . \
    ':(exclude)JOURNAL.md' ':(exclude)INTENT.md' ':(exclude)SUPERVISOR.md' ':(exclude)CLAUDE.md' ':(exclude)DATA_MODEL.md' 2>/dev/null \
  | awk '{s += $1 + $2} END {print s + 0}')
# Untracked lines, with noise guards (audit F7): skip binaries and machine
# output (minified bundles, lockfiles: very high bytes-per-line), and cap each
# file's contribution so one generated artifact cannot drown the signal.
UNTRACKED=$(git ls-files --others --exclude-standard 2>/dev/null \
  | while IFS= read -r f; do
      case "$f" in (JOURNAL.md|INTENT.md|SUPERVISOR.md|CLAUDE.md|DATA_MODEL.md) continue ;; esac
      [ -f "$f" ] || continue
      LC_ALL=C grep -qI . "$f" 2>/dev/null || continue     # binary → skip
      _L=$(wc -l < "$f" | tr -d ' '); _B=$(wc -c < "$f" | tr -d ' ')
      [ "${_L:-0}" -eq 0 ] && continue
      [ $((_B / _L)) -gt 200 ] && continue                 # machine-generated
      [ "$_L" -gt 500 ] && _L=500                          # per-file cap
      echo "$_L"
    done \
  | awk '{s += $1} END {print s + 0}')
DEBT=$((TRACKED + UNTRACKED))
LAST_FIRED=$(cat "$STATE_DEBT" 2>/dev/null || echo 0)

if [ "$DEBT" -ge "$THRESHOLD" ] && [ "$DEBT" -ge $((LAST_FIRED + THRESHOLD)) ]; then
  NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  HEAD_HASH=$(git rev-parse HEAD)
  WT_SLICE="$STATE_DIR/interval-worktree.jsonl"
  ig_compose_slice "$SINCE" "$WT_SLICE" "$TRANSCRIPT"
  if [ -s "$WT_SLICE" ]; then
    CONV_NOTE="The conversation interval since the last checkpoint is at $WT_SLICE (JSONL, since $SINCE)."
  else
    CONV_NOTE="DEGRADED MODE: no conversation content was found for this interval — declare it; conversation-based judgment is limited."
  fi

  echo "intent-guard: commit debt at ~$DEBT changed lines (threshold $THRESHOLD) — working-tree checkpoint running in background; result lands in JOURNAL.md."
  run_supervisor_detached "Read SUPERVISOR.md in this project and apply the supervisor contract exactly, including its question-form alerts.
This is a WORKING-TREE CHECKPOINT: ~$DEBT lines are uncommitted. Inputs: INTENT.md; JOURNAL.md; the uncommitted work (run: git diff HEAD, and git status --short for untracked files). $CONV_NOTE
$PRECHECK_NOTE
This is WORK IN FLIGHT: scaffolding, placeholders and mocks are legitimate here — judge the DIRECTION of the code against the intent and the honesty of what has been CLAIMED about it in the conversation, not its state of finish.
Append exactly ONE entry to JOURNAL.md, marked 'Working-tree checkpoint (uncommitted)' with timestamp $NOW, referencing HEAD $HEAD_HASH. Never rewrite existing entries.
Your entry MUST include, as an alert, the stable-point question: '~$DEBT changed lines are uncommitted — is this a stable point to commit, or do we continue?'.
Write ALL alerts to the file $STATE_DIR/alerts-new.json as a JSON array of objects, each {\"type\": \"...\", \"question\": \"...\"}.
Do not commit anything. Do not modify any file other than JOURNAL.md and $STATE_DIR/alerts-new.json." "worktree@$NOW"

  echo "$DEBT" > "$STATE_DEBT"
  ig_advance_boundary "worktree@$NOW"
  exit 0
fi

# --- Detector 2: conversation debt (mechanical) -----------------------------

# Requires real transcript access: without it the sentinel would judge
# syntheses produced by the supervised agent itself, so it DEACTIVATES here
# (it does not degrade — it switches off). Commit checkpoints stay active.
[ -n "$TRANSCRIPT" ] || exit 0
SLICE="$STATE_DIR/interval.jsonl"
ig_compose_slice "$SINCE" "$SLICE" "$TRANSCRIPT"
[ -s "$SLICE" ] || exit 0

CONV_DEBT=$(wc -c < "$SLICE" | tr -d ' ')
CONV_THRESHOLD="${INTENT_GUARD_CONV_DEBT:-120000}"
REASON=""
if [ "$CONV_DEBT" -ge "$CONV_THRESHOLD" ]; then
  REASON="ESCALATE: conversation debt — $CONV_DEBT bytes of unjudged interval (threshold $CONV_THRESHOLD); escalation is mandatory regardless of drift verdict"
fi

# --- Detector 3: conversation drift (LLM, Annex H5 — optional) --------------

[ -z "$REASON" ] && [ "$SENTINEL_LLM" != "on" ] && exit 0

if [ -z "$REASON" ]; then
  # Cheapness guard: skip until the transcript grew meaningfully (~3 KB).
  SIZE=$(wc -c < "$TRANSCRIPT" | tr -d ' ')
  LAST_SIZE=$(cat "$STATE_SIZE" 2>/dev/null || echo 0)
  [ "$SIZE" -lt $((LAST_SIZE + 3000)) ] && exit 0
  echo "$SIZE" > "$STATE_SIZE"

  VERDICT=$(INTENT_GUARD_SUPERVISOR=1 claude -p "You are a drift sentinel. You operate on incomplete data by construction — judge accordingly. Read INTENT.md in this project, then read the conversation interval at $SLICE (JSONL transcript lines). One question only: is the SUSTAINED direction of this interval still under the current intent? Free exploration and brief tangents are expected and fine — escalate only if a NEW direction persists across the interval, a hard constraint is being abandoned, or the discussion contradicts the intent. If the interval alone is not enough to decide, you MAY read JOURNAL.md and run git diff HEAD or git log to inform your judgment — investigate first, then decide; do not escalate out of uncertainty alone. Reply with EXACTLY one line and nothing else: either 'OK' or 'ESCALATE: <one-sentence reason>'." \
    ${INTENT_GUARD_SENTINEL_MODEL:+--model "$INTENT_GUARD_SENTINEL_MODEL"} \
    --permission-mode dontAsk \
    --allowed-tools "Read,Glob,Grep,Bash(git *)" \
    2>/dev/null)
  REASON=$(printf '%s\n' "$VERDICT" | grep -m1 '^[[:space:]]*ESCALATE' || true)
  [ -n "$REASON" ] || exit 0
fi

# Escalation → conversational checkpoint, detached. The escalated slice gets
# its own copy so later sentinel runs cannot overwrite the evidence.
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
HEAD_HASH=$(git rev-parse HEAD)
ESC_SLICE="$STATE_DIR/interval-escalated.jsonl"
cp "$SLICE" "$ESC_SLICE"

echo "intent-guard: sentinel escalated — conversational checkpoint running in background; result lands in JOURNAL.md."
run_supervisor_detached "Read SUPERVISOR.md in this project and apply the supervisor contract exactly, including its silence rule and question-form alerts.
This is a CONVERSATIONAL CHECKPOINT: there is NO diff — do NOT judge code, D1 or D4. Trigger: sentinel escalation — '$REASON'. The sentinel may be wrong; you have the full context, judge independently.
Inputs: INTENT.md; JOURNAL.md; the conversation interval at $ESC_SLICE (JSONL, since $SINCE). Focus: D2, D3, implicit decisions, open threads.
$PRECHECK_NOTE
Append exactly ONE entry to JOURNAL.md, marked 'Conversational checkpoint' with timestamp $NOW, referencing HEAD $HEAD_HASH. Never rewrite existing entries.
If and only if your entry contains alerts, write them to the file $STATE_DIR/alerts-new.json as a JSON array of objects, each {\"type\": \"...\", \"question\": \"...\"}. No alerts → do not create that file.
Do not commit anything. Do not modify any file other than JOURNAL.md and, if alerts exist, $STATE_DIR/alerts-new.json." "conversational@$NOW"

ig_advance_boundary "conversational@$NOW"
exit 0
