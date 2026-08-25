#!/bin/sh
# intent-guard test suite. Self-contained: builds a scratch git repo and a
# stubbed `claude` CLI on PATH, then exercises the gate, the sentinel, the
# post-commit hook, the validator, journal-watch and the upgrade path.
# Requires: git, python3. Exit 0 = all green.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export CLAUDE_PROJECT_DIR=""   # never inherit the caller's

TESTS=0; FAILS=0
ok() { # $1 got, $2 want, $3 label
  TESTS=$((TESTS+1))
  if [ "$1" = "$2" ]; then echo "  ok  - $3"
  else echo "  FAIL- $3 (got '$1', want '$2')"; FAILS=$((FAILS+1)); fi
}

# --- stub claude ------------------------------------------------------------
mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'EOF'
#!/bin/sh
echo "STUB-CLAUDE INVOKED" >> "$STUB_LOG"
printf 'ARGS: %s\n' "$*" >> "$STUB_LOG"
cat "${STUB_VERDICT:-/dev/null}" 2>/dev/null
EOF
chmod +x "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH"
export STUB_LOG="$TMP/stub.log" STUB_VERDICT="$TMP/verdict.txt"
: > "$STUB_LOG"; echo "OK" > "$STUB_VERDICT"

# --- scratch repo -----------------------------------------------------------
REPO="$TMP/repo"; mkdir -p "$REPO"; cd "$REPO" || exit 1
git init -qb main
git config user.email test@test; git config user.name test
printf '# INTENT\nv1\n' > INTENT.md
printf '# SUPERVISOR\n' > SUPERVISOR.md
printf '# JOURNAL\nheader\n' > JOURNAL.md
printf 'code\n' > app.txt
STATE=".git/intent-guard"; mkdir -p "$STATE"
cp "$ROOT/templates/post-commit.sh" .git/hooks/post-commit; chmod +x .git/hooks/post-commit
cp "$ROOT/templates/lib.sh" "$STATE/lib.sh"
cp "$ROOT/templates/validate-resolution.sh" "$STATE/validate.sh"; chmod +x "$STATE/validate.sh"
G() { CLAUDE_PROJECT_DIR="$REPO" sh "$ROOT/bin/gate.sh" 2>/dev/null; echo $?; }
SENT() { CLAUDE_PROJECT_DIR="$REPO" sh "$ROOT/bin/sentinel.sh"; }
mkalerts() { # $1 = status, $2 = question
  python3 - "$STATE/alerts.json" "$1" "${2:-A question?}" <<'PYEOF'
import json, sys
json.dump([{'id':'A1','type':'D1','question':sys.argv[3],'status':sys.argv[2],'resolution':None}], open(sys.argv[1],'w'), indent=2)
PYEOF
}

echo "== gate: hardened profile =="
echo hardened > "$STATE/profile"; mkalerts resolved
ok "$(echo '{"tool_name":"Edit","tool_input":{"file_path":"app.txt"}}' | G)" 0 "edit allowed, no open alerts"
ok "$(echo '{"tool_name":"Edit","tool_input":{"file_path":".git/hooks/post-commit"}}' | G)" 2 "denylist: edit hook refused"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"rm .git/intent-guard/alerts.json"}}' | G)" 2 "denylist: bash on state refused"
mkalerts open
ok "$(echo '{"tool_name":"Edit","tool_input":{"file_path":"app.txt"}}' | G)" 2 "freeze: edit refused"
ok "$(echo '{"tool_name":"Edit","tool_input":{"file_path":"/x/JOURNAL.md"}}' | G)" 0 "freeze: journal write allowed"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"echo JOURNAL.md; rm -rf src"}}' | G)" 2 "freeze: bash mentioning journal still refused"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"git status --short"}}' | G)" 0 "freeze: read-only git allowed"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"git log --oneline"}}' | G)" 0 "freeze: git log allowed"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"git status; rm -rf src"}}' | G)" 2 "freeze: metacharacter smuggling refused"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}' | G)" 2 "freeze: non-read-only git refused"

