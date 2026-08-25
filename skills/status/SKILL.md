---
name: status
description: Show intent-guard health for this project — profile, last checkpoint, open alerts, installed components, missing dependencies
disable-model-invocation: false
---

# intent-guard: status

Run the read-only diagnostic and explain the result to the owner in their
language:

```bash
sh "${CLAUDE_PLUGIN_ROOT}/bin/status.sh"
```

Present the output faithfully. If something is broken (missing hook, missing
dependency, stale version), tell the owner exactly what to do:

- missing/outdated installed copies → the owner runs
  `sh <plugin-path>/bin/upgrade.sh` from their terminal (in the core profile
  you may run it yourself via `/intent-guard:upgrade`);
- open alerts → present them verbatim as the questions they are and ask for
  decisions;
- missing dependencies (`python3`, `claude`) → name the exact install step.

Do not touch any state while doing this — this command is diagnosis only.
