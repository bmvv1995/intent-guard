#!/bin/sh
# intent-guard resolution validator — spec F14/T16. Installed by
# /intent-guard:init as .git/intent-guard/validate.sh.
#
# The implementation agent TRIGGERS this script (that is allowed through the
# gate), but the resolved/unresolved judgment is the SUPERVISOR's — a short
# one-shot invocation checks that JOURNAL.md actually contains an owner
# resolution for each open alert, and only the harness marks alerts resolved.
# The frozen party never lifts its own freeze (P8).
#
# Every validation attempt is logged to validation.log, so retry-until-pass
# is at least visible.

set -u

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "not a git repo"; exit 1; }
cd "$REPO_ROOT" || exit 1
STATE_DIR="$(git rev-parse --git-dir)/intent-guard"
ALERTS="$STATE_DIR/alerts.json"

{ [ -f "$ALERTS" ] && grep -qE '"status"[[:space:]]*:[[:space:]]*"open"' "$ALERTS"; } || { echo "intent-guard: no open alerts — nothing to validate."; exit 0; }
command -v claude >/dev/null 2>&1 || { echo "intent-guard: claude CLI not found — cannot validate."; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "intent-guard: python3 not found — cannot update state."; exit 1; }

# Shared helpers (single source of truth — audit A2).
if [ -f "$STATE_DIR/lib.sh" ]; then
  # shellcheck source=lib.sh
  . "$STATE_DIR/lib.sh"
else
  echo "intent-guard: $STATE_DIR/lib.sh missing — run the upgrade (sh <plugin>/bin/upgrade.sh)"; exit 1
fi

OPEN=$(python3 - "$ALERTS" <<'PYEOF'
import json, sys
for a in json.load(open(sys.argv[1])):
    if a.get('status') == 'open':
        print('%s|%s|%s' % (a.get('id'), a.get('type'), a.get('question')))
PYEOF
)

# Conversation evidence (audit B2): the validator must not infer "the owner
# decided" from journal text alone — actual user turns are the proof.
# CRITICAL (live finding #10b): the checkpoint-time slices END BEFORE the
# resolution dialogue — evidence must be composed FRESH, at validation time,
# so the post-alert exchange (the owner's decision) is included.
SINCE=$(cat "$STATE_DIR/last-checkpoint" 2>/dev/null || echo "0")
ig_compose_slice "$SINCE" "$STATE_DIR/interval-validation.jsonl"
SLICES=$(ls "$STATE_DIR"/interval*.jsonl 2>/dev/null | tr '\n' ' ')
if [ -s "$STATE_DIR/interval-validation.jsonl" ]; then
  EVIDENCE_NOTE="Conversation evidence: the FRESHEST file is $STATE_DIR/interval-validation.jsonl (composed right now — it includes the post-alert dialogue; older interval slices end at their checkpoint). Read it first. A valid owner resolution must correspond to an actual USER turn deciding it (an answer selected in a question dialog also counts — it appears as the user's recorded choice). Journal text alone is NOT proof: if no user turn anywhere in these files supports the recorded decision, answer UNRESOLVED and say so. Files: $SLICES"
else
  EVIDENCE_NOTE="No conversation slices are available — note in your verdicts that owner authorship could not be independently verified."
fi

NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "intent-guard: validating resolutions for open alert(s)..."

# Mechanically read-only (audit B1): write tools are DENIED at the permission
# layer, not just by prompt — the validator can never touch state or files.
VERDICT=$(INTENT_GUARD_SUPERVISOR=1 claude -p "You are the supervisor validating alert resolutions. Read the tail of JOURNAL.md in this project.
Open alerts (id|type|question):
$OPEN
$EVIDENCE_NOTE
For EACH alert, decide strictly: does JOURNAL.md contain a resolution entry recorded for the OWNER (not invented by the implementation agent) that addresses this alert — either an intent revision (with a new intent version) or a flow correction (with a concrete description)? A resolution that merely mentions the alert without an owner decision does NOT count.
Reply with EXACTLY one line per alert and nothing else, each of the form:
RESOLVED: <id> — <one-line summary of the owner's decision>
or
UNRESOLVED: <id> — <what is missing>
A line must contain either RESOLVED or UNRESOLVED — NEVER both; a line containing both is treated as UNRESOLVED." \
  ${INTENT_GUARD_MODEL:+--model "$INTENT_GUARD_MODEL"} \
  --permission-mode dontAsk \
  --allowed-tools "Read,Glob,Grep" \
  --disallowed-tools "Write,Edit,MultiEdit,NotebookEdit,Bash" \
  2>/dev/null)

ig_lock
printf '%s validation attempt:\n%s\n' "$NOW" "$VERDICT" >> "$STATE_DIR/validation.log"
printf '%s\n' "$VERDICT" > "$STATE_DIR/validation.last"

python3 - "$ALERTS" "$NOW" "$STATE_DIR/validation.last" "$STATE_DIR/acknowledged" <<'PYEOF'
import json, sys, re, os
alerts_p, now, verdict_p, ack_p = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
alerts = json.load(open(alerts_p))
resolved = {}
for line in open(verdict_p):
    # Live finding #10a: an LLM can emit a contradictory line ("RESOLVED: A2
    # — ... UNRESOLVED"). Prefix matching flipped the outcome once; a line
    # mentioning UNRESOLVED anywhere counts as a refusal, full stop.
    if 'UNRESOLVED' in line:
        continue
    m = re.match(r'\s*RESOLVED:\s*(A\d+)\s*[—-]?\s*(.*)', line)
    if m:
        resolved[m.group(1)] = m.group(2).strip() or "validated"
changed = 0
ack_new = []
for a in alerts:
    if a.get('status') == 'open' and a.get('id') in resolved:
        a['status'] = 'resolved'
        a['resolution'] = {'decision': resolved[a['id']], 'validated': now}
        changed += 1
        # Acknowledge git refs named in the resolved alert: lost checkpoints /
        # dangling hashes, once resolved, are never re-raised.
        ack_new += re.findall(r'\b[0-9a-f]{7,40}\b', a.get('question', ''))
if ack_new:
    # Audit B5: the hex regex is lax ("deadbeef", "facade1" qualify) — only
    # acknowledge candidates that are real objects in this repository.
    import subprocess
    def is_ref(r):
        try:
            return subprocess.run(['git', 'cat-file', '-e', r + '^{commit}'],
                                  capture_output=True, timeout=10).returncode == 0
        except Exception:
            return False
    seen = set()
    if os.path.exists(ack_p):
        seen = set(open(ack_p).read().split())
    with open(ack_p, 'a') as f:
        for r in ack_new:
            if r not in seen and is_ref(r):
                f.write(r + '\n'); seen.add(r)
json.dump(alerts, open(alerts_p, 'w'), indent=2, ensure_ascii=False)
still = [a['id'] for a in alerts if a.get('status') == 'open']
print("intent-guard: %d alert(s) validated as resolved." % changed)
if still:
    print("intent-guard: still open: %s — construction remains frozen. Record the missing resolution(s) in JOURNAL.md and run this validator again." % ", ".join(still))
else:
    print("intent-guard: no open alerts remain — construction is unfrozen.")
PYEOF
ig_unlock
exit 0
