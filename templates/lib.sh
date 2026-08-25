#!/bin/sh
# intent-guard shared helpers — the single source of truth for logic used by
# both the plugin's bin/ scripts and the per-repo installed copies (fix for
# audit finding A2: two hand-synced copies had already diverged).
#
# Contract for callers: set STATE_DIR and cd to the repo root, then source
# this file. Installed per-repo copy: .git/intent-guard/lib.sh (placed by
# init and refreshed by upgrade).

# shellcheck disable=SC2034  # read by sourcing scripts for diagnostics
IG_LIB_VERSION="0.8.0"

ig_lock() {
  _n=0
  while ! mkdir "$STATE_DIR/lock" 2>/dev/null; do
    # Age-based stale break (audit C5): break only a lock older than 5
    # minutes — two waiters can no longer break a *fresh* lock simultaneously
    # just because they both counted the same number of iterations.
    if [ -n "$(find "$STATE_DIR" -maxdepth 1 -name lock -mmin +5 2>/dev/null)" ]; then
      rm -rf "$STATE_DIR/lock"
      continue
    fi
    _n=$((_n + 1))
    [ "$_n" -gt 600 ] && return 1   # never hang forever
    sleep 1
  done
  echo "$$" > "$STATE_DIR/lock/pid" 2>/dev/null || true
  return 0
}
ig_unlock() { rm -rf "$STATE_DIR/lock" 2>/dev/null || true; }

ig_sha256() {
  # Portable SHA-256 filter: sha256sum (Linux) -> shasum (macOS) -> openssl.
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{print $1}'
  else openssl dgst -sha256 | awk '{print $NF}'
  fi
}

ig_journal_precheck() {
  # Annex H1b: the part of JOURNAL.md that existed at the last supervised
  # append must still be byte-identical (prefix check; appends are fine).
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
    # FAIL CLOSED (audit B3): without python3 the alerts cannot be folded —
    # arm the gate with a fixed system alert instead of silently disarming.
    if [ ! -f "$STATE_DIR/alerts.json" ]; then
      cat > "$STATE_DIR/alerts.json" <<'JSONEOF'
[
  {
    "id": "A-sys",
    "type": "D5",
    "question": "python3 is missing on this machine, so the supervisor's alerts could not be recorded in state. Install python3, then re-run the last checkpoint from the owner's terminal (sh .git/hooks/post-commit).",
    "status": "open",
    "raised": "unknown",
    "checkpoint": "unknown",
    "resolution": null
  }
]
JSONEOF
    fi
    echo "intent-guard: python3 missing — armed a system alert instead of dropping the supervisor's alerts (fail closed)" >&2
  fi
  rm -f "$_NEW"
}

ig_compose_slice() {
  # $1 = since-timestamp, $2 = output file, $3 = optional extra transcript.
  # Composes the conversation interval across all registered session
  # transcripts (an interval can cross a session pause — spec F9), capped.
  _SINCE="$1"; _OUT="$2"; _EXTRA="${3:-}"
  {
    { cat "$STATE_DIR/transcript-paths" 2>/dev/null; \
      cat "$STATE_DIR/transcript-path" 2>/dev/null; \
      printf '%s\n' "$_EXTRA"; } \
      | awk 'NF && !seen[$0]++' \
      | while IFS= read -r _f; do
          [ -f "$_f" ] || continue
          awk -v since="$_SINCE" 'match($0, /"timestamp"[ \t]*:[ \t]*"/) {
              rest = substr($0, RSTART + RLENGTH);
              q = index(rest, "\"");
              if (q > 1 && substr(rest, 1, q - 1) >= since) print
            }' "$_f" 2>/dev/null
        done
  } | tail -c 200000 > "$_OUT"
  # If the byte cap truncated, the first line may be cut mid-record — drop it.
  if [ "$(wc -c < "$_OUT" | tr -d ' ')" -ge 200000 ]; then
    tail -n +2 "$_OUT" > "$_OUT.tmp" && mv "$_OUT.tmp" "$_OUT"
  fi
}
