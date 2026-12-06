# Dispatch tracker-card review fixes

Dispatch now resolves `id:` and `folder:` worktree selectors before recording
card notes, and follow-up card reuse fails closed when `bd show` reports a
missing or non-string status. The template smoke covers empty actor-alias arrays,
stderr-separated tracker warnings, guarded test cleanup, and the path
resolution fallback.