echo "== gate: F1 bypasses closed (escaped quotes, newline) =="
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git log --grep=\"x\" ; rm -rf src"}}' > "$TMP/p1.json"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git log\nrm -rf src"}}' > "$TMP/p2.json"
ok "$(G < "$TMP/p1.json")" 2 "escaped-quote command smuggling refused"
ok "$(G < "$TMP/p2.json")" 2 "newline command smuggling refused"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"git show HEAD"}}' | G)" 0 "clean read-only git still allowed"

echo "== upgrade: owner gate in hardened (F5) =="
ok "$(sh "$ROOT/bin/upgrade.sh" >/dev/null 2>&1; echo $?)" 2 "upgrade refused in hardened without owner flag"
ok "$(INTENT_GUARD_OWNER=1 sh "$ROOT/bin/upgrade.sh" >/dev/null 2>&1; echo $?)" 0 "upgrade allowed with owner flag"

echo "== gate: core profile =="
echo core > "$STATE/profile"
ok "$(echo '{"tool_name":"Edit","tool_input":{"file_path":"app.txt"}}' | G)" 0 "core: no freeze"
ok "$(echo '{"tool_name":"Bash","tool_input":{"command":"rm .git/hooks/post-commit"}}' | G)" 0 "core: no denylist"
mkalerts resolved

echo "== post-commit: end-to-end, no shell errors, dontAsk =="
echo hardened > "$STATE/profile"
git add -A; git commit -qm base 2> "$TMP/commit-err.log"
sleep 1
ok "$(grep -c 'parameter not set\|unbound variable\|not found' "$TMP/commit-err.log")" 0 "hook produced no shell errors"
ok "$(grep -c 'STUB-CLAUDE INVOKED' "$STUB_LOG")" 1 "root commit ran the supervisor"
ok "$(test -f "$STATE/interval" && awk '{print NF}' "$STATE/interval")" 3 "interval marker written with 3 fields"
ok "$(grep -c 'dontAsk' "$STUB_LOG")" 1 "supervisor runs with --permission-mode dontAsk"
ok "$(grep -c 'dangerously' "$STUB_LOG")" 0 "no --dangerously-skip-permissions anywhere"
echo 55 > "$STATE/last-debt-fired"
printf 'entry\n' >> JOURNAL.md; git add JOURNAL.md; git commit -qm ride 2>/dev/null
ok "$(grep -c 'STUB-CLAUDE INVOKED' "$STUB_LOG")" 1 "journal-only commit skipped"
printf 'x\n' >> app.txt; git add app.txt; git commit -qm code 2> "$TMP/commit-err2.log"
sleep 1
ok "$(grep -c 'STUB-CLAUDE INVOKED' "$STUB_LOG")" 2 "code commit ran the supervisor"
ok "$(test -f "$STATE/last-debt-fired" && echo kept || echo reset)" reset "commit reset the debt trigger"
ok "$(test -f "$STATE/journal.hash" && echo yes)" yes "journal.hash written after supervised run"

echo "== post-commit: amend acknowledges the replaced hash =="
OLD_HASH=$(git rev-parse HEAD)
printf 'amended\n' >> app.txt; git add app.txt
git commit -q --amend -m "code (amended)" 2>/dev/null
sleep 1
ok "$(grep -cxF "$OLD_HASH" "$STATE/acknowledged" 2>/dev/null)" 1 "replaced hash acknowledged on amend"
ok "$(grep -c 'AMEND' "$STUB_LOG")" 1 "supervisor briefed about the amend"

echo "== sentinel: debt exclusions and profiles =="
echo core > "$STATE/profile"; echo off > "$STATE/sentinel"
echo "2000-01-01T00:00:00Z" > "$STATE/last-checkpoint"
: > "$STUB_LOG"
python3 -c "open('JOURNAL.md','a').write('j\n'*500)"
echo '{"transcript_path":"/nonexistent"}' | INTENT_GUARD_COMMIT_DEBT=300 SENT
ok "$(grep -c 'WORKING-TREE' "$STUB_LOG")" 0 "journal churn does not count as commit debt"
python3 -c "open('bigcode.py','w').write('y\n'*400)"
echo '{"transcript_path":"/nonexistent"}' | INTENT_GUARD_COMMIT_DEBT=300 SENT
sleep 1
ok "$(grep -c 'WORKING-TREE CHECKPOINT' "$STUB_LOG")" 1 "real code debt fires the working-tree checkpoint"
rm -f bigcode.py; git checkout -q JOURNAL.md 2>/dev/null || true

