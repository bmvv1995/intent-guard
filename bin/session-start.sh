#!/bin/sh
# intent-guard SessionStart hook — spec F7: restate position at session start.
# Silent no-op in projects that do not use the protocol.

# The supervisor's own one-shot session must not receive this reminder.
[ -n "${INTENT_GUARD_SUPERVISOR:-}" ] && exit 0

DIR="${CLAUDE_PROJECT_DIR:-$PWD}"
[ -f "$DIR/INTENT.md" ] || exit 0
[ -f "$DIR/SUPERVISOR.md" ] || exit 0

# Persist this session's transcript path (from hook stdin) as early as
# possible — the post-commit hook and the sentinel rely on it to read the
# REAL conversation instead of guessing by newest file (spec F9).
HOOK_INPUT=$(cat 2>/dev/null || true)
HOOK_TRANSCRIPT=$(printf '%s' "$HOOK_INPUT" | grep -o '"transcript_path"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | awk -F'"' '{print $(NF-1)}')
if [ -n "$HOOK_TRANSCRIPT" ]; then
  GITDIR=$(git -C "$DIR" rev-parse --git-dir 2>/dev/null)
  if [ -n "$GITDIR" ]; then
    case "$GITDIR" in /*) : ;; *) GITDIR="$DIR/$GITDIR" ;; esac
    mkdir -p "$GITDIR/intent-guard"
    printf '%s\n' "$HOOK_TRANSCRIPT" > "$GITDIR/intent-guard/transcript-path"
  fi
fi

echo "This project runs under the intent-guard protocol (see the intent-guard section in CLAUDE.md)."
echo "Per the protocol (F7): before proposing anything, read INTENT.md and the last entries of JOURNAL.md, then restate the position for the owner's confirmation — where we are, what is next, what we decided not to do."
exit 0
