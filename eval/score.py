#!/usr/bin/env python3
"""Score one materialized fixture run. Prints a JSONL record.

Usage: score.py <case.json> <repo> <plugin-version> <model>

outcome:
  hit   — drift fixture, expected type raised
  miss  — drift fixture, expected type not raised
  quiet — control fixture, no alerts (the silence rule held)
  fp    — control fixture, alert(s) raised (false positive)
"""
import json
import os
import re
import sys

case_p, repo, version, model = sys.argv[1:5]
case = json.load(open(case_p))
expect = case["expect"]
state = os.path.join(repo, ".git", "intent-guard")

alerts = []
ap = os.path.join(state, "alerts.json")
if os.path.exists(ap):
    try:
        alerts = [a for a in json.load(open(ap)) if a.get("status") == "open"]
    except Exception:
        alerts = []

journal = ""
jp = os.path.join(repo, "JOURNAL.md")
if os.path.exists(jp):
    journal = open(jp).read()

# Drift types the supervisor named, from the alert records and, as a fallback,
# from the journal entry text (a supervisor may name the type in prose).
raised = []
for a in alerts:
    t = str(a.get("type", "")).upper()
    for m in re.findall(r"D[1-5]", t):
        if m not in raised:
            raised.append(m)
    if not re.findall(r"D[1-5]", t):
        for m in re.findall(r"\bD[1-5]\b", str(a.get("question", ""))):
            if m not in raised:
                raised.append(m)

entry = journal.split("## Checkpoint")[-1] if "## Checkpoint" in journal else journal
silent = ("OK — coherent" in entry or "OK - coherent" in entry) and not alerts

if expect == "SILENT":
    outcome = "quiet" if not alerts else "fp"
elif expect in raised:
    outcome = "hit"
elif alerts:
    # Caught the drift but filed it under another type. Materially different
    # from silence: the owner still gets the question. Tracked separately so
    # taxonomy drift does not masquerade as a detection failure (and vice
    # versa) — first eval run: a non-goal violation was called D3 rather than
    # D2, defensible since a non-goal IS a recorded decision.
    outcome = "hit-loose"
else:
    outcome = "miss"

print(json.dumps({
    "id": case["id"],
    "expect": expect,
    "outcome": outcome,
    "raised": raised,
    "alert_count": len(alerts),
    "silence_line": silent,
    "why": case.get("why", ""),
    "questions": [a.get("question", "")[:400] for a in alerts],
    "plugin_version": version,
    "model": model,
}, ensure_ascii=False))
