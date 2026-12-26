---
status: active
summary: defines clean succession, handshake evidence, and retirement steps
---

# Succession Boot Card

## System Summary

- Normal operation is continue-and-compact. Promote accepted knowledge, active tracks, and open decisions into the issue tracker or Git so only disposable context is lost.
- Succession is a clean-spawn procedure triggered by explicit user instruction. Automatic succession is not allowed.
- After compaction or clear, first reload issue-tracker context and reconfirm active tracks.
- The context monitor's 70-90% band is measured against the statusline bridge's `threshold_tokens` denominator, 967000 for the pinned 1M window after its 33K bridge reserve, so 70% is about 677K and 90% about 870K tokens; it is advisory for a succession proposal and has no token-count trigger. The band uses the monitor's configured `context_warning_threshold` and `context_critical_threshold` values when those thresholds are configured. The CI-safe check uses 30% remaining for warning and 10% remaining for critical in its fixture; the template does not configure those thresholds in an installed monitor, so the 1M pin alone does not set them.

## Clean Succession Procedure

1. Current master: run `{{OPS_REPO}}/scripts/memory-curate --apply --memory-dir "{{OPS_REPO}}/memory" --config "{{OPS_REPO}}/config/instance-runtime.json"` for the Git memory bodies. Exit 0 means clean or informational-only findings; record any INFO lines and continue. Exit 1 means a blocking WARN or an ordinary input refusal remains; exit 2 means the input could not be measured, a write failed, or `--apply-proposal` was used without `--answer` or `--answered-on`. Record the named violation or stderr message, resolve it or wait for the lock, and rerun before continuing. Then run a promotion audit for accepted knowledge, active tracks, open decisions, and unresolved acceptance evidence.
2. Current master: spawn a clean successor using the recorded seat path when it resolves exactly one live workspace; pass an explicit workspace selector for recovery placement, then provide the kickoff file, root `{{WORKSPACE_ROOT}}`, model `{{MODEL_ID}}`, and machine-readable response when the host supports it. The predecessor-written kickoff must carry this card's path (`docs/runbooks/succession-boot-card.md`) and contain no clock time. The successor launch argv carries one short instruction that names the absolute kickoff path; text-only callers persist the body under `<successor root>/.orca/successor-kickoffs/` before the terminal is created. During succession, `master-succeed spawn` appends the measured `Spawned at <time> by master-succeed.` line after the spawn; a founding spawn leaves the kickoff byte-identical for Step 8 verification. Keep seconds in JSON and quote `spawned_at` to the minute in the one-line retirement note, and no kickoff sentence overrides this card (#320).
3. Current master: verify successor liveness by session artifact and process evidence, leave a one-line retirement note, and freeze. When the kickoff file is tracked in the operations repository, commit the note together with it: `master-succeed spawn` appends its `Spawned at <time> by master-succeed.` line to the kickoff, so stage the kickoff with the note before the commit. A note committed alone leaves that line unstaged, and the next `git pull --rebase` refuses (`error: cannot pull with rebase: You have unstaged changes.`).
4. Successor: before any measurement, tell the owner in one line that the predecessor stays alive until the handshake and when to expect it; bind a non-legacy coordinator Run to this session and verify the binding before declaring Role State (the Run must be durable and bound to this terminal, not a handle that will die with restart or relocation); measure the actual model field; capture the placement evidence three-set; ensure the terminal record carries `process_id` or pass `--target-pid`, pass the measured tty with `--target-tty`, and run `{{RUNTIME_ROOT}}/scripts/master-succeed retire --execute` to reach CLOSED, not CLOSED_PARTIAL, before the test and drift sweep, because the handshake needs only identity, the operations `main` sha, and the Run binding, and whatever the sweep finds goes into the lineage entry rather than the predecessor's flush (measured 2026-10-01: 17 minutes from spawn to CLOSED with the sweep first); then append a concise entry to `docs/lineage/MASTER-LINEAGE.md`.

