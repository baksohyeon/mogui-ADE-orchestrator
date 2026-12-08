# Launch Environment Probe

This plugin observes `agent.launch.before`, records the agent and whether the workspace was
found, and adds `XERJ_DISABLE_FEEDBACK=true` to every launch environment. Local, WSL, SSH,
runtime, unknown and null-workspace launches all receive the same constant value. The hook
continues the launch without waiting for the workspace lookup, which only feeds the log line.
Scope: launches Orca routes through `agent.launch.before` only; `orca terminal create` does not
fire it. `scripts/dispatch` adds the variable to a dispatch worker only when `WORKER_ACTOR` is
set; otherwise neither dispatch nor this hook covers that worker. `orca plugin
test .` runs `src/worker.test.ts` with `orca/testing`.

## Develop

```sh
orca plugin validate .
orca plugin dev load .
```

Orca names the publisher after where the plugin is installed from: the GitHub or GitLab owner of
its repository, or `local` for a folder. See
https://github.com/stablyai/orca/blob/main/docs/reference/plugin-authoring.md.
