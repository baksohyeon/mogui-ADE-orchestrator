- `scripts/dispatch` writes `permissions.defaultMode: bypassPermissions` into the per-task worker
  settings file it already passes to claude with `--settings`. claude 2.1.335 shows its
  "Make auto mode your default permission mode?" question once per config dir when the user
  settings set a default mode other than `auto` and no project, local, flag or policy settings
  source sets one; on a config dir that had not seen it, the question opened about 3 s after
  launch, read as idle, and swallowed the injected spec. Measured with real claude on throwaway
  config dirs: with the setting the worker comes up on its input prompt with bypass permissions on
  and the guard hooks loaded, and the question does not open within 30 s. The mode is the one
  `--dangerously-skip-permissions` already gives the worker, and no claude config or state file is
  written. A pane reused with `--terminal` keeps the settings it was started with, so a claude
  started by hand there can still have the question open; dispatch to a new pane in that case.
  If the question is still on screen when dispatch reads the pane after the inject, its title
  line classifies the pane as hook-trust and the failure message names the question.
