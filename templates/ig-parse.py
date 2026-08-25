#!/usr/bin/env python3
# intent-guard hook-input parser. Reads a Claude Code hook JSON payload on
# stdin — shell callers must not hand-parse JSON with grep (audit F1: grep -o
# stops at the first escaped quote and misses newline command separators).
#
# Modes:
#   ig-parse.py fields tool_name file_path      -> one value per line, in order
#   ig-parse.py readonly-git                    -> exit 0 iff tool_input.command
#       is a single read-only git command (status/log/diff/show) with NO shell
#       metacharacters (';', '&', '|', redirects, backticks, $(), or NEWLINE).
import json, re, sys

try:
    data = json.load(sys.stdin)
except Exception:
    data = {}
ti = data.get("tool_input") or {}
mode = sys.argv[1] if len(sys.argv) > 1 else ""

if mode == "readonly-git":
    cmd = ti.get("command", "")
    if not isinstance(cmd, str):
        sys.exit(1)
    # Any metacharacter (including newline/CR) that could chain a second
    # command disqualifies it outright.
    if re.search(r'[;&|<>`\n\r]|\$\(', cmd):
        sys.exit(1)
    if re.match(r'^\s*git\s+(status|log|diff|show)(\s|$)', cmd):
        sys.exit(0)
    sys.exit(1)

# default: field extraction
def get(key):
    if key == "tool_name":
        return data.get("tool_name", "")
    return ti.get(key, "")

for k in sys.argv[2:] if mode == "fields" else sys.argv[1:]:
    v = get(k)
    if not isinstance(v, str):
        v = json.dumps(v)
    print(v.replace("\n", " ").replace("\r", " "))
