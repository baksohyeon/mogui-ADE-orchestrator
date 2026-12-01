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
Empty, invalid, unavailable, or failed checks remain fail-open and print nothing.
It resolves the Orca CLI the same way onboarding preflight does: `ORCA_CLI_COMMAND` when
set, then `orca-dev` when `ORCA_DEV_REPO_ROOT` is set, then `orca`.
Keep that order in sync with onboarding preflight and dispatch-gate when the Orca
resolution contract changes; this hook is copied into generated operations repositories,
so it cannot import runtime-local helper code after installation.
If the queue is empty, `orca` is missing, output is invalid, or command execution fails,
it prints nothing and exits 0.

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
