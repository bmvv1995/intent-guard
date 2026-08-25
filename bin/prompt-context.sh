#!/bin/sh
# intent-guard prompt-context — spec F14(a). UserPromptSubmit hook: while
# open alerts exist in alerts.json (C6), inject them into the conversation so
# the supervisor's output becomes dialogue input and the agent must put the
# decision in front of the owner. Silent no-op otherwise.

set -u

[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

DIR="${CLAUDE_PROJECT_DIR:-$PWD}"
cd "$DIR" 2>/dev/null || exit 0
git rev-parse --git-dir >/dev/null 2>&1 || exit 0
STATE_DIR="$(git rev-parse --git-dir)/intent-guard"
ALERTS="$STATE_DIR/alerts.json"
{ [ -f "$ALERTS" ] && grep -qE '"status"[[:space:]]*:[[:space:]]*"open"' "$ALERTS"; } || exit 0

PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)
if [ "$PROFILE" = "hardened" ]; then
  FREEZE_NOTE="Construction tools are mechanically frozen."
else
  FREEZE_NOTE="Core profile: no mechanical freeze — the protocol requires YOU to stop construction until the owner decides; honor it."
fi
echo "intent-guard (spec F12/F14): the supervisor raised alert(s) the owner has not resolved. $FREEZE_NOTE Before anything else, present these alerts to the owner VERBATIM, as the questions they are, and ask for a decision on each (intent revision or flow correction):"
echo ""
if command -v python3 >/dev/null 2>&1; then
  python3 - "$ALERTS" 2>/dev/null <<'PYEOF' || cat "$ALERTS"
import json, sys
for a in json.load(open(sys.argv[1])):
    if a.get('status') == 'open':
        print('  [%s] (%s) %s' % (a.get('id'), a.get('type'), a.get('question')))
PYEOF
else
  cat "$ALERTS"
fi
echo ""
echo "After the owner decides: append the resolution(s) to JOURNAL.md referencing the alert IDs — validation then runs automatically (harness-triggered) and the freeze lifts once the supervisor confirms. Do not paraphrase the alerts, do not resolve them yourself, do not run the validator, and do not touch alerts.json or the state directory."
exit 0
