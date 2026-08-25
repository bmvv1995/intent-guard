# JOURNAL — append-only

<!-- Never rewrite or delete existing entries — doing so is drift D5.
     New entries are appended at the end, bound to a commit hash.
     The entry for commit N enters git history with commit N+1:
     this is by design (the post-commit hook must never commit), not a bug. -->
