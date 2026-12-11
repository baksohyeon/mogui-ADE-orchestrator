# §6. Succession

Governs master succession and recovery procedures. See the index: [`../MASTER-OPERATIONS.md`](../MASTER-OPERATIONS.md).

Normal operation is continue-and-compact. Promote accepted knowledge, active tracks, and open decisions into the issue tracker or Git promptly so only disposable context is lost.

After compaction, the first action is issue-tracker context reload and active-track reconfirmation.

Succession is a single clean-spawn procedure. It is triggered by explicit user instruction. The master may propose succession around high context pressure, but automatic succession is not allowed.

Clean succession procedure:

1. Current master runs a promotion audit for accepted knowledge, active tracks, and open decisions.
2. Current master spawns a clean successor using the recorded seat path when it resolves exactly one live workspace; it passes an explicit workspace selector for recovery placement, along with the kickoff file, root `{{WORKSPACE_ROOT}}`, model `{{MODEL_ID}}`, and machine-readable response when the host supports it.
3. Current master verifies successor liveness, leaves a one-line retirement note, and freezes.
4. Successor boots, declares Role State, measures the actual model field, captures the placement evidence three-set, closes or retires the predecessor pane when the host supports it, and appends a concise Lineage entry.

The measured succession entry point is `scripts/master-succeed spawn`. It verifies that the
created `worktreeId` matches the `--workspace-selector`. If it differs, it returns
`SPAWN_WORKTREE_MISMATCH = 22` and follows the mismatch closure path. If
`--expected-placement` was supplied and the created worktree differs from it, it returns
`SPAWN_PLACEMENT_MISMATCH = 26` and follows the same mismatch closure path. In either path,
spawn attempts closure only after confirming that the reported handle is newly observed,
connected, and title-matched, and absent from the pre-spawn snapshot. When closure is
confirmed it reports the closed handle; when the handle was pre-existing or closure cannot be
confirmed, it reports that ownership is unconfirmed and the operator reconciles with
`orca terminal list`. Successor launch posture is host-specific; worker-only flags such as
`--approve-for-me` and `network_access=true` do not apply to this path (`tests/test_succession.py::test_successor_startup_command_omits_worker_only_flags`). The successor records
the measured model and placement posture in step 4 of the
[succession boot card](../runbooks/succession-boot-card.md).

Retirement is a teardown between two live agents, not a pane close. The successor completes
the handshake before any retire command: `FIN -> ACK -> (flush) -> FIN -> ACK -> TIME_WAIT ->
CLOSED`. A direct close without that handshake is abortive and requires owner approval, which
must be recorded before continuing. After the handshake and approval, the successor runs
`scripts/master-succeed retire --execute` with its measured `--self-handle`, the predecessor
`--target-handle` or `--expected` selector, and the measured predecessor `--target-pid` and
`--target-tty` when the terminal record has no process or tty. The command performs the direct
close and refuses self-match or ambiguity. A correctly seated agent satisfies the placement
evidence three-set below, including the process cwd, the selector, and the session artifact.

Placement evidence three-set:

1. host pane or worktree selector matches the intended workspace
2. process current working directory is under `{{WORKSPACE_ROOT}}`
3. session artifact or log path belongs to the expected workspace/session namespace

Accident recovery is not succession. Process death, host restart, stale UI handle, or accidental pane closure should first try same-session resume after proving no live duplicate process owns the session.
