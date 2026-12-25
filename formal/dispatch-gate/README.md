# Dispatch gate TLA+ model

Models the fanout cap, the tracker-card claim and the ledger registration and
settlement of one dispatch. Property: no concurrent dispatches, retries or
mid-step crashes can exceed a tier's fanout cap, leave a live worker on an
unclaimed card, register one job twice, or split a job's registration and
settlement across rows.

Run `formal/dispatch-gate/check.sh`. It exits 0 only when every unpatched
configuration violates its named invariant and every patched one passes. It
exits 2 when `mise` or the tla2tools jar is missing, before any model runs.
Needs `mise` with `java@temurin-25` and the `http-tla2tools` jar
(`TLA2TOOLS_JAR` overrides the default path).

## Model-checked, not proven

A patched run explores the whole bounded state space; an unpatched run stops at
the first counterexample. That is a model check, not a proof: a result holds
only at the constants listed, and says
nothing about more dispatches (`N`), a higher cap (`Cap`), or any behavior the
model leaves out (see Not modelled).

- Run on 2026-12-25 at template commit `170d50fc`. The `formal/dispatch-gate/`
  files last changed at `3157eb19` (2026-12-11).
- Tools: `tla2tools.jar` 1.7.4, run as `tlc2.TLC -deadlock -workers 1` under
  `mise exec java@temurin-25` (OpenJDK Temurin 25.0.5.1).
- `formal/dispatch-gate/check.sh` exited 0.

The first five rows stop at the first violation, so their state counts are
trace lengths, not a full search.

| Config | `N` | `Cap` | `LockFix` | `UniqueJob` | `SettleAll` | `NoUnclaimLive` | Result |
|---|---|---|---|---|---|---|---|
| `unpatched.cfg` | 2 | 1 | F | F | F | F | `FanoutCap` violated, 5-state trace |
| `unpatched-fanout.cfg` | 2 | 1 | F | T | T | T | `FanoutCap` violated, 5-state trace |
| `unpatched-split-brain.cfg` | 2 | 1 | T | T | T | F | `NoLiveWorkerUnclaimed` violated, 5-state trace |
| `unpatched-registry.cfg` | 2 | 2 | T | F | F | T | `NoSplitSettlement` violated, 10-state trace |
| `unpatched-single-registration.cfg` | 2 | 2 | T | F | T | T | `SingleRegistration` violated, 9-state trace |
| `patched.cfg` | 2 | 1 | T | T | T | T | no violation, 49 distinct states |
| `patched-cap2.cfg` | 3 | 2 | T | T | T | T | no violation, 901 distinct states |
| `patched-settle-only.cfg` | 2 | 2 | F | F | T | F | no violation, 770 distinct states |
| `patched-current-code.cfg` | 2 | 1 | T | T | F | T | no violation, 49 distinct states |

`patched.cfg`, `patched-cap2.cfg` and `patched-current-code.cfg` check all four
invariants; `patched-settle-only.cfg` checks `NoSplitSettlement` only.

Which code each configuration models (today's code: `LockFix`, `UniqueJob` and
`NoUnclaimLive` `TRUE`, `SettleAll` `FALSE`; `cd9b1fa9`: all four `FALSE`):

- `patched-current-code.cfg`: today's code.
- `unpatched.cfg`: `cd9b1fa9`, on all four switches.
- `unpatched-fanout`, `unpatched-split-brain`, `unpatched-registry`,
  `unpatched-single-registration`, `patched`, `patched-cap2` and
  `patched-settle-only`: neither. Each sets at least one switch differently
  from both code states (for example `SettleAll = TRUE`, which the code does
  not do).

### Code the model abstracts, and whether it changed

The model was written against `cd9b1fa9`. Per file, since the model's own last
commit `3157eb19`, and then since `cd9b1fa9`:

