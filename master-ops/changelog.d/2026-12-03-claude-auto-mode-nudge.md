- `scripts/dispatch` writes `permissions.defaultMode: bypassPermissions` into the per-task worker
  settings file it already passes to claude with `--settings`. claude 2.1.335 shows its
  "Make auto mode your default permission mode?" question only when no project, local, flag or
  policy settings source sets a default mode; on a fresh config dir the question opened about 3 s
  after launch, read as idle, and swallowed the injected spec. Measured with real claude on throwaway
  config dirs: with the setting the worker comes up on its input prompt with bypass permissions on
  and the guard hooks loaded, and the question does not open within 30 s. The mode is the one
  `--dangerously-skip-permissions` already gives the worker, and no claude config or state file is
  written.
