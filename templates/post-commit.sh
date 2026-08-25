#!/bin/sh
# intent-guard post-commit hook — runs the supervisor checkpoint (spec F10/H6).
# Installed by /intent-guard:init. Self-contained: does not depend on the
# plugin's installation path.
#
# PROHIBITION: this hook must NEVER commit anything — a commit from post-commit
# would re-trigger the hook forever. It only APPENDS to JOURNAL.md, in the
# working tree. The journal entry for commit N therefore enters git history
# with commit N+1 — by design, not a bug.
#
# The supervisor runs DETACHED: post-commit executes synchronously inside
# `git commit`, so an inline run would put the supervisor's latency inside the
# agent's tool call. A failed detached run is covered by F12 (lost-checkpoint
# detection). This hook must never block or fail the commit.

set -u

# Re-entry guard: the supervisor's own session must not trigger a nested checkpoint.
[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$REPO_ROOT" || exit 0
[ -f INTENT.md ] || exit 0
[ -f SUPERVISOR.md ] || exit 0

COMMIT_HASH=$(git rev-parse HEAD)

# Skip merge commits and commits touching only protocol artifacts
# (journal-riding commits, intent revisions) — exempt from F12 as well.
if [ "$(git rev-list --no-walk --merges HEAD | wc -l)" -gt 0 ]; then exit 0; fi
NON_PROTOCOL=$(git diff-tree --root --no-commit-id --name-only -r HEAD \
  | grep -v -E '^(JOURNAL\.md|INTENT\.md|SUPERVISOR\.md|CLAUDE\.md|DATA_MODEL\.md)$' | head -1)
[ -z "$NON_PROTOCOL" ] && exit 0

if ! command -v claude >/dev/null 2>&1; then
  echo "intent-guard: claude CLI not found — checkpoint skipped; it will be reported as lost at the next successful checkpoint (F12)."
  exit 0
fi

STATE_DIR="$(git rev-parse --git-dir)/intent-guard"
mkdir -p "$STATE_DIR"
TRIGGER="${INTENT_GUARD_TRIGGER:-hook}"
# Profile (spec v2.0): 'core' or 'hardened'; missing = legacy = hardened.
PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)

# --- shared helpers (kept in sync with the plugin's bin/sentinel.sh) --------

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