- `src/master_runtime/core/dispatch_gate.py` (`check`, `register_job`,
  `settle_usage`): unchanged since the model. Since `cd9b1fa9`, `0468a026`
  (#532, merged before the model commit) holds the ledger lock across the
  cap read and the append, which is `LockFix`, and denies a repeated `job_id`
  at register, which is `UniqueJob`. `LockFix = TRUE` and `UniqueJob = TRUE`
  therefore describe this file, and `FALSE` describes `cd9b1fa9`; the
  configuration list above says which configuration models which code. `settle_usage` still marks only the first row of a job (`SettleAll`
  is still `FALSE` in code); with `UniqueJob` in place a job has one row, so
  `NoSplitSettlement` holds through `UniqueJob`. That holds only for ledgers
  with no duplicate rows from before `0468a026`: the model starts with no rows,
  and `register_job` does not repair a job that already has two, so
  `settle_usage` would leave the second one unsettled.
- `master-ops/scripts/dispatch` (claim, inject, register, post-inject failure):
  changed since the model by `58f5a0b6`, `d524e76f`, `d5b9a1de`, `596fe0d9`,
  `ea119783`, `2998ab69` and `8f3fa1b0`. `58f5a0b6` adds `fail_post_inject`,
  which keeps the tracker claim once a worker is live, so the model's
  `NoUnclaimLive = TRUE` now matches the code. The others, one line each:
  `d524e76f` accepts the openclaude (deepseek) runtime, not related to the
  model; `d5b9a1de` refuses a model the runtime does not offer before any task
  or pane exists; `596fe0d9` warns on such a model again; `ea119783` cleans up
  after inject and releases the claim when the CLI rejects the model
  (`model_rejection_guard`), which bears on `NoUnclaimLive` because it fences
  the worker first; `2998ab69` stops before inject on the claude
  cloud-memory dialog; `8f3fa1b0` names owner memories in the brief of a
  gate-changing contract, not related to the model. Three of these
  (`d5b9a1de`, `596fe0d9`, `2998ab69`) touch pre-inject steps and one
  (`ea119783`) a post-inject step; I did not re-trace them against the model.
  The `template:<line>` numbers below are from `cd9b1fa9` and have moved
  (`fail_after_tracker_claim` is now at `:1599`, the inject call at `:4625`).
- `scripts/dispatch` in the private `mogui-master-ops` repository is not part
  of this repository, so this README does not check it.

The line numbers elsewhere in this file are from `cd9b1fa9` and are not
refreshed here; this unit does not change the model.

## Where the code lives

Line numbers in this file were checked against three sources:

- `src/master_runtime/core/dispatch_gate.py` in this repository at `cd9b1fa9`,
  the base of this branch.
- `master-ops/scripts/dispatch` in this repository at `cd9b1fa9` (the template
  copy), written `template:<line>` below.
- `scripts/dispatch` in the private `mogui-master-ops` repository at
  `776b0938` (the operations copy), written `ops:<line>` below. That
  repository is not part of this one, so a pin to `cd9b1fa9` cannot reach it.

## Reproductions

The audit's reproduction scripts (`repro_01_dispatch_gate.py`,
`repro_07_dispatch_wrapper.sh` and the others) are not part of this
repository. They live in `mogui-master-ops` at
`docs/audits/2026-12-11-state-machines/repros/`. This model replaces them as
the checked statement of the property; the traces below name the script each
one matches.

## Switches (fixes the audit names)

| Constant | FALSE (code today) | TRUE (fix) |
|---|---|---|
| `LockFix` | `check()` reads the window unlocked, appends later | one lock hold across read and append |
| `UniqueJob` | `register_job()` accepts a repeated job_id | a repeated job_id is denied |
| `SettleAll` | `settle_usage()` marks the first matching row | settle marks every row of the job |
| `NoUnclaimLive` | post-inject failure unclaims the card | card stays claimed while the worker is live |

`UniqueJob` and `SettleAll` are separate so that `NoSplitSettlement` is not
true by construction: with `UniqueJob = TRUE` a job has at most one row and
settling "the first row" already marks all of them. `patched-settle-only.cfg`
turns on `SettleAll` alone and `unpatched-single-registration.cfg` turns on
`SettleAll` without `UniqueJob`; each isolates one fix.

