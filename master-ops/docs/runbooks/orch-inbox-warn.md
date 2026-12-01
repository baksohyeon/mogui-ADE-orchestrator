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
If actionable unacknowledged messages exist, the hook reports their count and up to three
truncated subjects. Heartbeats alone produce no warning because a heartbeat proves liveness
and asks nothing of the master; when both kinds are queued, the line also reports the heartbeat
count. Empty, invalid, unavailable, or failed checks remain fail-open and print nothing.
It resolves the Orca CLI the same way onboarding preflight does: `ORCA_CLI_COMMAND` when
set, then `orca-dev` when `ORCA_DEV_REPO_ROOT` is set, then `orca`.
Keep that order in sync with onboarding preflight and dispatch-gate when the Orca
resolution contract changes; this hook is copied into generated operations repositories,
so it cannot import runtime-local helper code after installation.
If unacknowledged messages exist, it injects one line with `unacked=<count>` and up to
three subject lines, each truncated to 48 characters.
If the queue is empty, `orca` is missing, output is invalid, or command execution fails,
it prints nothing and exits 0.

## Preconditions and known limits

Precondition: the terminal must be bound to the correct Run.
Measured failure mode: when bound to the wrong Run, the hook can report `unacked=0`,
which confirms a bad assumption instead of correcting it.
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
