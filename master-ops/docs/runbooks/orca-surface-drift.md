---
status: active
summary: compares the Orca CLI surface and command smoke with its stored baseline
---

# Orca CLI Surface Fingerprint Drift Runbook

## What This Checks

`scripts/orca-release-check` measures the Orca CLI surface this master depends on, comparing current state against a stored baseline and smoking the union of current harness calls and changed watched commands. The legacy fingerprint helper remains available for focused surface diagnostics. The release check monitors:

- `appVersion` from `orca status --json`
- `schemaVersion` and `commandCount` from `orca agent-context --json`
- Per-command digests and help or JSON smoke verdicts for the commands extracted from the harness scripts

The watched commands are the surfaces called by master scripts and runbooks: `status`, `agent-context`, all `orchestration` subcommands, all `terminal` subcommands, all `worktree` subcommands, and `repo` subcommands.

## Exit Codes

| Exit | Meaning | Action |
|------|---------|--------|
| 0 | R0 verified or R2 measured-harmless | No baseline refresh is needed for R0. Refresh only after an R2 report. |
| 1 | R3 measured-breaking | Review the report, update affected scripts, and dispatch the fix worker under the existing issue and merge rules. |
| 2 | R5 unmeasurable | Restore Orca or network access and retry. The report keeps the measurable surface evidence and names the missing part. |

## On Drift (Exit 1)

When the release check reports R3:

1. Read the report to identify the changed version, surface digest, broken smoke, or docs notice.
2. For each broken command or command named by a docs notice, run `orca <command> --help`; run the JSON smoke only for `status`, `agent-context`, names ending in ` list`, ` show`, ` current`, `-list`, `-show`, or `-current`, and calls with `--peek`.
3. Update scripts or runbooks that depended on the old shape and keep the report with the change record.
4. Open the template issue and draft the fix-worker contract before dispatching the worker.
5. Refresh the baseline only after a new R2 report.

**Caution:** Refreshing the baseline without the smoke evidence converts a real warning into a silent pass. The release check refuses the refresh unless the current result is R2.

## On Measurement Failure (Exit 2)

If the check exits 2:

1. Verify Orca is running: `orca status --json` should return JSON.
2. Verify `orca agent-context --json` is available (should return schema with `schemaVersion`, `commandCount`, `commands`).
3. Re-run the check: `scripts/orca-release-check --check --report /tmp/orca-release.md`

The check does not print the unchanged line on exit 2, so a green-looking pass during a measurement failure is impossible.

## Raising minimumAppVersion

To raise `minimumAppVersion`, use a candidate Orca build whose `appVersion` differs from the stored baseline; an equal-version run returns R0, or R3 when the candidate is below the minimum, and records no smoke entries or baseline change. Measure every watched command on the candidate build, edit `scripts/orca-surface-baseline.json`, run `scripts/orca-surface-check.sh .` to validate the declared minimum, run `scripts/orca-release-check --check --refresh-baseline` to record the smoke baseline, and add a dated entry to this runbook's Baseline Refresh Log. The log entry must record the new minimum, the app version that produced the baseline, and the watched-command count. Update the preflight and documentation evidence in the same change, and restamp existing installations so they receive the new gate.

## Integration with Dispatch and Runbooks

This check is run at instance-harness boot and before dispatch to detect Orca upgrades or mid-session surface changes before they break a script mid-call. An unmeasurable R5 result is reported and dispatch retries at the next trigger. The state-machine runbook defines the response to the emitted R0, R2, R3, and R5 results.

## Baseline Refresh Log

This section records when the baseline was refreshed after verification:

- 2026-08-03: Initial baseline created and verified (appVersion 1.4.164, schema v1, 24 watched commands).
- 2026-11-14: Baseline refreshed from the installed candidate (minimumAppVersion is labelled lowest measured, schema v1, 29 watched commands).
- 2026-11-30: `orca-release-check` measured Orca 1.4.282 at R2 and refreshed the baseline with 29 watched commands and smoke evidence for every changed command.
