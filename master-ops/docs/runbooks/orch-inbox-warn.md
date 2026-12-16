---
status: active
summary: warns at prompt submission when the orchestration inbox has unacknowledged messages
---

# Orchestration inbox warn hook (`scripts/hooks/orch-inbox-warn.sh`)

Add this block to workspace `.claude/settings.json` under `hooks`:

```json
{
  "UserPromptSubmit": [
    {
      "hooks": [
        {
          "type": "command",
          "command": "bash \"{{OPS_REPO}}/scripts/hooks/orch-inbox-warn.sh\"",
          "statusMessage": "Checking orchestration inbox"
        }
      ]
    }
  ]
}
```

## Behavior

On each turn start, the hook runs `orca orchestration check --peek --json`.
If actionable unacknowledged messages exist, the hook emits one line beginning
`[orch-inbox] unacked=<count>` with up to three subjects truncated to 48 characters and joined
by ` ; `; heartbeat-only queues produce no warning, and a mixed queue adds its heartbeat count.
It invokes the plain `orca` command from `PATH`, so the environment's command path determines
which CLI runs. The hook reads `orca orchestration run-current --json` first and then
`check --peek --json`, both through `scripts/lib/orca_json.py` (loaded by path from the hook's own
location), and hands the two replies to its Python reader in temporary files, never on the command
line, so a large inbox cannot exceed the argument-size limit.

With `orca` on PATH, silence means exactly one thing: `check` succeeded, its reply carried a `messages` list with no
actionable entry, and a Run is bound to the terminal. Every other state prints one line naming the
cause and still exits 0:

- `run-current` failed or was unparsable, or no Run is bound: the line names that cause. When
  `check` also succeeded and holds unread mail, the `unacked=` line is printed and the `run-current`
  cause rides along on it, so mail is never hidden behind a `run-current` failure.
- `check` failed, or its reply was not JSON: the line names `orchestration check failed (code=...)`.
- `check` answered `ok: true` without a `messages` list, or with an entry that is not an object: the
  line says the reply carried no messages list or a malformed message. This is not read as an empty
  inbox.
- The Python reader could not run (`MOGUI_PYTHON` failed to execute): one line on stderr says the
  inbox check was skipped for this call.
- No temporary directory could be made for the replies: the line says so; nothing was read.
- The exception, `orca` is not on PATH: the hook prints nothing and logs a `skip` verdict.

When bound to the wrong Run and that Run has no actionable messages, it prints nothing; that
silence must not be read as an all-clear signal.

## Preconditions and known limits

Precondition: the terminal must be bound to the correct Run.
Measured failure mode: when bound to the wrong Run, the hook can report a nonzero count from
that Run. The script emits no output line when the actionable count is zero, so `unacked=0` is
not a signal this hook produces.
Doctrine order: measure run binding first with `orca orchestration run-current` during
boot, then trust this hook output.

Limit: this hook only runs on turns (`UserPromptSubmit`), so it has no effect in a fully
idle session.
If no turns are submitted, no check runs and no warning appears; waking an idle session
remains a human action.

When an ack-chained monitor drains the inbox, this hook reads zero in steady state. It remains
the inbox surface during boot, post-compaction, before a monitor is armed, and on fresh installs;
a nonzero count while a monitor is supposedly armed is a silent-failure cross-check.

Evidence: three instance validations across two workspaces on 2026-08-03 and 2026-08-04,
provenance joint measurement.