echo "== sentinel: transcript from hook stdin + cross-session composition =="
python3 - "$TMP/tA.jsonl" "$TMP/tB.jsonl" <<'PY'
import sys, json
for i, p in enumerate(sys.argv[1:3]):
    with open(p, 'w') as f:
        for j in range(5):
            f.write(json.dumps({"timestamp": "2026-01-01T1%d:%02d:00Z" % (i, j),
                                "uuid": "m%d%d" % (i, j),
                                "content": "session-%d msg %d " % (i, j) * 40}) + "\n")
PY
printf '%s\n' "$TMP/tA.jsonl" > "$STATE/transcript-paths"
echo "2000-01-01T00:00:00Z" > "$STATE/last-checkpoint"
rm -f "$STATE/last-transcript-size" "$STATE/last-debt-fired"
echo on > "$STATE/sentinel"; echo "OK" > "$STUB_VERDICT"; : > "$STUB_LOG"
echo "{\"transcript_path\":\"$TMP/tB.jsonl\"}" | SENT
ok "$(grep -c 'session-0' "$STATE/interval.jsonl")" 5 "slice includes the registered old session"
ok "$(grep -c 'session-1' "$STATE/interval.jsonl")" 5 "slice includes the current session"
ok "$(grep -c 'STUB-CLAUDE INVOKED' "$STUB_LOG")" 1 "LLM verdict ran (sentinel on, OK verdict)"

echo "== sentinel: conversation debt forces escalation without LLM verdict =="
echo "2000-01-01T00:00:00Z" > "$STATE/last-checkpoint"; rm -f "$STATE/last-transcript-size"
: > "$STUB_LOG"
echo "{\"transcript_path\":\"$TMP/tB.jsonl\"}" | INTENT_GUARD_CONV_DEBT=1000 SENT
sleep 1
ok "$(grep -c 'conversation debt' "$STUB_LOG")" 1 "mandatory escalation reason present"
ok "$(grep -c 'CONVERSATIONAL CHECKPOINT' "$STUB_LOG")" 1 "conversational checkpoint launched"
ok "$(grep -c 'STUB-CLAUDE INVOKED' "$STUB_LOG")" 1 "only the supervisor ran"

