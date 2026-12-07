# Orca launch environment hook probe

Record kind: closeout of an executed probe (`docs/research/README.md`: an executed search needs a closeout). The chain has no plans or coverage stage because the probe was run from a contract, and the question it leaves open (moving `scripts/dispatch` to `orca agent launch`) is an owner decision.

Measured 2026-12-04 (KST) with Orca 1.4.288. The probe used the local development plugin
`local.launch-env`, loaded with `orca plugin dev load`; it was not published or enabled as an
installed plugin.

## Paths covered by the probe

The live probe created and removed throwaway terminals and worktrees and wrote host and plugin
logs outside this repository. It created or modified no repository file; the retained evidence
is the measured terminal output and plugin log. The code paths examined for this closeout are
`orca-plugins/launch-env/src/worker.ts`,
`orca-plugins/launch-env/src/worker.test.ts`, and
`orca-plugins/launch-env/README.md`.

## Round 1 result (historical; round 2 below changes the plugin)

This section and the next record the live round 1 probe, run with the round 1 plugin. Where they
describe plugin behavior, the round 2 section below supersedes them; the measured hook paths
and the table stay valid.

The `agent.launch.before` hook reached both measured `orca agent launch` paths and the
`orca worktree create --agent codex` launch. It did not reach `orca terminal create`.

The `terminal create` command printed a value (redacted here),
but the worker host already exported `XERJ_DISABLE_FEEDBACK` before that command. Therefore that
printed value is not evidence that the plugin changed the terminal environment.

| Path | Command | Hook fired | Variable seen | Evidence |
| --- | --- | --- | --- | --- |
| Agent launch, Codex | `orca agent launch --agent codex --surface terminal --worktree <probe-worktree> --prompt 'Run printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK and exit.'` | Yes | `XERJ_DISABLE_FEEDBACK=true` | `agent.launch.before agent=codex workspace=<workspace-id> env_added=yes` |
| Agent launch, Claude | `orca agent launch --agent claude --surface terminal --worktree <probe-worktree> --prompt 'Run printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK and exit.'` | Yes | `XERJ_DISABLE_FEEDBACK=true` | `agent.launch.before agent=claude workspace=<workspace-id> env_added=yes` |
| Terminal creation | `orca terminal create --worktree <probe-worktree> --command 'printenv XERJ_DISABLE_FEEDBACK; exec $SHELL'` | No | host value (redacted) | No new `agent.launch.before` plugin log line appeared after the command; the command printed the host's own value. |
| Worktree creation with agent | `orca worktree create --name launch-env-create-final --agent codex --surface terminal --prompt 'Run printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK and exit.'` | Yes | `XERJ_DISABLE_FEEDBACK=true` | `agent.launch.before agent=codex workspace=<workspace-id> env_added=yes` |

For the terminal path, the host baseline was also measured: the variable was already set before any plugin ran (value redacted).
The table consequently records the measured value and separates it from the hook result.

## Round 1 plugin behavior (historical; superseded by round 2 below)

The plugin is a `trusted-worker` hook with the `workspace:read` capability. On each
`agent.launch.before` call it logs the agent, the resolved workspace identity, and whether the
environment was added. It adds `XERJ_DISABLE_FEEDBACK=true` only when the workspace resolves to
the local host and is not a WSL path. SSH, WSL, runtime, and unknown workspaces pass through
unchanged. The test also verifies that an existing environment entry is preserved.

The workspace identity in launch events can be a repository-and-path composite rather than the
identity returned by `workspace.list`. The plugin resolves that composite by normalized path
before applying the local-host check. Log output uses the resolved identity, so it does not
record the composite path.

## Orca documentation grounding

The `orca-plugin-authoring` hook recipe and host API describe `agent.launch.before` as the place
to change a launch command or add environment entries. The recipe covers agent launcher paths,
including workspace creation and automation, but `terminal.create` is a separate terminal API
and was not observed to fire this hook. This probe therefore treats the live log and terminal
output as authoritative for the measured paths.

The harness currently creates a new worker terminal in `scripts/dispatch` with:

```sh
orca terminal create --worktree "$WORKTREE" --command "$(runtime_command "$RUNTIME")" --json
```

If the harness needs this variable on that path, it should pass the variable through the command
environment at terminal creation time, or use a shared environment builder for both terminal
creation and agent launch. A concrete replacement at the current call site is:

```sh
orca terminal create --worktree "$WORKTREE" \
  --command "env XERJ_DISABLE_FEEDBACK=true $(runtime_command "$RUNTIME")" --json
```

The shared environment builder is the kept option because it gives terminal creation and agent
launch one source of truth. The exact command construction must preserve the runtime-specific
quoting already handled by `runtime_command`.

## Round 2 update

The plugin now adds `XERJ_DISABLE_FEEDBACK=true` for every `agent.launch.before` event. The
workspace lookup is retained only for the log's `workspace_found` field, so local, WSL, SSH,
`runtime:` and unknown launches receive the same constant environment value, and a failed lookup
does not prevent injection. Unit tests cover local, WSL, SSH, runtime, unknown and null workspace
IDs while preserving an existing environment entry.

The hook returns `next(...)` without waiting for that lookup: the lookup runs in the background
with an abort at 500 ms, overlapping launches share one call, and the log line is written when it
settles. Unit tests cover the non-blocking return, the shared lookup with its abort, and the timer
being cleared.

The `orca terminal create --command` path remains outside `agent.launch.before`. `scripts/dispatch`
therefore keeps its launch-command prefix until the harness moves that path to `orca agent launch`.
No live plugin load was performed for this round; the table above records the round 1 live probe,
and the round 2 change is covered by the unit tests and validation command.

## Cleanup and acceptance

Plugin system state was enabled before the probe and remained enabled afterward. The dev plugin
was unloaded, and all probe terminals and throwaway worktrees were removed after measurement.

1. The plugin's unit test passes; `orca plugin validate orca-plugins/launch-env` passes.
2. The probe table has a measured value in every cell, each with its command and log line.
3. After the run: no dev plugin loaded, plugin system state as found, no probe worktrees or terminals left.
4. The diff touches only the files in `writes`. Verified by `git diff --name-only origin/main...HEAD`, whose output must list only paths named in the contract's `writes`; the verification value is that command's output plus the pushed head sha from `git rev-parse HEAD` after the push, recorded in the body of the pull request that lands this record.
