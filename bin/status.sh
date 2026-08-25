#!/bin/sh
# intent-guard status — read-only diagnostic (audit D2). Harness code: the
# implementation agent may run it (the command references no protected paths),
# and it only reads. Prints everything a non-code-reading owner needs to know
# about the protocol's health in this project.

set -u

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "not a git repository"; exit 1; }
cd "$REPO_ROOT" || exit 1
GITDIR=$(git rev-parse --git-dir)
STATE_DIR="$GITDIR/intent-guard"

echo "intent-guard status — $REPO_ROOT"
echo ""

if [ ! -f INTENT.md ]; then
  echo "protocol: NOT INITIALIZED (no INTENT.md) — run /intent-guard:init"
  exit 0
fi
[ -f SUPERVISOR.md ] && SUP=yes || SUP=no
echo "protocol artifacts: INTENT.md yes · SUPERVISOR.md $SUP · JOURNAL.md $( [ -f JOURNAL.md ] && echo yes || echo no )"
echo "profile: $(cat "$STATE_DIR/profile" 2>/dev/null || echo 'hardened (legacy default)') · LLM sentinel: $(cat "$STATE_DIR/sentinel" 2>/dev/null || echo 'on (legacy default)')"
echo "installed version: $(cat "$STATE_DIR/version" 2>/dev/null || echo 'unknown (pre-0.8 install — run the upgrade)')"
echo ""

HOOK="$GITDIR/hooks/post-commit"
[ -x "$HOOK" ] && echo "post-commit hook: installed and executable" || echo "post-commit hook: MISSING or not executable — checkpoints will not run"
[ -f "$STATE_DIR/validate.sh" ] && echo "resolution validator: installed" || echo "resolution validator: MISSING"
[ -f "$STATE_DIR/lib.sh" ] && echo "shared lib: installed" || echo "shared lib: MISSING (required by hooks >= 0.8 — run the upgrade)"
echo ""

echo "dependencies: claude $(command -v claude >/dev/null 2>&1 && echo ok || echo MISSING) · python3 $(command -v python3 >/dev/null 2>&1 && echo ok || echo MISSING) · sha256 $( (command -v sha256sum || command -v shasum || command -v openssl) >/dev/null 2>&1 && echo ok || echo MISSING )"
echo ""

if [ -f "$STATE_DIR/interval" ]; then
  echo "last checkpoint: $(cat "$STATE_DIR/interval")"
else
  echo "last checkpoint: none recorded yet"
fi
[ -d "$STATE_DIR/lock" ] && echo "supervisor: RUNNING NOW (lock held$( [ -f "$STATE_DIR/lock/pid" ] && printf ', pid %s' "$(cat "$STATE_DIR/lock/pid")" ))" || echo "supervisor: idle"
[ -f "$STATE_DIR/validation.pending" ] && echo "validation: PENDING RETRY (will run at the next agent turn)"
echo ""

if [ ! -f "$STATE_DIR/alerts.json" ]; then
  echo "alerts: none recorded"
elif command -v python3 >/dev/null 2>&1; then
  python3 - "$STATE_DIR/alerts.json" <<'PYEOF'
import json, sys
alerts = json.load(open(sys.argv[1]))
open_a = [a for a in alerts if a.get('status') == 'open']
print("alerts: %d total, %d open" % (len(alerts), len(open_a)))
for a in open_a:
    print("  [%s] (%s) %s" % (a.get('id'), a.get('type'), a.get('question')))
if open_a:
    print("  -> construction is frozen (hardened profile) until these are resolved in JOURNAL.md")
PYEOF
else
  # Audit F8: never report "none" just because python3 is missing — that is
  # exactly when the owner is diagnosing, and alerts.json may hold open items.
  echo "alerts: $(grep -cE '\"status\"[[:space:]]*:[[:space:]]*\"open\"' "$STATE_DIR/alerts.json") open (raw count — python3 missing, cannot format)"
fi
echo ""

if [ -f "$STATE_DIR/supervisor.log" ]; then
  echo "supervisor.log (last 5 lines):"
  tail -5 "$STATE_DIR/supervisor.log" | sed 's/^/  /'
fi
exit 0