echo "== slice truncation keeps records whole =="
python3 - "$TMP/big.jsonl" <<'PY'
import sys, json
with open(sys.argv[1], 'w') as f:
    for j in range(300):
        f.write(json.dumps({"timestamp": "2026-01-01T12:%02d:%02d0Z" % (j // 60, j % 6),
                            "content": "x" * 900}) + "\n")
PY
printf '%s\n' "$TMP/big.jsonl" > "$STATE/transcript-paths"
echo "2000-01-01T00:00:00Z" > "$STATE/last-checkpoint"; rm -f "$STATE/last-transcript-size"
: > "$STUB_LOG"
echo "{\"transcript_path\":\"$TMP/big.jsonl\"}" | INTENT_GUARD_CONV_DEBT=99999999 SENT
ok "$(head -1 "$STATE/interval.jsonl" | python3 -c 'import sys, json; json.loads(sys.stdin.readline()); print("valid")' 2>/dev/null)" valid "first slice line is complete JSON after truncation"

echo "== validator: read-only flags, resolution, verified acknowledged refs =="
REALREF=$(git rev-parse HEAD)
mkalerts open "Commit $REALREF lost and word deadbeef99 mentioned — resolve?"
printf 'RESOLVED: A1 — owner acknowledged\n' > "$STUB_VERDICT"
: > "$STUB_LOG"
rm -f "$STATE/acknowledged"
sh "$STATE/validate.sh" >/dev/null 2>&1
ok "$(python3 -c "import json; print(json.load(open('$STATE/alerts.json'))[0]['status'])")" resolved "alert marked resolved"
ok "$(grep -cxF "$REALREF" "$STATE/acknowledged" 2>/dev/null)" 1 "real commit ref acknowledged"
ok "$(grep -c 'deadbeef99' "$STATE/acknowledged" 2>/dev/null)" 0 "fake hex word NOT acknowledged"
ok "$(grep -c 'disallowed-tools' "$STUB_LOG")" 1 "validator runs with write tools disallowed"
ok "$(grep -c 'dangerously' "$STUB_LOG")" 0 "validator does not skip permissions"

echo "== validator: contradictory verdict counts as refusal (live finding 10a) =="
mkalerts open
printf 'RESOLVED: A1 — no owner decision recorded; UNRESOLVED\n' > "$STUB_VERDICT"
sh "$STATE/validate.sh" >/dev/null 2>&1
ok "$(python3 -c "import json; print(json.load(open('$STATE/alerts.json'))[0]['status'])")" open "RESOLVED+UNRESOLVED on one line does not resolve"

echo "== validator: fresh evidence slice at validation time (live finding 10b) =="
python3 - "$TMP/late.jsonl" <<'PY'
import sys, json
with open(sys.argv[1], 'w') as f:
    f.write(json.dumps({"timestamp": "2026-06-01T10:00:00Z", "type": "user",
                        "content": "the owner confirms resolution of A1 " * 10}) + "\n")
PY
printf '%s\n' "$TMP/late.jsonl" > "$STATE/transcript-paths"
rm -f "$STATE/transcript-path"   # drop the huge fixture from the truncation test
echo "2000-01-01T00:00:00Z" > "$STATE/last-checkpoint"
printf 'RESOLVED: A1 — confirmed by owner turn\n' > "$STUB_VERDICT"
: > "$STUB_LOG"
sh "$STATE/validate.sh" >/dev/null 2>&1
ok "$(test -s "$STATE/interval-validation.jsonl" && echo yes)" yes "fresh slice composed at validation time"
ok "$(grep -c 'owner confirms' "$STATE/interval-validation.jsonl")" 1 "fresh slice contains the post-alert turn"
ok "$(grep -c 'interval-validation' "$STUB_LOG")" 1 "validator prompt points at the fresh slice"
ok "$(python3 -c "import json; print(json.load(open('$STATE/alerts.json'))[0]['status'])")" resolved "clean verdict resolves"

echo "== journal-watch: debounce leaves pending; sentinel retries =="
mkalerts open
date +%s > "$STATE/validation.debounce"
echo '{"tool_name":"Edit","tool_input":{"file_path":"/x/JOURNAL.md"}}' | CLAUDE_PROJECT_DIR="$REPO" sh "$ROOT/bin/journal-watch.sh" >/dev/null
ok "$(test -f "$STATE/validation.pending" && echo yes)" yes "debounced trigger left the pending marker"
printf 'RESOLVED: A1 — done\n' > "$STUB_VERDICT"
echo '{"transcript_path":"/nonexistent"}' | SENT >/dev/null
sleep 1
ok "$(python3 -c "import json; print(json.load(open('$STATE/alerts.json'))[0]['status'])")" resolved "sentinel retried the validation"
ok "$(test -f "$STATE/validation.pending" && echo kept || echo cleared)" cleared "pending marker cleared"

echo "== status + upgrade =="
STATUS_OUT=$(sh "$ROOT/bin/status.sh")
ok "$?" 0 "status.sh exits cleanly"
ok "$(printf '%s' "$STATUS_OUT" | grep -c 'profile:')" 1 "status reports the profile"
rm -f "$STATE/version"
sh "$ROOT/bin/upgrade.sh" >/dev/null
ok "$(test -s "$STATE/version" && echo yes)" yes "upgrade stamps the installed version"
ok "$(test -f "$STATE/lib.sh" && echo yes)" yes "upgrade installs the shared lib"

echo ""
echo "$((TESTS - FAILS))/$TESTS passed"
[ "$FAILS" -eq 0 ] || exit 1
exit 0
