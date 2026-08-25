#!/bin/sh
# intent-guard sentinel — spec F13 + F15. Runs on the Stop hook after each
# agent response.
#
# Three detectors, in order:
#   1. Commit debt (F15, mechanical): uncommitted work above a threshold
#      escalates a WORKING-TREE checkpoint.
#   2. Conversation debt (F13, mechanical): an unjudged interval above a
#      threshold forces escalation regardless of the sentinel's verdict —
#      it bounds both the unsupervised window and the sentinel's own cost.
#   3. Conversation drift (F13, LLM): judges the ACCUMULATED interval since
#      the last checkpoint — never single messages. Runs on a capable model
#      (CLI default unless overridden) and MAY investigate (journal, diff,
#      git log) before its still-binary verdict: silent OK or escalation.
#
# State lives in .git/intent-guard/ (spec C6 "or equivalent"): written only
# by this harness and the supervisor, never by the implementation agent.

set -u

[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

# Hook stdin carries the CURRENT session's transcript_path — the authoritative
# answer to "which conversation is this?". Guessing by newest-file-in-dir is
# wrong: the detached supervisor's own one-shot transcripts land in the same
# project directory and get mistaken for the conversation (observed live:
# recursive checkpoints judging the supervisor's own output).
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

# Persist the main session's transcript path for the post-commit hook (which
# gets no hook stdin of its own) and REGISTER it in the transcript list — an
# interval can cross a session pause (spec v2.0 F9), so the interval's
# conversation is composed from every session transcript since the marker.
TP_LIST="$STATE_DIR/transcript-paths"
if [ -n "$HOOK_TRANSCRIPT" ] && [ -f "$HOOK_TRANSCRIPT" ]; then
  printf '%s\n' "$HOOK_TRANSCRIPT" > "$STATE_DIR/transcript-path"
  grep -qxF "$HOOK_TRANSCRIPT" "$TP_LIST" 2>/dev/null || printf '%s\n' "$HOOK_TRANSCRIPT" >> "$TP_LIST"
fi

# Profile (spec v2.0): 'core' or 'hardened'; missing file = legacy install =
# hardened. The LLM sentinel (Annex H5) has its own toggle; missing = legacy
# = on. Mechanical debt counters (F13) run in BOTH profiles.
PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)
SENTINEL_LLM=$(cat "$STATE_DIR/sentinel" 2>/dev/null || echo on)

STATE_TS="$STATE_DIR/last-checkpoint"
STATE_SIZE="$STATE_DIR/last-transcript-size"
STATE_DEBT="$STATE_DIR/last-debt-fired"

# --- shared helpers (kept in sync with templates/post-commit.sh) -----------

ig_lock() {
  _n=0
  while ! mkdir "$STATE_DIR/lock" 2>/dev/null; do
    _n=$((_n + 1))
    [ "$_n" -gt 300 ] && rm -rf "$STATE_DIR/lock"   # stale lock (>5 min): break it
    sleep 1
  done
}
ig_unlock() { rmdir "$STATE_DIR/lock" 2>/dev/null || true; }

ig_sha256() {
  # Portable SHA-256 filter: sha256sum (Linux) -> shasum (macOS) -> openssl.
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{print $1}'
  else openssl dgst -sha256 | awk '{print $NF}'
  fi
}

ig_has_open_alerts() {
  [ -f "$STATE_DIR/alerts.json" ] && grep -qE '"status"[[:space:]]*:[[:space:]]*"open"' "$STATE_DIR/alerts.json"
}

ig_journal_precheck() {
  # F11b: verify the uncommitted window of JOURNAL.md — the part that existed
  # at the last supervised append must still be byte-identical (prefix check;
  # legitimate appends after it are fine).
  if [ ! -f "$STATE_DIR/journal.hash" ] || [ ! -f JOURNAL.md ]; then echo "PASS (no baseline yet)"; return; fi
  read -r _N _H < "$STATE_DIR/journal.hash"
  _CUR=$(wc -c < JOURNAL.md | tr -d ' ')
  if [ "$_CUR" -lt "$_N" ]; then
    echo "FAIL — JOURNAL.md shrank below the last supervised length ($_CUR < $_N bytes): existing entries were deleted (D5)"
    return
  fi
  _PH=$(head -c "$_N" JOURNAL.md | ig_sha256)
  if [ "$_PH" = "$_H" ]; then echo "PASS"
  else echo "FAIL — the first $_N bytes of JOURNAL.md no longer match the hash recorded at the last supervised append: existing content was rewritten (D5)"
  fi
}