ig_journal_precheck() {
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

# --- locate transcript (spec F9) --------------------------------------------

# Compose the interval's conversation slice (spec v2.0 F9): all transcripts
# registered by the session hooks since the interval marker — an interval can
# cross a session pause. Fall back to newest-file guessing only if nothing was
# registered (that guess can pick a supervisor's own transcript).
TP_LIST="$STATE_DIR/transcript-paths"
SINCE=$(cat "$STATE_DIR/last-checkpoint" 2>/dev/null || echo "0")
SLICE="$STATE_DIR/interval-commit.jsonl"
FALLBACK=""
if [ ! -s "$TP_LIST" ] && [ ! -f "$STATE_DIR/transcript-path" ]; then
  ENC=$(printf '%s' "$REPO_ROOT" | sed 's|[/._ ]|-|g')
  FALLBACK=$(ls -t "$HOME/.claude/projects/$ENC"/*.jsonl 2>/dev/null | head -1)
fi
{
  { cat "$TP_LIST" 2>/dev/null; cat "$STATE_DIR/transcript-path" 2>/dev/null; printf '%s\n' "$FALLBACK"; } \
    | awk 'NF && !seen[$0]++' \
    | while IFS= read -r _f; do
        [ -f "$_f" ] || continue
        awk -v since="$SINCE" 'match($0, /"timestamp"[ \t]*:[ \t]*"/) {
            rest = substr($0, RSTART + RLENGTH);
            q = index(rest, "\"");
            if (q > 1 && substr(rest, 1, q - 1) >= since) print
          }' "$_f" 2>/dev/null
      done
} | tail -c 200000 > "$SLICE"
# If the byte cap truncated, the first line may be cut mid-record — drop it.
if [ "$(wc -c < "$SLICE" | tr -d ' ')" -ge 200000 ]; then
  tail -n +2 "$SLICE" > "$SLICE.tmp" && mv "$SLICE.tmp" "$SLICE"
fi

if [ -s "$SLICE" ]; then
  TRANSCRIPT_NOTE="The conversation interval since the last checkpoint ($SINCE) is at: $SLICE (JSONL, composed across session transcripts)."
else
  TRANSCRIPT_NOTE="DEGRADED MODE (spec F9): no conversation content was found for this interval — declare this in the journal entry; conversation-based detection (D2, D3, implicit decisions, open threads) is limited."
fi

if [ "$PROFILE" = "hardened" ]; then
  PRECHECK_NOTE="Journal integrity precheck (F11b, mechanical): $(ig_journal_precheck). If FAIL, raise a D5 alert."
else
  PRECHECK_NOTE="Core profile: no journal prefix precheck (Annex H not enabled)."
fi

PREV_COMMIT_DATE=$(git log -2 --format=%cI | tail -1)

# --- detached supervisor run ------------------------------------------------

echo "intent-guard: supervisor checkpoint for $COMMIT_HASH launched in background (log: $STATE_DIR/supervisor.log)."
(
  ig_lock
  INTENT_GUARD_SUPERVISOR=1 claude -p "Read SUPERVISOR.md in this project and apply the supervisor contract exactly, including its silence rule and question-form alerts.
Inputs: INTENT.md; the interval diff (run: git diff HEAD~1..HEAD — if HEAD~1 does not exist, use git show HEAD); JOURNAL.md; the conversation interval. $TRANSCRIPT_NOTE
The interval starts at the previous commit ($PREV_COMMIT_DATE). Current commit: $COMMIT_HASH. Trigger mode: $TRIGGER — if 'manual', declare the degraded trigger (spec F10) in the entry.
$PRECHECK_NOTE
For checkpoint coverage, consult $STATE_DIR/acknowledged (if present): refs listed there were already reported and resolved — do not re-raise them.
Append exactly ONE journal entry to JOURNAL.md, bound to $COMMIT_HASH. Never rewrite existing entries.
If and only if your entry contains alerts, write them to the file $STATE_DIR/alerts-new.json as a JSON array of objects, each {\"type\": \"D1|D2|D3|D4|D5\", \"question\": \"...\"} — the harness folds them into the alert gate (spec F14/C6). No alerts → do not create that file.
Do not commit anything. Do not modify any file other than JOURNAL.md and, if alerts exist, $STATE_DIR/alerts-new.json." \
    ${INTENT_GUARD_MODEL:+--model "$INTENT_GUARD_MODEL"} \
    --allowed-tools "Read,Glob,Grep,Edit,Write,Bash(git *)" \
    --dangerously-skip-permissions \
    || echo "intent-guard: supervisor run failed — checkpoint lost; it will be reported at the next successful checkpoint (F12)."
  ig_merge_alerts "$COMMIT_HASH"
  ig_journal_hash_write
  ig_unlock
) >> "$STATE_DIR/supervisor.log" 2>&1 </dev/null &

# Advance the sentinel's interval boundary (spec F13/C6 — the window restarts
# at every checkpoint) and reset the commit-debt trigger (spec F15).
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "$TS" > "$STATE_DIR/last-checkpoint"
MSGID=""
TRANSCRIPT=$(cat "$STATE_DIR/transcript-path" 2>/dev/null || echo "")
[ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ] && \
  MSGID=$(tail -1 "$TRANSCRIPT" | grep -o '"uuid"[ \t]*:[ \t]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
printf '%s %s %s\n' "$TS" "${MSGID:-unknown}" "$COMMIT_HASH" > "$STATE_DIR/interval"
rm -f "$STATE_DIR/last-debt-fired"

exit 0
