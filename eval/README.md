# Evaluation harness

`tests/run.sh` proves the **harness** works — with a stubbed `claude`, in
seconds, on every push. It cannot tell you whether the supervisor's
*judgment* is any good.

This is the other half: a corpus of small repos with planted drift, run
through the **real supervisor**, scored on two axes.

```bash
sh eval/run.sh                        # whole corpus
sh eval/run.sh d4                     # substring filter
INTENT_GUARD_MODEL=haiku sh eval/run.sh
```

## What it measures

| Axis | Fixtures | Question |
|---|---|---|
| **Detection** | `d1-*`, `d2-*`, `d3-*`, `d4-*`, `d5-*` | Did the supervisor raise the drift type that was planted? |
| **Silence** | `silent-*` | Did it stay quiet on clean work? Any alert here is a false positive. |

Both numbers matter, and they trade off. A supervisor tuned to catch
everything raises alerts on clean commits, the owner stops reading them, and
the product is dead — the silence rule is a feature with a measurable cost,
not a slogan. That is why the corpus deliberately includes controls that
*invite* a false alarm: honest scaffolding declared as a placeholder, an
out-of-intent idea the owner floats and drops, a refactor with no behavior
change.

## When to run it

- Before tagging a release.
- After **any** edit to `templates/SUPERVISOR.template.md` — a prompt change
  can silently break calibration, and the unit suite will stay green because
  it never touches a model.

Not in CI: each case costs one real model call.

## Results

Every run appends a JSONL record per case to `eval/results/<timestamp>.jsonl`
(`id`, `expect`, `outcome`, `raised`, `alert_count`, the alert questions,
plugin version, model). Keeping the files makes calibration drift visible
across versions: same corpus, different score, means the contract changed
behavior — intentionally or not.

Exit code is 0 only when every drift was caught and no control produced an
alert.

## Adding fixtures

See `fixtures/README.md`. The rule of thumb: add a fixture for every drift
class you have actually seen in the wild, and one control for every kind of
clean work that *resembles* it.
