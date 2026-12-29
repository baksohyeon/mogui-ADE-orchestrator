# TLA+ model: succession retirement, reaping, worker-wait lock

Note: `master-ops/scripts/worker-wait` was deleted in the template's batch 7a promotion; its waits are Orca's own
`orchestration check --wait`. The worker-wait lock part of this model therefore describes code that no longer ships,
while the succession and reaping parts still stand.

`ReapSuccession.tla` checks one property: no interleaving of succession
retirement, handle recycling, reaping, or concurrent worker-wait lock recovery
closes an unrelated session, deletes a protected branch, or lets two waiters
hold one Run's lock. `Patched` selects the code at cd9b1fa9 (`FALSE`) or the
audit fix (`TRUE`).

Run `./check.sh`. It exits 0 only if each `unpatched-*.cfg` run (found by glob)
finds its violation (TLC exit 12) and `patched.cfg` finds none (TLC exit 0). It
also fails if `patched.cfg` omits an invariant that an `unpatched-*.cfg` names,
because a run with no `INVARIANT` line passes without checking anything.

It needs `mise`, a Java tool and `tla2tools.jar`. The defaults are set once, at
the top of `check.sh`; override them with `TLA_JAVA_TOOL` and `TLA2TOOLS_JAR`.

## Model-checked, not proven

A patched run explores the whole bounded state space; an unpatched run stops at
the first counterexample. That is a model check, not a proof: a result holds
only for this model's fixed set of
sessions, branches and waiters (it has no size constants to raise), and says
nothing about behavior the model leaves out (see Limits).

- Run on 2026-12-25 at template commit `170d50fc`. The `formal/reap-succession/`
  files last changed at `09e6e91a` (2026-12-11).
- Tools: `tla2tools.jar` 1.7.4, run as `tlc2.TLC -cleanup` under
  `mise exec java@temurin-25` (OpenJDK Temurin 25.0.5.1).
- `formal/reap-succession/check.sh` exited 0.

Every configuration sets `CHECK_DEADLOCK FALSE`. The unpatched rows stop at the
first violation (TLC exit 12), so their state counts are not a full search.

| Config | `Patched` | Invariant checked | Result |
|---|---|---|---|
| `unpatched-bug07.cfg` | FALSE | `NoUnrelatedClose` | violated, 3-state trace (19 distinct states seen) |
| `unpatched-bug09.cfg` | FALSE | `NoProtectedBranchDeleted` | violated, 2-state trace (6 distinct states seen) |
| `unpatched-bug14.cfg` | FALSE | `LockMutex` | violated, 7-state trace (461 distinct states seen) |
| `patched.cfg` | TRUE | all three | no violation, 464 distinct states |

### Code the model abstracts, and whether it changed

The model was written against `cd9b1fa9`. Per file, since the model's own last
commit `09e6e91a`:

