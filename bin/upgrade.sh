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

VERSION=$(python3 -c "import json; print(json.load(open('$PLUGIN_ROOT/.claude-plugin/plugin.json'))['version'])" 2>/dev/null || echo unknown)
OLD=$(cat "$STATE_DIR/version" 2>/dev/null || echo "pre-0.8")

cp "$PLUGIN_ROOT/templates/lib.sh" "$STATE_DIR/lib.sh"
cp "$PLUGIN_ROOT/templates/validate-resolution.sh" "$STATE_DIR/validate.sh"; chmod +x "$STATE_DIR/validate.sh"
if [ -f "$GITDIR/hooks/post-commit" ] && ! grep -q "intent-guard" "$GITDIR/hooks/post-commit"; then
  echo "intent-guard: $GITDIR/hooks/post-commit exists and is not intent-guard's — NOT overwritten. Merge manually."
else
  cp "$PLUGIN_ROOT/templates/post-commit.sh" "$GITDIR/hooks/post-commit"; chmod +x "$GITDIR/hooks/post-commit"
fi
echo "$VERSION" > "$STATE_DIR/version"

echo "intent-guard: upgraded installed copies $OLD -> $VERSION (hook, lib, validator)."
exit 0