When retiring with `{{RUNTIME_ROOT}}/scripts/master-succeed boot` instead of `retire`, it takes `--session-id <own session id>`. On Claude Code, `<own session id>` is the file name, without `.jsonl`, of this session's own transcript in the seat's project folder (the folder of this session's tool-results path names it). Boot uses it to tell its own transcript from the predecessor's; with a wrong value its own transcript can count as a newer candidate, so a transcript FIN can be refused at step 5 (template #570); a FIN read from the screen is accepted whatever the value.

Placement evidence three-set:

1. host pane or worktree selector matches the intended workspace
2. process current working directory is under `{{WORKSPACE_ROOT}}`
3. session artifact or log path belongs to the expected workspace/session namespace

## Self-Check

Run `scripts/harness-selfcheck.sh` from the ops repository as part of step 4's measurement, before
declaring Role State. Its exit code decides what happens next (#336 item 2: a warning that never
changed this exit code used to read as a pass to a step that only checks for non-zero):

| Exit | Meaning | Action |
|------|---------|--------|
| 0 | Clean: no gap, no blocking warning | Continue |
| 1 | A hard gap (Orca, skill, hook, tracker, card/twins, template), or a `BLOCK:` warning on its own | Stop. Fix the named gap, and for every `BLOCK:` line the summary counts fix what the line names (or tell the owner why the boot continues without it), then rerun before continuing |
| 2 | Could not measure (an unreadable settings file, or the script could not cd to the workspace root); it wins over everything | Stop. Fix the blocker, then rerun |
| 3 | A seat failure (misseated, undecided, ambiguous, or could not check); it wins over exit 1 and over blocking warnings | Halt the boot. Do not continue: report the `Seat:` line to the owner, fix the seat, then rerun |

A `BLOCK:` line is any measured blocking warning, whatever its prefix (`Infra:`, `Memory:`, `Template:`, or `Tracker:`): a required-infra probe that failed or is incomplete, a memory curator that could not measure or found an injection-budget violation, a template line that did not format, or a tracker Dolt remote that is missing or unreachable. On its own it exits 1, so it is never a pass.

A line tagged `INFO:` never changes the exit code; the boot is correct without it, but read it anyway
(for example a stale "Master seat (workspace id)" record to correct in `docs/runbooks/role-state.md`).

## Retirement Completion And Revival Checks

Retirement of a session is complete only when three disappearances are measured, not when a close command returns: the process (pid gone), the host pane (no live handle in the host's terminal list), and the tty (device and login chain gone). Close command return values have been wrong in both directions on real hosts; the measurement decides.

A frozen session stays resumable forever, from any terminal the agent CLI runs in, including a phone or a remote machine. Measured live: four retired masters were revived at once by a mobile resume, attached to ttys outside the host runtime where pane doctrine cannot see them. Therefore:

- At boot, and whenever the owner reports stray sessions, scan running agent processes for the session ids recorded in `docs/lineage/MASTER-LINEAGE.md`. Resume arguments differ per agent CLI, so the key is the session id itself in the process argv, not any one CLI's flag.
- On a hit, in order: read the revived session's own record for activity since freezing (tool calls, repository writes); recover any unanswered owner instruction into the current master; terminate the agent process; hang up the hosting terminal chain; confirm the tty is gone. A shell with other children gets its children measured first.

## Accident Recovery

Process death, host restart, stale UI handle, or accidental pane closure is not succession. First try same-session resume after proving no live duplicate process owns the session. If host runtime state is stale, recover the host, reacquire the handle, and verify connected state before continuing.

## Invariants And Traps

- Measure both configured model flag and actual session model field.
- A boot measurement is a snapshot. A recent-turn probe cannot see a change that happened earlier and then settled, so at succession audit walk the whole transcript with `{{RUNTIME_ROOT}}/scripts/model-drift-audit`. Exit 2 means undecidable; do not read it as a pass.
- The successor cwd must be the workspace root or an explicitly approved orchestrator root.
- Never double-start the same session. Resume only after proving the previous process is gone.
- UI pane titles and status lines are hints, not placement evidence.
- The monitor namespace is `{{MONITOR_NS}}`.
- Do not spawn a successor without a promotion audit.
