# Orca launch environment hook probe

Measured 2026-12-04 (KST) with Orca 1.4.288. The probe used the local development plugin
`local.launch-env`, loaded with `orca plugin dev load`; it was not published or enabled as an
installed plugin.

## Result

The `agent.launch.before` hook reached both measured `orca agent launch` paths and the
`orca worktree create --agent codex` launch. It did not reach `orca terminal create`.

The `terminal create` command printed `true`, but the worker host already had
`XERJ_DISABLE_FEEDBACK=true` before that command. Therefore that printed value is not evidence
that the plugin changed the terminal environment.

| Path | Command | Hook fired | Variable seen | Evidence |
| --- | --- | --- | --- | --- |
| Agent launch, Codex | `orca agent launch --agent codex --surface terminal --worktree <probe-worktree> --prompt 'Run printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK and exit.'` | Yes | `XERJ_DISABLE_FEEDBACK=true` | `agent.launch.before agent=codex workspace=identity:wt2:local:8f8a58b5-fe05-4035-9c23-11d9b4f95558 env_added=yes` |
| Agent launch, Claude | `orca agent launch --agent claude --surface terminal --worktree <probe-worktree> --prompt 'Run printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK and exit.'` | Yes | `XERJ_DISABLE_FEEDBACK=true` | `agent.launch.before agent=claude workspace=identity:wt2:local:8f8a58b5-fe05-4035-9c23-11d9b4f95558 env_added=yes` |
| Terminal creation | `orca terminal create --worktree <probe-worktree> --command 'printenv XERJ_DISABLE_FEEDBACK; exec $SHELL'` | No | `true` | No new `agent.launch.before` plugin log line appeared after the command; the command output was `true`. |
| Worktree creation with agent | `orca worktree create --name launch-env-create-final --agent codex --surface terminal --prompt 'Run printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK and exit.'` | Yes | `XERJ_DISABLE_FEEDBACK=true` | `agent.launch.before agent=codex workspace=identity:wt2:local:42a0aa24-cc27-47d3-aada-16e6d1171e31 env_added=yes` |

For the terminal path, the host baseline was also measured as `XERJ_DISABLE_FEEDBACK=true`.
The table consequently records the measured value and separates it from the hook result.

## Plugin behavior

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

The `orca terminal create --command` path remains outside `agent.launch.before`. In the template,
`scripts/dispatch:3208-3209` passes `runtime_command` directly to terminal creation, so
this round leaves that integration unchanged. A future dispatch change can use the concrete
environment-prefixed command shown above while preserving the runtime-specific quoting.
No live plugin load was performed for this round; the table above records the round 1 live probe,
and the round 2 change is covered by the unit tests and validation command.

## Cleanup and acceptance

Plugin system state was enabled before the probe and remained enabled afterward. The dev plugin
was unloaded, and all probe terminals and throwaway worktrees were removed after measurement.

1. The plugin's unit test passes; `orca plugin validate orca-plugins/launch-env` passes.
2. The probe table has a measured value in every cell, each with its command and log line.
3. After the run: no dev plugin loaded, plugin system state as found, no probe worktrees or terminals left.
4. The diff touches only the files in `writes`; the pushed head sha.