ig_journal_hash_write() {
  [ -f JOURNAL.md ] || return 0
  printf '%s %s\n' "$(wc -c < JOURNAL.md | tr -d ' ')" \
    "$(ig_sha256 < JOURNAL.md)" > "$STATE_DIR/journal.hash"
}

ig_merge_alerts() {
  # $1 = checkpoint ref. Folds the supervisor's alerts-new.json (untrusted
  # LLM output) into alerts.json (harness-owned state) with IDs and status.
  _NEW="$STATE_DIR/alerts-new.json"
  [ -s "$_NEW" ] || { rm -f "$_NEW"; return 0; }
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$STATE_DIR/alerts.json" "$_NEW" "$1" <<'PYEOF'
import json, sys, os, datetime
state_p, new_p, ref = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    alerts = json.load(open(state_p)) if os.path.exists(state_p) else []
    assert isinstance(alerts, list)
except Exception:
    alerts = []
try:
    new = json.load(open(new_p))
    if isinstance(new, dict): new = [new]
    assert isinstance(new, list)
except Exception:
    new = [{"type": "D?", "question": open(new_p).read().strip()}]
n = max([int(str(a.get("id", "A0"))[1:]) for a in alerts
         if str(a.get("id", "")).startswith("A") and str(a.get("id"))[1:].isdigit()] + [0])
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
for item in new:
    n += 1
    q = item.get("question", item) if isinstance(item, dict) else item
    t = item.get("type", "D?") if isinstance(item, dict) else "D?"
    alerts.append({"id": "A%d" % n, "type": str(t), "question": str(q),
                   "status": "open", "raised": now, "checkpoint": ref, "resolution": None})
json.dump(alerts, open(state_p, "w"), indent=2, ensure_ascii=False)
PYEOF
  else
    echo "intent-guard: python3 missing — cannot fold alerts into state; gate NOT armed for this checkpoint" >&2
  fi
  rm -f "$_NEW"
}

ig_advance_boundary() {
  # $1 = checkpoint ref. Interval marker (spec C6): timestamp + message ID +
  # checkpoint ref. last-checkpoint keeps the bare timestamp for slicing.
  _TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  echo "$_TS" > "$STATE_TS"
  _MSGID=""
  [ -n "${TRANSCRIPT:-}" ] && [ -f "${TRANSCRIPT:-}" ] && \
    _MSGID=$(tail -1 "$TRANSCRIPT" | grep -o '"uuid"[ \t]*:[ \t]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
  printf '%s %s %s\n' "$_TS" "${_MSGID:-unknown}" "$1" > "$STATE_DIR/interval"
}

extract_slice() {
  # $1 = output file. Interval entries since the last checkpoint, COMPOSED
  # across all registered session transcripts (the interval can cross a
  # session pause — spec v2.0 F9), in registration order, capped.
  {
    { cat "$TP_LIST" 2>/dev/null; printf '%s\n' "$TRANSCRIPT"; } \
      | awk 'NF && !seen[$0]++' \
      | while IFS= read -r _f; do
          [ -f "$_f" ] || continue
          awk -v since="$SINCE" 'match($0, /"timestamp"[ \t]*:[ \t]*"/) {
              rest = substr($0, RSTART + RLENGTH);
              q = index(rest, "\"");
              if (q > 1 && substr(rest, 1, q - 1) >= since) print
            }' "$_f" 2>/dev/null
        done
  } | tail -c 200000 > "$1"
  # If the byte cap truncated, the first line may be cut mid-record — drop it.
  if [ "$(wc -c < "$1" | tr -d ' ')" -ge 200000 ]; then
    tail -n +2 "$1" > "$1.tmp" && mv "$1.tmp" "$1"
  fi
}

run_supervisor_detached() {
  # $1 = prompt, $2 = checkpoint ref. Lock is held across the run so
  # concurrent checkpoints serialize their journal/state writes (spec N5).
  (
    ig_lock
    INTENT_GUARD_SUPERVISOR=1 claude -p "$1" \
      ${INTENT_GUARD_MODEL:+--model "$INTENT_GUARD_MODEL"} \
      --allowed-tools "Read,Glob,Grep,Edit,Write,Bash(git *)" \
      --dangerously-skip-permissions \
      || echo "intent-guard: supervisor run failed for $2 (F12 covers the lost checkpoint)"
    ig_merge_alerts "$2"
    ig_journal_hash_write
    ig_unlock
  ) >> "$STATE_DIR/supervisor.log" 2>&1 </dev/null &
}

