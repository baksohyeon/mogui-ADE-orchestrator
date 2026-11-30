---
status: active
summary: state machine for detecting and responding to Orca releases before dispatch
---

# Orca Release Response State Machine

## Scope

`scripts/orca-release-check` measures the installed Orca version,
the CLI surface, smoke behavior for commands called by the harness, and the
authoritative Orca changelog and orchestration documentation. The boot
self-check invokes it once, and `scripts/dispatch` invokes it again
when the cached passing version is absent or has changed.

The check uses `ORCA_BIN` when set and `orca` otherwise. It writes the measured
state to `~/.mogui/orca-release-state.json` by default and serializes checks
with the adjacent lock file. A report path can be supplied with `--report`.

## States

| State | Meaning |
|---|---|
| R0 verified | Installed version equals the verified baseline version. |
| R1 changed-unmeasured | Installed version differs from the baseline; nothing has been measured yet. |
| R2 measured-harmless | Surface diff and smoke ran; no watched command broke. |
| R3 measured-breaking | At least one watched command failed its smoke, or a removal notice names a command we call. |
| R4 fix-in-flight | A template issue and a fix worker exist for R3. |
| R5 unmeasurable | Orca, network, or docs could not be read. |

The command exits 0 for R0 and R2, 1 for R3, and 2 for R5. A docs R5 keeps
the surface verdict visible and changes the overall exit to 2 when the surface
is also R5. The report retains the docs R5 when the surface is measurable.

## Invariants

I1. A dispatch never starts in R1 or R3 without the master seeing the report.
The dispatch wrapper runs the check first. R3 refuses work that uses a broken
command and warns for other work.

I2. The baseline moves only from R2. A refresh carries the smoke evidence and
the measured version.

I3. The report names every watched command with its verdict. A command without
a smoke result is `unmeasured`, never `ok`.

I4. A removal notice found in docs is matched against the commands the harness
calls, not only the watched list.

## Transitions

| From | Event | To | Effect |
|---|---|---|---|
| R0 | Version differs at boot or before dispatch | R1 | Write state and run the check. |
| R1 | Check finds no breakage | R2 | Report evidence and refresh the baseline. |
| R1 | Check finds breakage | R3 | Report evidence; the master opens an issue and drafts a fix contract. |
| R1 | Measurement cannot be completed | R5 | Report the reason; dispatch warns and retries at the next trigger. |
| R2 | Baseline is refreshed | R0 | The verified version becomes the cached passing version. |
| R3 | Issue and worker are dispatched | R4 | Track the fix worker until its re-check passes. |
| R4 | Fix is merged and the re-check passes | R0 | Resume the verified state. |
| Any state | Orca restarts with another version mid-session | R1 | The pre-dispatch trigger catches the new version. |

## Trigger behavior

At boot, `harness-selfcheck.sh` prints the normal `Orca:` installation line
and an `Orca release:` state line. R3 is a warning and R5 is informational so
the remaining boot evidence remains available. Neither state silently prints
an OK verdict.

Before dispatch, the wrapper reads the state file. A matching R0 or R2 version
takes the cached path. A changed version runs the full check before task-create
or terminal create. A broken command used by the wrapper blocks that dispatch;
an unrelated break remains visible in the report and the requested work can
continue under the existing gate.

## Reachable bad states

The test suite covers an Orca restart between boot and dispatch, concurrent
checks against one state path, a network failure while the CLI remains
available, and a JSON field removed while the command help text is unchanged.
The lock prevents a concurrent check from leaving a partial JSON state file.

## Baseline refresh procedure

Run a report and inspect every command verdict:

```console
$ scripts/orca-release-check --check --report /tmp/orca-release.md
```

Refresh only after the result is R2:

```console
$ scripts/orca-release-check --check --refresh-baseline
```

An R3 or R5 result leaves the baseline byte-identical. Keep the report and the
baseline diff with the change record. The current template baseline was
refreshed on 2026-11-30 from Orca 1.4.282 after a passing R2 report, with 29
commands listed and smoke evidence recorded for each changed command.
