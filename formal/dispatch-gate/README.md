# Dispatch gate TLA+ model

Models the fanout cap, the tracker-card claim and the ledger registration and
settlement of one dispatch, at `cd9b1fa9`. Property: no concurrent dispatches,
retries or mid-step crashes can exceed a tier's fanout cap, leave a live worker
on an unclaimed card, or split a job's registration and settlement across rows.

Run `formal/dispatch-gate/check.sh`. It exits 0 only when every unpatched
configuration violates its named invariant and every patched one passes.
Needs `mise` with `java@temurin-25` and the `http-tla2tools` jar
(`TLA2TOOLS_JAR` overrides the default path).

## Switches (fixes the audit names)

| Constant | FALSE (code today) | TRUE (fix) |
|---|---|---|
| `LockFix` | `check()` reads the window unlocked, appends later | one lock hold across read and append |
| `UniqueJob` | `register_job()` accepts a repeated job_id; `settle_usage()` marks the first row | repeated job_id denied; settle marks every row of the job |
| `NoUnclaimLive` | post-inject failure unclaims the card | card stays claimed while the worker is live |

## Variables

| Variable | Code |
|---|---|
| `allows` | ALLOW rows counted by `_tier_window_agents`, `src/master_runtime/core/dispatch_gate.py:1458` |
| `snap` | the `used` local in `check()`, `dispatch_gate.py:516` |
| `regRows` | rows carrying a `job_id`, appended at `dispatch_gate.py:884`, read by `_pending_dispatches`, `:1630` |
| `settledRows` | `token_usage_settled` set at `dispatch_gate.py:932-949` |
| `card` | `CARD_CLAIMED`, `mogui-master-ops/scripts/dispatch:1578`, released at `:1616` |
| `worker` | the pane started by `orca orchestration dispatch --inject`, `dispatch:4841` |
| `pc` | the wrapper step; `dead_pre` and `dead_post` are a crash before and after inject |

## Actions

| Action | Code |
|---|---|
| `Claim` | `tracker_write update --claim`, `dispatch:1574` |
| `CheckRead` | `_tier_window_agents(tier, policy)`, `dispatch_gate.py:516` |
| `CheckAppend` | cap test `:517`, then `_append_decision` `:700`, lock at `:1550` |
| `CheckLocked` | the same three steps under one `_ledger_lock` (the fix) |
| `Inject` | `dispatch:4841` |
| `Register` | `register_job`, `dispatch_gate.py:705-884`; the wrapper call is `dispatch:5242` |
| `PostInjectFail` | `fail_after_tracker_claim`, `dispatch:1643`, called at `:5253-5262` |
| `Settle` | `settle_usage`, `dispatch_gate.py:898-950`; wrapper `dispatch:1021` |
| `Crash`, `Retry` | a wrapper process death between steps, and a rerun of register for the same dispatch id |

## What each configuration shows

| Config | Result | Bug |
|---|---|---|
| `unpatched-fanout.cfg` | `FanoutCap` violated, 7 states: both dispatches read `allows = 0`, both append | BUG-01, `repro_01_dispatch_gate.py` |
| `unpatched-split-brain.cfg` | `NoLiveWorkerUnclaimed` violated, 5 states: inject, register denied, card released, worker live | BUG-19a, `repro_07_dispatch_wrapper.sh` |
| `unpatched-registry.cfg` | `NoSplitSettlement` violated, 11 states: a retried register adds a second row, settle marks one | BUG-06 |
| `unpatched.cfg` | all four invariants listed; TLC stops at the first it breaks | all |
| `patched.cfg`, `patched-cap2.cfg` | no error | n/a |

## Not modelled

Time (the window never expires), the contract and runtime keys of
`_pending_dispatches` (BUG-02, BUG-04), ticket files (BUG-03), a truncated
ledger line (BUG-05), contract delivery (BUG-19b) and the worker_done baseline
(BUG-19c). `Pending > 0` stands in for a matching ticket.
