#!/bin/sh
# intent-guard upgrade — refreshes the per-repo installed copies (post-commit
# hook, shared lib, resolution validator) from the plugin templates and stamps
# the installed version (audit D3).
#
# Who runs it: in the CORE profile the implementation agent may run it; in the
# HARDENED profile the gate denies the agent any write to .git/, so the OWNER
# runs it from their own terminal:  sh <plugin-path>/bin/upgrade.sh

set -u

PLUGIN_ROOT=$(cd "$(dirname "$0")/.." && pwd)
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "not a git repository"; exit 1; }
cd "$REPO_ROOT" || exit 1
GITDIR=$(git rev-parse --git-dir)
STATE_DIR="$GITDIR/intent-guard"

[ -f INTENT.md ] || { echo "intent-guard: no INTENT.md here — run /intent-guard:init first"; exit 1; }
mkdir -p "$STATE_DIR"

# Owner gate (audit F5): this script rewrites the very artifacts the hardened
# denylist protects, and its own path is not covered by that substring rule —
# so the gate lives HERE, not in the command text. In the hardened profile the
# OWNER runs it with INTENT_GUARD_OWNER=1; the agent never sees that variable
# documented, so it cannot route around the denylist by accident.
PROFILE=$(cat "$STATE_DIR/profile" 2>/dev/null || echo hardened)
if [ "$PROFILE" = "hardened" ] && [ "${INTENT_GUARD_OWNER:-}" != "1" ]; then
  echo "intent-guard: REFUSED — this project runs the hardened profile; the upgrade rewrites harness-owned control artifacts (.git/hooks/, .git/intent-guard/)."
  echo "The OWNER runs it from their own terminal:"
  echo "  INTENT_GUARD_OWNER=1 sh $PLUGIN_ROOT/bin/upgrade.sh"
  exit 2
fi

VERSION=$(python3 - "$PLUGIN_ROOT/.claude-plugin/plugin.json" <<'PYEOF' 2>/dev/null || echo unknown
import json, sys
print(json.load(open(sys.argv[1]))['version'])
PYEOF
)
OLD=$(cat "$STATE_DIR/version" 2>/dev/null || echo "pre-0.8")

cp "$PLUGIN_ROOT/templates/lib.sh" "$STATE_DIR/lib.sh"
cp "$PLUGIN_ROOT/templates/ig-parse.py" "$STATE_DIR/ig-parse.py"
cp "$PLUGIN_ROOT/templates/validate-resolution.sh" "$STATE_DIR/validate.sh"; chmod +x "$STATE_DIR/validate.sh"
if [ -f "$GITDIR/hooks/post-commit" ] && ! grep -q "intent-guard" "$GITDIR/hooks/post-commit"; then
  echo "intent-guard: $GITDIR/hooks/post-commit exists and is not intent-guard's — NOT overwritten. Merge manually."
else
  cp "$PLUGIN_ROOT/templates/post-commit.sh" "$GITDIR/hooks/post-commit"; chmod +x "$GITDIR/hooks/post-commit"
fi
echo "$VERSION" > "$STATE_DIR/version"

echo "intent-guard: upgraded installed copies $OLD -> $VERSION (hook, lib, validator)."
exit 0