# --- gate on frozen state ---------------------------------------------------

if ig_has_open_alerts; then
  # Retry a debounced resolution validation first (a journal write that
  # landed inside the debounce window left a pending marker — without this
  # retry the resolutions would never be validated; observed live).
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

# Transcript selection (spec F9): hook stdin first, then the persisted path,
# then — legacy fallback only — the newest jsonl in the project's transcript
# directory (unreliable: may be a supervisor's own transcript).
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

# F11b precheck is an Annex H mechanism — hardened profile only.
if [ "$PROFILE" = "hardened" ]; then
  PRECHECK_NOTE="Journal integrity precheck (F11b, mechanical): $(ig_journal_precheck). If FAIL, raise a D5 alert."
else
  PRECHECK_NOTE="Core profile: no journal prefix precheck (Annex H not enabled)."
fi

# --- Detector 1: commit debt (spec v2.0 F13a, mechanical) -------------------
# Protocol artifacts are EXCLUDED from the debt: journal entries ride the
# next commit by design and must not inflate their own trigger.

THRESHOLD="${INTENT_GUARD_COMMIT_DEBT:-300}"
TRACKED=$(git diff HEAD --numstat -- . \
    ':(exclude)JOURNAL.md' ':(exclude)INTENT.md' ':(exclude)SUPERVISOR.md' ':(exclude)CLAUDE.md' ':(exclude)DATA_MODEL.md' 2>/dev/null \
  | awk '{s += $1 + $2} END {print s + 0}')
UNTRACKED=$(git ls-files --others --exclude-standard 2>/dev/null \
  | while IFS= read -r f; do
      case "$f" in (JOURNAL.md|INTENT.md|SUPERVISOR.md|CLAUDE.md|DATA_MODEL.md) continue ;; esac
      [ -f "$f" ] && wc -l < "$f"
    done \
  | awk '{s += $1} END {print s + 0}')
DEBT=$((TRACKED + UNTRACKED))
LAST_FIRED=$(cat "$STATE_DEBT" 2>/dev/null || echo 0)

if [ "$DEBT" -ge "$THRESHOLD" ] && [ "$DEBT" -ge $((LAST_FIRED + THRESHOLD)) ]; then
  NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  HEAD_HASH=$(git rev-parse HEAD)
  WT_SLICE="$STATE_DIR/interval-worktree.jsonl"
  if [ -n "$TRANSCRIPT" ]; then
    extract_slice "$WT_SLICE"
    CONV_NOTE="The conversation interval since the last checkpoint is at $WT_SLICE (JSONL, since $SINCE)."
  else
    CONV_NOTE="DEGRADED MODE (spec F9): no session transcript found — declare it; conversation-based judgment is limited."
  fi

  echo "intent-guard: commit debt at ~$DEBT changed lines (threshold $THRESHOLD) — working-tree checkpoint running in background; result lands in JOURNAL.md."
  run_supervisor_detached "Read SUPERVISOR.md in this project and apply the supervisor contract exactly, including its question-form alerts.
