# Report unsettled inbox completions and interrupted children

`scripts/inbox-drain` exits `2` for a completion without a dispatch id or a
failed ledger call, and `3` for any nonzero Orca exit. SIGINT and SIGTERM stop
and reap the Orca and ledger child process groups before exits `130` and
`143`. `dispatch --ledger-event worker_done` and `reap` exit `4` when the event
row was written but settlement failed; the same call can retry settlement.
The dispatch and worker-wait runbooks document these statuses.

Promotes ops PR #199 and addresses template issue #505.
