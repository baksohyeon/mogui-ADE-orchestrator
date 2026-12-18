# Abandon a dispatch in one step

The dispatch runbook now abandons a dispatch in order: close the task as `completed` with a `Cancelled:` result, fence the worker with `worker-abandon`, close the pane, then confirm `worker-show` reads `exited`; it also asks for byte size and sha256 of accepted outputs outside git on the card. Contract conventions clause 1 asks for one new folder per task inside the worktree, created with `mkdir` (no `-p`), so a second run fails at folder creation instead of overwriting.
