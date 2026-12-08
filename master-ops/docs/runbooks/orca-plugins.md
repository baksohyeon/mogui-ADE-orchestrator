# Orca plugin installation and template runbook

This runbook describes the permanent installation path for the template plugin at
`orca-plugins/launch-env`. The commands below are documented for an installer; round 2 did not
install or enable the plugin on the current Orca host.

## Permanent installation

Use the plugin folder as the install source. The command is supported by `orca plugin --help`,
which lists `install` as `Install a plugin from a catalog, a Git repository or a folder` and
accepts a `dir` source. The authoring CLI reference gives the same command shape:

```sh
orca plugin inspect orca-plugins/launch-env --json
orca plugin install orca-plugins/launch-env --json
```

`plugin inspect` is the preflight source for the plugin's `contentHash`, requested capability,
execution profile and hook contribution. The inspected plugin currently requests
`workspace:read`, runs as `trusted-worker`, and contributes `agent.launch.before`.
The inspect response records the content hash for the exact folder being installed; it does not
turn that hash into an approval token. The approval token must come from the
`approval_required` response for the exact install or enable command.

Code plugins require approval. If `plugin install` returns `approval_required`, use the exact
`error.data.command` Orca prints, or rerun the equivalent command with the fingerprint Orca
returned for this exact inspected content:

```sh
orca plugin install orca-plugins/launch-env --approve <fingerprint> --json
```

If the plugin is already installed but disabled, enable that installed key with the approval
fingerprint returned for the current plugin content:

```sh
orca plugin enable local.launch-env --approve <fingerprint> --json
```

Do not derive or reuse a fingerprint from another plugin version, file set or capability grant.
The plugin CLI help and authoring reference state that the fingerprint is bound to those values;
an approval change produces `approval_stale` and a new command.

Before relying on an installation, confirm the plugin system is on (`orca plugin --help` names the
command that reports and sets it). An install that finishes while the system is off leaves the
plugin present but inert, and the activation check below fails until the system is turned on.

The installed plugin record and its approval are the permanent state. With the plugin system on,
an installed and approved plugin is eligible to start again after an Orca restart. If the plugin
system is off, the installation remains present but no plugin runs until the system is turned on.
The development-folder route is not the permanent installation path. Round 2 did not install or
restart Orca, so restart behavior is documented from the CLI reference rather than measured here.

Sources used for these commands:

- `orca plugin --help`: `install`, `enable`, and `inspect` subcommands.
- `orca plugin install --help`: folder sources, `--approve <fingerprint>`, and approval-before-write behavior.
- `orca plugin inspect --help`: validation and content hashing before loading.
- `orca skills get orca-plugin-authoring --reference references/cli.md`: install, approval, persistence and audit guidance.
- `orca skills get orca-plugin-authoring --reference references/manifest.md`: `trusted-worker` and hook manifest requirements.
- `orca skills get orca-plugin-authoring --reference references/recipes.md`: hook behavior and the trusted-worker shape.

## Upgrading an installed template

An installation is a copy, so a template upgrade copies the new `orca-plugins/launch-env` folder and
`docs/runbooks/orca-plugins.md` in. Three steps follow the copy:

1. Re-run `orca plugin inspect` and `orca plugin install` for the folder. The content hash changed,
   so the earlier approval is stale; replay the `error.data.command` Orca returns, as above.
2. Run `orca plugin restart local.launch-env` so the next launch starts the new worker.
3. Run `scripts/runbook-index --write` from the installation root, then verify that the copied
   `orca-plugins.md` appears in `docs/runbooks/README.md`. The index is maintained per installation.

Then repeat the activation proof below.

## Template installer procedure

An installed template contains the plugin at this path relative to the template root:

```text
orca-plugins/launch-env/
  orca-plugin.json
  src/worker.ts
  src/worker.test.ts
```

An installer runs the following checks and commands from the template root:

```sh
PLUGIN_DIR=orca-plugins/launch-env
orca plugin validate "$PLUGIN_DIR" --json
orca plugin inspect "$PLUGIN_DIR" --json
orca plugin install "$PLUGIN_DIR" --json
```

When the install response is `approval_required`, the installer follows its returned command:

```sh
orca plugin install "$PLUGIN_DIR" --approve <fingerprint> --json
```

If the installed record is present but disabled, run the enable command once without
`--approve`, read the `approval_required` response, and replay its returned
`error.data.command` unchanged. That is the only source of the fingerprint:

```sh
orca plugin enable local.launch-env --approve <fingerprint> --json
```

The installer proves activation with a throwaway worktree and a normal agent launch. Create the
worktree with `orca worktree create --name <throwaway-name> --json` and take `<worktree-id>` from
its response. The launch response carries `<terminal-handle>`. Read the terminal and the plugin
log before cleanup, then remove the terminal (`orca terminal close --terminal <terminal-handle>`)
and the worktree (`orca worktree rm --worktree <worktree-id>`); check each command's `--help`
for the exact flags on this Orca version. Because a host can already export
`XERJ_DISABLE_FEEDBACK=true`, first run `printenv XERJ_DISABLE_FEEDBACK` in a plain terminal of
that host: if it prints `true`, the shell value proves nothing and only the plugin log line
counts. Check both the agent shell and the plugin log:

```sh
orca agent launch --agent codex --surface terminal --worktree <worktree-id> \
  --prompt 'printf XERJ_DISABLE_FEEDBACK=; printenv XERJ_DISABLE_FEEDBACK' --json
orca terminal read --terminal <terminal-handle> --json
orca plugin logs local.launch-env --json
```

The activation check passes only when the agent shell shows
`XERJ_DISABLE_FEEDBACK=true` and the plugin log contains one matching line of this form:

```text
agent.launch.before agent=codex workspace=<workspace-id> workspace_found=yes env_added=yes
```

The hook continues the launch first and writes its log line when the `workspace.list` lookup settles,
so read the plugin log after the launch, not before: the line can arrive up to 500 ms late
(`LOOKUP_TIMEOUT_MS` in `src/worker.ts`). A lookup failure or timeout still injects the variable
and logs `workspace_found=no`; that is a failed proof, not a pass, because the plugin keeps the
launch moving rather than blocking it. Retry the launch only when the host answers `workspace.list`
within 500 ms. For a slower host, agent shell output confirms that the variable was present, but it
is activation proof only when the plugin log later records `workspace_found=yes` and `env_added=yes`.
Record `workspace_found=no` as failed activation proof and retain the launch response from
`orca agent launch --json` with the plugin log line; the listed commands do not capture the
lookup response or its duration, so do not describe this record as timing proof.
Launches that overlap one lookup share its answer, so a slow host holds at most one `workspace.list`
call open.

`orca terminal create --command` is not an activation check for this plugin because that API did
not fire `agent.launch.before` in the live probe. The installer should use `orca agent launch` for
the check until the harness moves its terminal creation path to that API.

For the same reason the plugin does not cover dispatch workers: `scripts/dispatch` creates their
terminal with `orca terminal create`. It adds `XERJ_DISABLE_FEEDBACK=true` to the worker command
only when `WORKER_ACTOR` is set (the `worker_actor_prefix` assignment inside the
`if [ -n "${WORKER_ACTOR:-}" ]` block in `scripts/dispatch`). A dispatch with an empty
`WORKER_ACTOR` gets the variable from neither dispatch nor the hook, so that terminal-created
worker runs without it. The hook covers launches Orca routes through `agent.launch.before` only.