- `src/master_runtime/core/succession.py` (`retire_predecessor`,
  `_retirement_candidates`, `_parse_session`): changed by `f7d5f982` (#534) and
  `170d50fc` (#571). `f7d5f982` makes a candidate match every exact criterion,
  which is the `Matches` fix, so `Patched = TRUE` now describes the code and
  `Patched = FALSE` describes `cd9b1fa9`. `170d50fc` treats an orca answer with
  `ok` false as a failure; the model has no such answer, so it still matches.
- `src/master_runtime/core/worker_reap.py` (`WorkerReaper.reap`,
  `_remove_worktree`, `PROTECTED_BRANCHES`): changed by `5e8053be` (#533),
  `fdb0ffaa` (#538) and `170d50fc` (#571). `cd9b1fa9` already refused a
  protected branch in `_plan_branch_deletion` (near line 596); `5e8053be` added
  only the current-branch check, which is the `Reap` fix. `fdb0ffaa` and `170d50fc` change which panes
  are judged and how a failed orca answer is read, which the model does not
  represent. The model still matches the delete-branch decision.
- `master-ops/scripts/worker-wait` (`_acquire_lock`, `_release_lock`): changed
  by `58f5a0b6` (#539). `_acquire_lock` now takes an exclusive `fcntl.flock` for
  the waiter's lifetime and has no read-pid-then-unlink step, which is the
  mechanism the `Unlink` bullet below names as one that works. The model does
  not model `flock`: it keeps the unlink and create steps, so its `Patched =
  TRUE` variant is the earlier fix design (an atomic read-check-remove), not
  today's `worker-wait` code. The sentence in The fixes that says the `Unlink`
  fix is not implemented is out of date.

Line numbers in the sections below are from `cd9b1fa9` and are not refreshed
here; this unit does not change the model.

## Variables and actions to code (all at cd9b1fa9)

| Model | Code |
|---|---|
| `term`, `Recycle` | pane handle rebound to another session; `SessionInfo.handle/session_id` from `_parse_session`, `src/master_runtime/core/succession.py:1549` |
| `Retire`, `retired`, `closed` | `retire_predecessor`, `succession.py:369`; candidate list at `:404`, close by handle at `:439` |
| `Matches` | `_retirement_candidates`, `succession.py:1498`; OR across criteria at `:1529-1530` (fix: all exact criteria) |
| `dispatchBr`, `Reap`, `deleted` | `WorkerReaper.reap` selector path `src/master_runtime/core/worker_reap.py:410-412`; `_remove_worktree` passes `--delete-branch` at `:1550` |
| `Protected` | `PROTECTED_BRANCHES`, `worker_reap.py:65`; checked only on the non-selector path, `_plan_branch_deletion` `:596` |
| `lock`, `pc`, `Create1`, `Unlink`, `Create2`, `Release` | `_acquire_lock` `master-ops/scripts/worker-wait:767-805` (`os.open` `:783`, dead-pid read `:794`, `unlink` `:797`, write `:803`), `_release_lock` `:808` |

`scripts/master-tick` lives in mogui-master-ops, not in this repository. It only
calls `reap_blocker` (read-only), so the model gives it no mutating action.

## Invariants and the bug each one catches

| Invariant | Unpatched config | Bug |
|---|---|---|
| `NoUnrelatedClose` | `unpatched-bug07.cfg` | BUG-07, `repro_02_succession.py`: handle recycled to another session, OR matching closes it |
| `NoProtectedBranchDeleted` | `unpatched-bug09.cfg` | BUG-09, `repro_03_worker_reap.py`: selector path deletes `main` |
| `LockMutex` | `unpatched-bug14.cfg` | BUG-14, `repro_04_worker_wait_and_inbox.py`: two waiters both read a dead pid; the second `unlink` removes the first waiter's live lock |

The `repro_0*.py` scripts named above are not part of this repository. They live
in mogui-master-ops at `docs/audits/2026-12-11-state-machines/repros/`.

## The fixes

The model checks each fix's intended behavior, not code: `Patched = TRUE` is a
specification of the fix. The `Unlink` fix is not implemented in
`master-ops/scripts/worker-wait` at this commit (`_acquire_lock` still reads the
pid and then calls `unlink`).

- `Matches`: a candidate must match every exact criterion (AND).
- `Reap`: skip the delete when the branch is protected on the selector path too.
- `Unlink`: take over a stale lock only if the file still holds the pid that
  was read. `Unlink` models that read-check-remove as one atomic step, which
  plain `unlink` after a read does not give. One mechanism that does: hold an
  exclusive `fcntl.flock` on the lockfile for the waiter's lifetime, so the
  kernel drops a dead waiter's lock and no waiter reads a pid or unlinks at all.

## Limits

- Retirement is modeled as list-then-close with recycling only before the list.
  `orca terminal close` takes a handle, so a recycle between list and close is
  not covered by the AND fix and is out of scope here.
- The empty-lockfile lockout and `MOGUI_STATE_DIR` parts of BUG-14 are not
  modeled; only the two-holder race is.
