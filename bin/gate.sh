#!/bin/sh
# intent-guard gate — spec F14(b) + threat model (§3/H8b). PreToolUse hook on
# construction tools (Edit|Write|MultiEdit|NotebookEdit|Bash).
#
# Stage 0 — PERMANENT denylist (active regardless of freeze): the
# implementation agent may never write to the supervisor state
# (.git/intent-guard/) or to git hooks (.git/hooks/). For Edit/Write tools
# the check is on the exact file path; for Bash the command cannot be parsed
# reliably, so any command referencing those paths is refused — accepted
# false positives, consistent with the fallible-not-hostile threat model.
#
# Stage 1 — freeze (spec F14): while any alert is "open" in alerts.json, the
# only allowed construction action is an Edit/Write whose file path IS
# JOURNAL.md (recording the owner's resolution). Bash is never exempt. The
# hook does not distinguish append from rewrite — no need: a prefix rewrite
# is caught as D5 by the very next F11b precheck.
#
# The agent cannot lift the freeze and cannot run the validator: validation
# is auto-triggered by the harness when the resolution lands in JOURNAL.md
# (bin/journal-watch.sh). If that ever fails, the OWNER runs
# `sh .git/intent-guard/validate.sh` from their own terminal.
#
# Exit 0 = allow. Exit 2 = block, stderr is fed back to the agent.

set -u

# Supervisor/sentinel/validator child sessions are never gated.
[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

DIR="${CLAUDE_PROJECT_DIR:-$PWD}"
cd "$DIR" 2>/dev/null || exit 0
# Cheapest checks first (audit C7): this hook runs on EVERY construction tool
# call in every project — file tests before any git fork.
[ -f INTENT.md ] || exit 0
[ -f SUPERVISOR.md ] || exit 0
git rev-parse --git-dir >/dev/null 2>&1 || exit 0
STATE_DIR="$(git rev-parse --git-dir)/intent-guard"
ALERTS="$STATE_DIR/alerts.json"

# The gate (freeze H3 + denylist H4) is Annex H — hardened profile only.
# Missing profile file = legacy install = hardened.
PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)
[ "$PROFILE" = "core" ] && exit 0

INPUT=$(cat 2>/dev/null || true)
PARSE="$(dirname "$0")/../templates/ig-parse.py"
[ -f "$PARSE" ] || PARSE="$STATE_DIR/ig-parse.py"
# Robust JSON parsing (audit F1): grep -o stops at the first escaped quote and
# cannot see newline separators. Use the python parser; fall back to grep only
# if python3 is unavailable (denylist stays substring-based, which is safe).
if command -v python3 >/dev/null 2>&1 && [ -f "$PARSE" ]; then
  TOOL=$(printf '%s' "$INPUT" | python3 "$PARSE" fields tool_name)
  FILEPATH=$(printf '%s' "$INPUT" | python3 "$PARSE" fields file_path)
else
  TOOL=$(printf '%s' "$INPUT" | grep -o '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
  FILEPATH=$(printf '%s' "$INPUT" | grep -o '"file_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
fi

# --- Stage 0: permanent denylist (threat model §3 / H8b) --------------------

case "$TOOL" in
  Edit|Write|MultiEdit|NotebookEdit)
    case "$FILEPATH" in
      *.git/intent-guard/*|*.git/hooks/*)
        echo "intent-guard: REFUSED — writes to the supervisor state (.git/intent-guard/) and to git hooks (.git/hooks/) are permanently denied to the implementation agent (spec §3 threat model, H8b). These are harness-owned control artifacts." >&2
        exit 2 ;;
    esac
    ;;
  *)
    case "$INPUT" in
      *.git/intent-guard*|*.git/hooks*)
        echo "intent-guard: REFUSED — commands referencing the supervisor state (.git/intent-guard/) or git hooks (.git/hooks/) are permanently denied to the implementation agent (spec §3 threat model, H8b). If the owner needs the resolution validator, they run 'sh .git/intent-guard/validate.sh' from their own terminal." >&2
        exit 2 ;;
    esac
    ;;
esac

# --- Stage 1: freeze while alerts are open (spec F14) -----------------------

{ [ -f "$ALERTS" ] && grep -qE '"status"[[:space:]]*:[[:space:]]*"open"' "$ALERTS"; } || exit 0

case "$TOOL" in
  Edit|Write|MultiEdit)
    case "$FILEPATH" in
      *JOURNAL.md)
        exit 0 ;;   # scoped exception (F14): recording the owner's resolution
    esac
    ;;
  Bash)
    # The freeze is about CONSTRUCTION; read-only git stays free (audit D5,
    # spec Annex H3: "discussion and read-only tools remain free") — the
    # agent must be able to show the owner the context of the question it
    # just asked. The safety decision is made in the python parser on the
    # RAW command (audit F1): it rejects any metacharacter including newline,
    # and only allows a lone git status/log/diff/show. If python is missing,
    # nothing is exempted (fail closed).
    if command -v python3 >/dev/null 2>&1 && [ -f "$PARSE" ]; then
      printf '%s' "$INPUT" | python3 "$PARSE" readonly-git && exit 0
    fi
    ;;
esac

{
  echo "intent-guard: CONSTRUCTION IS FROZEN — the supervisor raised alert(s) the owner has not resolved (spec F14)."
  echo ""
  echo "Open alerts:"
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
  echo "Required flow: (1) present these alerts to the owner verbatim, as questions; (2) the owner decides each one — intent revision or flow correction; (3) append the resolution(s) to JOURNAL.md (Edit/Write on that file is the ONLY permitted construction action), referencing the alert IDs. Validation then runs automatically and lifts the freeze once the supervisor confirms the resolutions. You cannot lift the freeze, run the validator, or touch alerts.json yourself."
} >&2
exit 2
