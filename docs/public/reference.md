This reference summarizes the executable scripts in this repository. The table is written by hand from each script's own `--help`, and `tests/test_reference_command_table.py` fails when a command exists with no row, or a row outlives its command.

# Reference

Use this page for command discovery. The lifecycle and delegation guides explain when to use each entry point.

The table lists the public command surface only. Local host routing, private paths, and sensitive-lane details are outside this reference.

<!-- COMMAND TABLE: rows are checked against scripts/ --help by tests/test_reference_command_table.py -->
| Script | Command | Purpose | Key options |
| --- | --- | --- | --- |
| `scripts/acceptance-loop` | `acceptance-loop validate` | Check an acceptance suite file for structural validity. | None beyond `-h` or `--help`. |
| `scripts/acceptance-loop` | `acceptance-loop split` | Split a suite into a visible set and a held-out set. | `--output-dir`. |
| `scripts/acceptance-loop` | `acceptance-loop run` | Run the deterministic acceptance loop against a proposer command. | `--max-iterations`, `--baseline-ref`, `--restore-cmd`. |
| `scripts/acceptance-loop` | `acceptance-loop inspect` | Report suite and holdout composition without running the loop. | None beyond `-h` or `--help`. |
| `scripts/adapter` | `adapter doctor` | Report visible adapter tools and whether required local dependencies are present. | None beyond `-h` or `--help`. |
| `scripts/changelog-fragment-check` | `changelog-fragment-check` | See [`scripts/changelog-fragment-check`](../../scripts/changelog-fragment-check) for the command contract. | Run `--help` for current options. |
| `scripts/changelog-release` | `changelog-release` | See [`scripts/changelog-release`](../../scripts/changelog-release) for the command contract. | Run `--help` for current options. |
| `scripts/claude-worker-pretrust` | `claude-worker-pretrust` | See [`scripts/claude-worker-pretrust`](../../scripts/claude-worker-pretrust) for the command contract. | Run `--help` for current options. |
| `scripts/codex-worker-pretrust` | `codex-worker-pretrust` | See [`scripts/codex-worker-pretrust`](../../scripts/codex-worker-pretrust) for the command contract. | Run `--help` for current options. |
| `scripts/cursor-worker-pretrust` | `cursor-worker-pretrust` | See [`scripts/cursor-worker-pretrust`](../../scripts/cursor-worker-pretrust) for the command contract. | Run `--help` for current options. |
| `scripts/agy-worker-pretrust` | `agy-worker-pretrust` | See [`scripts/agy-worker-pretrust`](../../scripts/agy-worker-pretrust) for the command contract. | Run `--help` for current options. |
| `scripts/dispatch-gate` | `dispatch-gate check` | Evaluate a worker contract and record an allow or deny decision in the dispatch ledger. | Global `--ledger`; command options `--runtime`, `--model`, `--model-needs-measurement`, `--runbook-inject-supported`, `--tier-policy`, `--tier-override`, `--contract`, `--agents`, `--est-chars`, `--completion-channel`. |
| `scripts/dispatch-gate` | `dispatch-gate register` | Register a worker job only after a probe exits 0 and confirms the job id appears in stdout from an expected artifact. | Run `--help` for current options. |
| `scripts/dispatch-gate` | `dispatch-gate measure-model` | Verify the raw model line supplied with a worker completion against its session record, then clear the pending model measurement mark or record a mismatch. | Global `--ledger`; command options `--dispatch-id`, `--session-record`, `--model-line`. |
| `scripts/dispatch-gate` | `dispatch-gate measure-usage` | Read normalized input, cached input, output, and total usage when the runtime reader has evidence; otherwise report explicit unmeasured usage. | `--runtime`, `--record`. |
| `scripts/dispatch-gate` | `dispatch-gate settle` | Record measured or explicitly unmeasured token usage for a registered dispatch; an omitted runtime records an unmeasured reason, and a later measured result can replace that earlier state. | Global `--ledger`; `--dispatch-id`, optional `--runtime`, `--record` (`--record` requires `--runtime`). |
| `scripts/dispatch-gate` | `dispatch-gate budget` | Resolve a declared token budget, or report that no cap was declared when the contract has no `tokens=` entry. | Optional `--front-matter`. |
| `scripts/dispatch-gate` | `dispatch-gate watch` | Check a worker log for stall conditions. | Global `--ledger`; command options `--log`, `--max-idle`. |
| `scripts/dispatch-gate` | `dispatch-gate report` | Aggregate the ledger into denial, override, tier, and model counts, so the gate's own record can be read back. | Global `--ledger`; command option `--today` limits it to the current UTC day. |
| `scripts/dispatch-gate` | `dispatch-gate lock-path` | Print the shared ledger lock path used by wrapper and gate writers. | Global `--ledger`. |
| `scripts/dispatch-gate` | `dispatch-gate session-root` | Print the first configured model session root for a runtime. | `--runtime`. |
| `scripts/dispatch-timeline` | `dispatch-timeline` | Join the dispatch ledger, the event log, and the current `dispatch-show` record for one task or dispatch into a single time-ordered table; a source with no matching rows is named, not silently dropped. | Positional `id` (a `task_*` id or a dispatch id), `--since <hours>` (list every dispatch seen in the window with its last event, no id needed), `--ledger`, `--event-log`, `--json`. |
| `scripts/generate-manifest` | `generate-manifest` | See [`scripts/generate-manifest`](../../scripts/generate-manifest) for the command contract. | Run `--help` for current options. |
| `scripts/l1-digest` | `l1-digest tick` | See [`scripts/l1-digest`](../../scripts/l1-digest) for the command contract. | Run `--help` for current options. |
| `scripts/labels-create` | `labels-create` | Replay this repository's label set onto a repository that lacks it, since "Use this template" does not copy labels. | None beyond the one positional repository argument. |
| `scripts/master-bootstrap` | `master-bootstrap` | Build a bounded bootstrap block from charter, optional handoff, budget, session id, and role state checks. | `--charter`, `--handoff`, `--budget`, `--session-id`, `--strict-lease`, `--json`. |
| `scripts/master-bootstrap-live` | `master-bootstrap-live` | Emit the live session-start bootstrap block from a handoff directory and optional role-state file. | `--handoff-dir`, `--role-state-file`, `--budget`, `--bd`, `--charter-pointer`. |
| `scripts/master-recover` | `master-recover` | Inspect recovery inputs and produce a recovery report for a master session. | `--charter`, `--handoff`, `--ledger`, `--repo`, `--monitor-pattern`, `--session-id`, `--json`. |
| `scripts/master-succeed` | `master-succeed detect` | Classify succession trigger text and optional context pressure. | `text`, `--context-ratio`, `--json`. |
| `scripts/master-succeed` | `master-succeed handoff` | Build a thin handoff from a JSON spec. | `--spec`, `--json`. |
| `scripts/master-succeed` | `master-succeed verify-successor` | Verify a successor recovery report. | `--report`, `--json`. |
| `scripts/master-succeed` | `master-succeed check-duplicates` | Detect duplicate master instances by marker while excluding the current handle. | `--self-handle`, `--marker`, `--json`. |
| `scripts/master-succeed` | `master-succeed retire` | Resolve and optionally close exactly one predecessor terminal or session. | `--self-handle`, `--expected`, `--target-handle`, `--target-pty-id`, `--target-session-id`, `--execute`, `--json`. |
| `scripts/master-succeed` | `master-succeed spawn` | Spawn or dry-run a clean successor terminal for a selected workspace. | `--workspace-selector`, `--expected-placement`, `--kickoff-text` or `--kickoff-file`, `--root`, `--model`, `--agent`, `--title`, `--dry-run`, `--json`. |
| `scripts/model-identity-probe` | `model-identity-probe` | See [`scripts/model-identity-probe`](../../scripts/model-identity-probe) for the command contract. | Run `--help` for current options. |
| `scripts/model-drift-audit` | `model-drift-audit` | Walk every assistant turn in a transcript and report model transitions with timestamps. | `--transcript`, `--session`, `--expect`, `--projects-dir`, `--workspace-dir`, `--ignore-synthetic`, `--json`. Exit 0 no transition, 1 transition or expectation mismatch, 2 undecidable. |
| `scripts/model-probe-rollout` | `model-probe-rollout` | See [`scripts/model-probe-rollout`](../../scripts/model-probe-rollout) for the command contract. | Run `--help` for current options. |
| `scripts/next-version` | `next-version` | Read local tags and print the release version by incrementing the highest strict `vMAJOR.MINOR.PATCH` tag for owner-managed MAJOR.MINOR, or starting at `.0` when no matching tag exists; fetch `origin main --tags` before running it. | None beyond `--help`. |
| `scripts/onboarding-preflight.sh` | `onboarding-preflight.sh` | See [`scripts/onboarding-preflight.sh`](../../scripts/onboarding-preflight.sh) for the command contract. | Run `--help` for current options. |
| `scripts/workspace-descriptor-check` | `workspace-descriptor-check` | Ask whether a workspace-descriptor prohibition applies to a repository path and action (for example `direct-main-commit` or `force-push`). | `--path`, `--action`, `--config`, `--allow-unknown-repo`, `--json`. Exit 0 allowed, 1 prohibited, 2 unconfigured or invalid. Resolution: env `WORKSPACE_DESCRIPTOR` / `MOGUI_WORKSPACE_DESCRIPTOR` → `config/workspace-descriptor.json` → honest unconfigured. |
| `scripts/redaction-inventory` | `redaction-inventory` | Report tokens that no redaction rule covers, which is the inverse of what the scan asks. | `--baseline`, `--min-count`, `--json`. Exit 0 nothing uncovered, 1 candidates found, 2 cannot decide. A candidate is not a secret and an empty result is not proof of safety. |
| `scripts/redaction-scan.sh` | `redaction-scan.sh` | See [`scripts/redaction-scan.sh`](../../scripts/redaction-scan.sh) for the command contract. | Run `--help` for current options. |
| `scripts/worker-reap` | `worker-reap` | See [`scripts/worker-reap`](../../scripts/worker-reap) for the command contract. | Run `--help` for current options. |
<!-- END COMMAND TABLE -->

## Runbook gate reason codes

The dispatch gate records these runbook decisions in its JSONL ledger:

- `RUNBOOK_UNKNOWN` (refusal): a named runbook is missing or not an active, valid runbook.
- `RUNBOOK_TRIGGER_UNLISTED` (refusal with front matter, warning without it): an active trigger matches the contract body without a listed or waived runbook.
- `RUNBOOK_INJECT_UNSUPPORTED` (refusal): a contract names runbooks and the dispatch wrapper has not declared Brief injection support.
- `RUNBOOK_BRIEF_MISSING` (warning): a named runbook has no `## Brief` section or exceeds the Brief size limit.

## Model evidence limit

Session-record path confinement proves the location and binding metadata available in the record. A worker running as the same operating-system user can create a record inside an allowlisted runtime root, so path checks cannot establish who wrote it. Treat this as a measurement limit and retain independent review of the worker completion context.

Exit codes are not shared vocabulary across these scripts. `model-identity-probe` reports both drift and undecidable as 2; `model-drift-audit` separates them. Read each script's codes from its own row rather than assuming a convention.
