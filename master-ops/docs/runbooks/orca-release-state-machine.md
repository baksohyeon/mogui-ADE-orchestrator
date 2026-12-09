---
status: active
summary: state machine for detecting and responding to Orca releases before dispatch
---

# Orca Release Response State Machine

## Scope

`scripts/orca-release-check` measures the installed Orca version,
the CLI surface, smoke behavior for commands called by the harness or changed
watched commands, and the
authoritative Orca changelog and orchestration documentation. The boot
self-check invokes it once, and `scripts/dispatch` invokes it again
when the cached passing version is absent or has changed.

The check uses `ORCA_BIN` when set and `orca` otherwise. It reads the version
from `orca status --json`, writes the measured state to
`~/.mogui/orca-release-state.json` by default, and serializes checks with the
adjacent lock file. A report path can be supplied with `--report`.

## States

| State | Meaning |
|---|---|
| R0 verified | Installed version equals the verified baseline version. |
| R2 measured-harmless | Surface diff and smoke ran; no watched command broke. |
| R3 measured-breaking | At least one watched command failed its smoke, or a removal notice names a command we call. |
| R5 unmeasurable | Orca, network, or docs could not be read. |

A smoke emitted as `selector_not_found` or `no_active_terminal` with
`ORCA_TERMINAL_HANDLE` unset records `unmeasured` and names the missing terminal
context. With a terminal handle set, those selector errors are `broken` and give
R3. A `run_required` error records `unmeasured` only after
`orca orchestration run-current --json` confirms that no Run is bound to the
caller (see [the measured Run requirement](dispatch-smoke.md#orca-vocabulary-measured-for-this-contract)).
A bound Run or an unreadable binding check keeps the smoke `broken`.
JSON-first failures use their emitted `error.code`; a code mentioned inside an
internal error's message keeps that internal error `broken`.
With readable docs, a changed watched command left unmeasured gives R5 only
when no command is broken. A broken command takes precedence as R3 with exit 1.
An unchanged command keeps its skip visible in the report. Run the check from
a terminal with the required Run binding to measure context-dependent calls.

The command exits 0 for R0 and R2, 1 for R3, and 2 for R5. A docs R5 keeps
the measurable surface verdict visible, changes the overall state to R5, and
sets the exit to 2 whether or not the surface was measurable. The report
retains the docs R5 alongside the surface evidence.

## Invariants

I1. A dispatch never starts after an observed R3 without the master seeing the
report. The dispatch wrapper runs the check first. R3 refuses work that uses a
broken command and warns for other work. R5 is reported and dispatch retries at
the next trigger because the surface is unmeasurable.

I2. The baseline moves only from R2. A refresh carries the smoke evidence and
the measured version.

I3. The report names every watched command with its verdict. A command without
a smoke result is `unmeasured`, never `ok`.

I4. A removal notice found in docs is matched against the commands the harness
calls, not only the watched list.

## Transitions

| From | Event | To | Effect |
|---|---|---|---|
| R0 | Version differs at boot or before dispatch | R2, R3, or R5 | Run the full check, write the measured result, and report the evidence. |
| R2 | Baseline is refreshed | R0 | The verified version becomes the cached passing version. |
| R3 | Fix is merged and the re-check passes | R0 | Resume the verified state. |
| Any state | Orca restarts with another version mid-session | R2, R3, or R5 | The pre-dispatch trigger catches the new version and records the measured result. |

## Trigger behavior

At boot, `harness-selfcheck.sh` prints the normal `Orca:` installation line
and an `Orca release:` state line. R3 is a warning and R5 is informational so
the remaining boot evidence remains available. Neither state silently prints
an OK verdict. Existing generated operations repositories adopt the checker
and tests through the normal template process. Their instance-owned self-check
needs the manual state-root update described under test isolation below.

Before dispatch, the wrapper reads the state file. A matching R0 or R2 version
takes the cached path. A changed version runs the full check before task-create
or terminal create. A broken command used by the wrapper blocks that dispatch;
an unrelated break remains visible in the report and the requested work can
continue under the existing gate. When the release checker is unavailable or
returns R5, dispatch reports the measurement gap and continues so the next
trigger can retry.

When the full release check runs, the dispatch gate fetches both authoritative
docs pages, the changelog and the orchestration page. Each request has a 10
second timeout. Set `ORCA_RELEASE_SKIP_DOCS=1` only when the environment cannot
reach those pages; the surface and smoke checks retain their normal behavior,
while the skipped docs evidence is intentionally outside that invocation. A
skipped docs scan is R5 with exit 2, so it cannot refresh the baseline or write
a passing cached state.

## Reachable bad states

The test suite covers an Orca restart between boot and dispatch, concurrent
checks against one state path, a network failure while the CLI remains
available, and a JSON field removed while the command help text is unchanged.
The lock prevents a concurrent check from leaving a partial JSON state file,
and the checker version invalidates a cached state produced by an older smoke
contract.

## Test isolation

`harness-selfcheck.sh` resolves its state root from `MOGUI_STATE_DIR`, then
`STATE_DIR`, then `~/.mogui`. Its version record, release state, lock, and report
share that root. Explicit `ORCA_RELEASE_STATE` and `ORCA_RELEASE_REPORT` paths
override the corresponding release files.

Existing installs must apply this state-root block to their instance-owned
`scripts/harness-selfcheck.sh` by hand; template adoption skips that file:

```bash
STATE_DIR="${MOGUI_STATE_DIR:-${STATE_DIR:-$HOME/.mogui}}"
```

Use that root for `orca-version.txt` and its directory creation, and for the
release state and report defaults while retaining the explicit release-file
overrides. `test-selfcheck-state-isolation.sh` fails until this manual update is
present. Dispatch reads `MOGUI_STATE_DIR` and otherwise uses `~/.mogui`.
For boot and dispatch to share a relocated state root, set `MOGUI_STATE_DIR`
to an absolute path to an existing directory, as dispatch requires.
`STATE_DIR` alone moves only the self-check.

Each self-check and release-check test exports its own scratch `HOME`,
`MOGUI_STATE_DIR`, `STATE_DIR`, `ORCA_RELEASE_STATE`, and `ORCA_RELEASE_REPORT`.
Keep the state directory outside the scratch home's `.mogui` directory so a
default-path write remains observable. A hand-run suite also needs a scratch
home for tests that exercise other home-relative hooks.

The `shell-tests` and `rendered-shell-tests` jobs in `.github/workflows/gates.yml`
set `HOME` to a fresh directory under `RUNNER_TEMP` and put `MOGUI_STATE_DIR`
beside its `.mogui` directory. After each test, `scripts/lib/seat-state-guard.sh
check SCRATCH_HOME LABEL` fails if `orca-release-state.json` or `orca-version.txt`
appears under that scratch `.mogui`. It names the file and test, then removes the
hit so the next test gets its own attribution. The final `always()` check labels
unattributed writes as unmeasured. CI bases its verdict solely on the job's
scratch home; concurrent activity in the operator's home cannot affect it.

`test-orca-release-check-isolation.sh` exercises caller-context classification
and the scratch-home guard against removal mutants. `test-selfcheck-state-isolation.sh`
checks state-root precedence and every test's isolation exports against removal
mutants. After every test, the test jobs check the job's scratch home for
`orca-release-state.json` and `orca-version.txt`.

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
