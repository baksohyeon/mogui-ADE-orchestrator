# Take the first non-empty dispatch id in inbox-drain (ops #267)

`scripts/inbox-drain` now takes the first non-empty `dispatchId` or `dispatch_id` across the message and its payload. A null or empty top-level id used to overwrite the payload's real one, so the `worker_done` ledger event was skipped and the drain exited 2. `scripts/test-inbox-drain.sh` gains a null, empty, snake-case and top-level-wins row, each checked against a mutant that restores the overwrite.
