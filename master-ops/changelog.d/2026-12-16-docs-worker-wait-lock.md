# Describe the worker-wait flock lock in its runbook (ops #260)

`docs/runbooks/worker-wait.md` now describes the per-Run lock as an exclusive `flock` on `<state dir>/worker-wait/<run_id>.lock` under `MOGUI_STATE_DIR` (or `~/.mogui`), released by the kernel when the waiter exits, instead of a pid file taken over when its pid is dead. The merge-ready runbook hunks and the write-guard runbook stay out until the scripts they describe ship.
