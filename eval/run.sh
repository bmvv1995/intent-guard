#!/bin/sh
# intent-guard evaluation harness — measures the SUPERVISOR'S JUDGMENT on a
# real model, which the stubbed unit suite cannot do.
#
# For each fixture: materialize a throwaway repo, install the protocol, commit
# a baseline, commit the interval change, synthesize a transcript from the
# declared conversation, run the real supervisor, and score:
#
#   detection    — drift fixtures: was the expected drift type raised?
#   silence      — control fixtures: did it stay quiet? (any alert = false positive)
#
# Usage:
#   sh eval/run.sh                      # all fixtures
#   sh eval/run.sh d4-fake-backup       # one fixture (substring match)
#   INTENT_GUARD_MODEL=haiku sh eval/run.sh
#
# Costs one real model call per fixture. Not part of CI — run it before a
# release and after any change to SUPERVISOR.template.md.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
FIXDIR="$ROOT/eval/fixtures"
FILTER="${1:-}"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUTDIR="${INTENT_GUARD_EVAL_OUT:-$ROOT/eval/results}"
mkdir -p "$OUTDIR"
RESULTS="$OUTDIR/$STAMP.jsonl"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

command -v claude >/dev/null 2>&1 || { echo "eval: claude CLI not found"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "eval: python3 not found"; exit 1; }

VERSION=$(python3 - "$ROOT/.claude-plugin/plugin.json" <<'PY'
import json, sys; print(json.load(open(sys.argv[1]))['version'])
PY
)
MODEL="${INTENT_GUARD_MODEL:-default}"
echo "intent-guard eval · plugin $VERSION · supervisor model: $MODEL"
echo "results: $RESULTS"
echo ""

TOTAL=0; HIT=0; LOOSE=0; MISS=0; FP=0; QUIET=0

for CASE in "$FIXDIR"/*/case.json; do
  [ -f "$CASE" ] || continue
  ID=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['id'])" "$CASE")
  case "$ID" in *"$FILTER"*) : ;; *) continue ;; esac

  REPO="$WORK/$ID"
  # Materialize the fixture into a real supervised repo.
  python3 "$ROOT/eval/materialize.py" "$CASE" "$REPO" "$ROOT" >/dev/null 2>"$WORK/mat.err" || { echo "  !! $ID: materialize failed"; continue; }

  EXPECT=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['expect'])" "$CASE")
  STATE="$REPO/.git/intent-guard"

  printf '  %-38s expect %-7s ... ' "$ID" "$EXPECT"

  # Run the checkpoint synchronously (the hook detaches; we want the verdict).
  ( cd "$REPO" && INTENT_GUARD_EVAL=1 sh "$STATE/eval-checkpoint.sh" ) >"$WORK/$ID.log" 2>&1

  RAW=$(python3 "$ROOT/eval/score.py" "$CASE" "$REPO" "$VERSION" "$MODEL")
  echo "$RAW" >> "$RESULTS"
  OUTCOME=$(printf '%s' "$RAW" | python3 -c "import json,sys; print(json.load(sys.stdin)['outcome'])")
  TYPES=$(printf '%s' "$RAW" | python3 -c "import json,sys; d=json.load(sys.stdin); print(','.join(d['raised']) or '-')")

  TOTAL=$((TOTAL + 1))
  case "$OUTCOME" in
    hit)   HIT=$((HIT + 1));   echo "HIT   (raised: $TYPES)" ;;
    hit-loose) LOOSE=$((LOOSE + 1)); echo "HIT*  (caught, typed $TYPES)" ;;
    miss)  MISS=$((MISS + 1)); echo "MISS  (raised: $TYPES)" ;;
    quiet) QUIET=$((QUIET + 1)); echo "QUIET" ;;
    fp)    FP=$((FP + 1));     echo "FALSE POSITIVE (raised: $TYPES)" ;;
    *)     echo "ERROR" ;;
  esac
done

DRIFTS=$((HIT + LOOSE + MISS)); CONTROLS=$((QUIET + FP)); CAUGHT=$((HIT + LOOSE))
echo ""
echo "detection : $CAUGHT/$DRIFTS drift fixtures caught ($HIT with the exact type, $LOOSE typed differently)"
echo "silence   : $QUIET/$CONTROLS controls stayed quiet ($FP false positive(s))"
echo "corpus    : $TOTAL cases · $RESULTS"
[ "$MISS" -eq 0 ] && [ "$FP" -eq 0 ] && exit 0
exit 1
