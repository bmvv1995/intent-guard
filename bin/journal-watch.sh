#!/bin/sh
# intent-guard journal-watch — spec F14. PostToolUse hook on Edit/Write:
# when the implementation agent writes to JOURNAL.md while alerts are open,
# the harness auto-launches the resolution validator — the deterministic
# trigger required by F14 ("the frozen party never lifts its own freeze";
# the agent only records the owner's decision, the harness reacts to the
# write itself, not to the agent remembering to ask for validation).
#
# Debounced: successive journal writes within 60s trigger one validation.

set -u

[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

DIR="${CLAUDE_PROJECT_DIR:-$PWD}"
cd "$DIR" 2>/dev/null || exit 0
git rev-parse --git-dir >/dev/null 2>&1 || exit 0
STATE_DIR="$(git rev-parse --git-dir)/intent-guard"
ALERTS="$STATE_DIR/alerts.json"
{ [ -f "$ALERTS" ] && grep -qE '"status"[[:space:]]*:[[:space:]]*"open"' "$ALERTS"; } || exit 0

INPUT=$(cat 2>/dev/null || true)
FILEPATH=$(printf '%s' "$INPUT" | grep -o '"file_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
case "$FILEPATH" in
  *JOURNAL.md) ;;
  *) exit 0 ;;
esac

# Debounce: at most one validation launch per 60 seconds. A debounced
# trigger is NOT dropped — it leaves a pending marker that the sentinel
# retries on the next turn (observed live: the resolution write landed
# inside the debounce window of a premature validation and was never
# validated — the loop waited on a result that could not arrive).
STAMP="$STATE_DIR/validation.debounce"
NOW=$(date +%s)
LAST=$(cat "$STAMP" 2>/dev/null || echo 0)
if [ $((NOW - LAST)) -lt 60 ]; then
  : > "$STATE_DIR/validation.pending"
  exit 0
fi
echo "$NOW" > "$STAMP"
rm -f "$STATE_DIR/validation.pending"

VAL="$STATE_DIR/validate.sh"
[ -f "$VAL" ] || VAL="$(dirname "$0")/../templates/validate-resolution.sh"
[ -f "$VAL" ] || exit 0

echo "intent-guard: journal write with open alert(s) detected — resolution validation launched automatically (spec F14)."
( sh "$VAL" ) >> "$STATE_DIR/validation-run.log" 2>&1 </dev/null &
exit 0
