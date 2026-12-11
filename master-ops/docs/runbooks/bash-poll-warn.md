---
status: active
summary: explains poll warning hook wiring, categories, and fire-log fields
---

# bash-poll-warn hook runbook

## What it does

`scripts/hooks/bash-poll-warn.sh` is a fail-open `PreToolUse(Bash)` hook. It
detects hand-rolled poll loops and prints one warning for each poll kind while
leaving the command's exit status at zero.

The hook recognizes these patterns:

- `while true` combined with `sleep`
- `sleep <n>` chained with an inbox, Git, pull request, or HTTP state check
- a `while` loop containing `sleep` and one of those state checks

The warning names the event-driven helper for inbox polls, `orca automations
watch-pr` or a bounded wait for pull request polls, and a bounded wait for Git
and HTTP polls. It writes one fire record on every invocation, including pass,
warn, and skip verdicts.

## Host settings wiring

Wire the hook in the host settings file used by the active runtime. A Claude
settings file may live at `.claude/settings.json` in the project or at
`~/.claude/settings.json` globally:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash \"{{OPS_REPO}}/scripts/hooks/bash-poll-warn.sh\"",
            "statusMessage": "Checking for hand-rolled poll loops"
          }
        ]
      }
    ]
  }
}
```

Settings hooks are inert until the host session restarts. A settings change
does not take effect in the current conversation.

## Fire-log fields

Each invocation appends to the configured hook fire log, defaulting to
`$HOME/.mogui/hook-fire-log.jsonl`:

- `ts`: Unix timestamp
- `hook`: `bash-poll-warn`
- `event`: `PreToolUse(Bash)`
- `cwd`: working directory
- `runtime_hint`: optional value from `MOGUI_RUNTIME_HINT`
- `session_kind`: `master`, `worker`, or `unknown`
- `verdict`: `pass`, `warn`, or `skip`

Set `MOGUI_HOOK_FIRE_LOG` to a scratch path when testing. The log supports
measurement of how often the warning fires and which poll categories occur.

## Related docs

- `docs/runbooks/loop.md` describes the loop workflow and inbox recovery.
- `docs/runbooks/worker-wait.md` describes dispatch liveness.
- `docs/charter/08-boot-hooks-observability.md` defines hook wiring and
  observability boundaries.
