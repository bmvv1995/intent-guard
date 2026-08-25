---
name: upgrade
description: Refresh the per-repo installed intent-guard components (hook, shared lib, validator) to the current plugin version
disable-model-invocation: true
---

# intent-guard: upgrade

The per-repo copies (post-commit hook, `lib.sh`, `validate.sh`) live in
`.git/` and do not update themselves when the plugin updates.

1. Read `.git/intent-guard/profile` (Read tool — reading state is allowed).
2. **Core profile:** run the upgrade yourself:

   ```bash
   sh "${CLAUDE_PLUGIN_ROOT}/bin/upgrade.sh"
   ```

3. **Hardened profile (or missing profile file — legacy installs are
   hardened):** you cannot write to `.git/` — give the owner the exact
   command to run in their own terminal, with the plugin path filled in:

   ```bash
   sh /path/to/intent-guard/bin/upgrade.sh
   ```

4. Afterwards, confirm with `/intent-guard:status` that the installed
   version matches the plugin version.
