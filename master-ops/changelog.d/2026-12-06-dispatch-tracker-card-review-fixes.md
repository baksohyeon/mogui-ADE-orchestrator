# Dispatch tracker-card review fixes

Dispatch now attempts to resolve `id:` and `folder:` worktree selectors before
recording card notes, and records a filesystem path when Orca exposes one.
Follow-up card reuse fails closed when `bd show` reports a missing or non-string
status. The template smoke covers empty actor-alias arrays,
stderr-separated tracker warnings, guarded test cleanup, and the path
resolution fallback.