## Variables

| Variable | Code |
|---|---|
| `allows` | agents of ALLOW rows summed by `_tier_window_agents`, `dispatch_gate.py:1458` (the model counts one agent per dispatch) |
| `snap` | the `used` local in `check()`, `dispatch_gate.py:516` |
| `regRows` | rows carrying a `job_id`, appended at `dispatch_gate.py:884`, read by `_pending_dispatches`, `:1630` |
| `settledRows` | `token_usage_settled` set at `dispatch_gate.py:932-949` |
| `card` | `CARD_CLAIMED`, claimed at template:1518 (ops:1578), released by `release_tracker_claim`, template:1555 (ops:1615) |
| `worker` | the pane started by `orca orchestration dispatch --inject`, template:4407 (ops:4841) |
| `pc` | the wrapper step; `dead_pre` and `dead_post` are a crash before and after inject |

## Actions

The wrapper runs the recording `check` first. On DENY it exits 2 before
`resolve_tracker_card`, so a denied dispatch never claims a card, and the model
claims only after an ALLOW.

| Action | Code |
|---|---|
| `CheckRead` | `_tier_window_agents(tier, policy)`, `dispatch_gate.py:516`; wrapper call template:4014 (ops:4465) |
| `CheckAppend` | cap test `:517`, then `_append_decision` `:700`, lock at `:1550` |
| `CheckLocked` | the same three steps under one `_ledger_lock` (the fix) |
| `Claim` | `resolve_tracker_card`, called at template:4032 (ops:4477); `tracker_write update --claim` at template:1514 (ops:1574) |
| `Inject` | template:4407 (ops:4841) |
| `Register` | `register_job`, `dispatch_gate.py:705-884`; wrapper call template:4801 (ops:5242) |
| `PostInjectFail` | `fail_after_tracker_claim`, template:1564 (ops:1643), called at template:4812-4821 (ops:5253-5262) |
| `Settle` | `settle_usage`, `dispatch_gate.py:898-950`; wrapper template:747 (ops:1021) |
| `Crash`, `Retry` | a wrapper process death between steps, and a rerun of register for the same dispatch id |

## What each configuration shows

| Config | Result | Bug |
|---|---|---|
| `unpatched-fanout.cfg` | `FanoutCap` violated, 5 states: both dispatches read `allows = 0`, both append | BUG-01, `repro_01_dispatch_gate.py` |
| `unpatched-split-brain.cfg` | `NoLiveWorkerUnclaimed` violated, 5 states: check, claim, inject, register denied, card released, worker live | BUG-19a, `repro_07_dispatch_wrapper.sh` |
| `unpatched-registry.cfg` | `NoSplitSettlement` violated, 10 states: a retried register adds a second row, settle marks one | BUG-06 |
| `unpatched-single-registration.cfg` | `SingleRegistration` violated, 9 states: a retried register adds a second row; only this invariant is checked | BUG-06 |
| `unpatched.cfg` | all four invariants listed; TLC stops at the first it breaks, which `check.sh` pins to `FanoutCap` | all |
| `patched.cfg`, `patched-cap2.cfg` | no error | n/a |
| `patched-settle-only.cfg` | no error: `SettleAll` alone keeps `NoSplitSettlement` while a job still registers twice | BUG-06 |

## Not modelled

Dispatches with `n_agents > 1` (`_tier_window_agents` sums `n_agents` while `Admit` adds 1, so the cap is checked for single-agent dispatches only), launches with `--no-card` or a failed claim (`resolve_tracker_card` carries a recorded reason instead of a claimed card, so no card exists for the invariant to protect; modelling them adds a card-less branch with no new property), time (the window never expires), the contract and runtime keys of
`_pending_dispatches` (BUG-02, BUG-04), ticket files (BUG-03), a truncated
ledger line (BUG-05), contract delivery (BUG-19b) and the worker_done baseline
(BUG-19c). `Pending > 0` stands in for a matching ticket. A failure between
claim and inject releases the card with no worker running; the model does not
add that step because it cannot break any of the four invariants.
