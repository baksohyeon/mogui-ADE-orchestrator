# TLA+ model: succession retirement, reaping, worker-wait lock

`ReapSuccession.tla` checks one property: no interleaving of succession
retirement, handle recycling, reaping, or concurrent worker-wait lock recovery
closes an unrelated session, deletes a protected branch, or lets two waiters
hold one Run's lock. `Patched` selects the code at cd9b1fa9 (`FALSE`) or the
audit fix (`TRUE`).

Run `./check.sh`. It exits 0 only if each `unpatched-*.cfg` run finds its
violation (TLC exit 12) and `patched.cfg` finds none (TLC exit 0). It needs
`mise` with `java@temurin-25` and `tla2tools.jar` (override with `TLA2TOOLS_JAR`).

## Variables and actions to code (all at cd9b1fa9)

| Model | Code |
|---|---|
| `term`, `Recycle` | pane handle rebound to another session; `SessionInfo.handle/session_id` from `_parse_session`, `src/master_runtime/core/succession.py:1549` |
| `Retire`, `retired`, `closed` | `retire_predecessor`, `succession.py:369`; candidate list at `:403`, close by handle at `:439` |
| `Matches` | `_retirement_candidates`, `succession.py:1498`; OR across criteria at `:1529-1530` (fix: all exact criteria) |
| `dispatchBr`, `Reap`, `deleted` | `WorkerReaper.reap` selector path `src/master_runtime/core/worker_reap.py:410-412`; `_remove_worktree` passes `--delete-branch` at `:1550` |
| `Protected` | `PROTECTED_BRANCHES`, `worker_reap.py:65`; checked only on the non-selector path, `_plan_branch_deletion` `:596` |
| `lock`, `pc`, `Create1`, `Unlink`, `Create2`, `Release` | `_acquire_lock` `master-ops/scripts/worker-wait:767-805` (`os.open` `:783`, dead-pid read `:794`, `unlink` `:797`, write `:803`), `_release_lock` `:808` |

`master-ops/scripts/master-tick` (workspace ops repo) only calls `reap_blocker`
(read-only), so the model gives it no mutating action.

## Invariants and the bug each one catches

| Invariant | Unpatched config | Bug |
|---|---|---|
| `NoUnrelatedClose` | `unpatched-bug07.cfg` | BUG-07, `repro_02_succession.py`: handle recycled to another session, OR matching closes it |
| `NoProtectedBranchDeleted` | `unpatched-bug09.cfg` | BUG-09, `repro_03_worker_reap.py`: selector path deletes `main` |
| `LockMutex` | `unpatched-bug14.cfg` | BUG-14, `repro_04_worker_wait_and_inbox.py`: two waiters both read a dead pid; the second `unlink` removes the first waiter's live lock |

## The fixes

- `Matches`: a candidate must match every exact criterion (AND).
- `Reap`: skip the delete when the branch is protected on the selector path too.
- `Unlink`: take over a stale lock only if the file still holds the pid that
  was read (compare-and-remove, which `flock` or a rename-to-own-name gives).

## Limits

- Retirement is modeled as list-then-close with recycling only before the list.
  `orca terminal close` takes a handle, so a recycle between list and close is
  not covered by the AND fix and is out of scope here.
- The empty-lockfile lockout and `MOGUI_STATE_DIR` parts of BUG-14 are not
  modeled; only the two-holder race is.
