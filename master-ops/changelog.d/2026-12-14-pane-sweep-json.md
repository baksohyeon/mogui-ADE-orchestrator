# Worker reap reads pane states per target handle (2026-12-14)

- `scripts/worker-pane-sweep --json` prints one object with a row per terminal (full handle, verdict, mark, worktree path, title), a `notes` list and the sweep's `exit`. Text output and exit codes are unchanged.
- `master-runtime` worker reap now calls `worker-pane-sweep --json` and judges only the target worktree's panes, so a blocked or unreadable pane elsewhere on the host no longer keeps an idle worktree from being reaped. Reap still refuses when the sweep cannot run, its JSON does not parse, its `exit` disagrees with the process status, a target pane is missing, or the sweep reports itself degraded.
- `worker-pane-sweep --json` no longer runs the per-pane `orca terminal list` title lookup, since it reads titles once itself, and its test now pins the `notes` count (one with a blocked pane, none on a clean sweep) and checks the json-revert mutant by its text rows.