This is a WORKING-TREE CHECKPOINT (spec F15): ~$DEBT lines are uncommitted. Inputs: INTENT.md; JOURNAL.md; the uncommitted work (run: git diff HEAD, and git status --short for untracked files). $CONV_NOTE
$PRECHECK_NOTE
This is WORK IN FLIGHT: scaffolding, placeholders and mocks are legitimate here — judge the DIRECTION of the code against the intent and the honesty of what has been CLAIMED about it in the conversation, not its state of finish. D1 applies to direction; D4 only to claims already made.
Append exactly ONE entry to JOURNAL.md, marked 'Working-tree checkpoint (uncommitted)' with timestamp $NOW, referencing HEAD $HEAD_HASH. Never rewrite existing entries.
Your entry MUST include, as an alert, the stable-point question: '~$DEBT changed lines are uncommitted — is this a stable point to commit, or do we continue?'.
Write ALL alerts to the file $STATE_DIR/alerts-new.json as a JSON array of objects, each {\"type\": \"D1|D2|D3|D4|D5|F15\", \"question\": \"...\"} — the harness folds them into the alert gate (spec F14/C6).
Do not commit anything. Do not modify any file other than JOURNAL.md and $STATE_DIR/alerts-new.json." "worktree@$NOW"

  echo "$DEBT" > "$STATE_DEBT"
  ig_advance_boundary "worktree@$NOW"
  exit 0
fi

# --- Detector 2: conversation debt (spec F13, mechanical) -------------------

# F13 requires non-degraded F9: without real transcript access the sentinel
# would be judging syntheses produced by the supervised agent itself — so
# F13 DEACTIVATES here (it does not degrade — it switches off). Commit
# and commit-debt checkpoints above remain active.
[ -n "$TRANSCRIPT" ] || exit 0
SLICE="$STATE_DIR/interval.jsonl"
extract_slice "$SLICE"
[ -s "$SLICE" ] || exit 0

CONV_DEBT=$(wc -c < "$SLICE" | tr -d ' ')
CONV_THRESHOLD="${INTENT_GUARD_CONV_DEBT:-120000}"
REASON=""
if [ "$CONV_DEBT" -ge "$CONV_THRESHOLD" ]; then
  REASON="ESCALATE: conversation debt — $CONV_DEBT bytes of unjudged interval (threshold $CONV_THRESHOLD); escalation is mandatory regardless of drift verdict (spec F13)"
fi

# --- Detector 3: conversation drift (Annex H5, LLM — optional) --------------
# With the sentinel toggle off, only the mechanical debt thresholds above
# guard the interval (spec v2.0 core behavior).

[ -z "$REASON" ] && [ "$SENTINEL_LLM" != "on" ] && exit 0

if [ -z "$REASON" ]; then
  # Cheapness guard: skip until the transcript grew meaningfully (~3 KB).
  SIZE=$(wc -c < "$TRANSCRIPT" | tr -d ' ')
  LAST_SIZE=$(cat "$STATE_SIZE" 2>/dev/null || echo 0)
  [ "$SIZE" -lt $((LAST_SIZE + 3000)) ] && exit 0
  echo "$SIZE" > "$STATE_SIZE"

  VERDICT=$(INTENT_GUARD_SUPERVISOR=1 claude -p "You are a drift sentinel. You operate on incomplete data by construction — judge accordingly. Read INTENT.md in this project, then read the conversation interval at $SLICE (JSONL transcript lines). One question only: is the SUSTAINED direction of this interval still under the current intent? Free exploration and brief tangents are expected and fine — escalate only if a NEW direction persists across the interval, a hard constraint is being abandoned, or the discussion contradicts the intent. If the interval alone is not enough to decide, you MAY read JOURNAL.md and run git diff HEAD or git log to inform your judgment — investigate first, then decide; do not escalate out of uncertainty alone. Reply with EXACTLY one line and nothing else: either 'OK' or 'ESCALATE: <one-sentence reason>'." \
    ${INTENT_GUARD_SENTINEL_MODEL:+--model "$INTENT_GUARD_SENTINEL_MODEL"} \
    --allowed-tools "Read,Glob,Grep,Bash(git *)" \
    --dangerously-skip-permissions 2>/dev/null)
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
This is a CONVERSATIONAL CHECKPOINT (spec F13): there is NO diff — do NOT judge code, D1 or D4. Trigger: sentinel escalation — '$REASON'. The sentinel may be wrong; you have the full context, judge independently.
Inputs: INTENT.md; JOURNAL.md; the conversation interval at $ESC_SLICE (JSONL, since $SINCE). Focus: D2, D3, implicit decisions, open threads.
$PRECHECK_NOTE
Append exactly ONE entry to JOURNAL.md, marked 'Conversational checkpoint' with timestamp $NOW, referencing HEAD $HEAD_HASH. Never rewrite existing entries.
If and only if your entry contains alerts, write them to the file $STATE_DIR/alerts-new.json as a JSON array of objects, each {\"type\": \"D2|D3|D5\", \"question\": \"...\"} — the harness folds them into the alert gate (spec F14/C6). No alerts → do not create that file.
Do not commit anything. Do not modify any file other than JOURNAL.md and, if alerts exist, $STATE_DIR/alerts-new.json." "conversational@$NOW"

ig_advance_boundary "conversational@$NOW"
exit 0
