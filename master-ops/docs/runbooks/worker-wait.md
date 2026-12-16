---
status: active
summary: accounts for a Run's dispatches and returns on completion, escalation, question, or a dead, stalled, or open-pane dispatch
---

# worker-wait runbook

## What it does

**`scripts/worker-wait`** — one wait loop over a Run's live dispatches. It
accounts for every `dispatched` dispatch of the Run first, from the
registered pid, `lastOutputAt`, and `scripts/worker-pane-sweep`, before ever
waiting — an already-settled Run exits immediately rather than sitting
through a wait timeout it did not need. Each further pass blocks on `orca
orchestration check --wait --types worker_done,escalation,question`, acks and
silently re-arms a pure-heartbeat batch (a headless `claude -p` worker never
heartbeats at all, so this cannot be the only signal — see below), then
accounts again. The loop returns control — it does not keep running — the
moment a pass has something to act on: a real (non-heartbeat) delivery, or an
accounting row with an actionable verdict. Re-arming after that is the
coordinator's job (run `worker-wait` again after acting), same as it always
was for a bare `check --wait`; what this loop removes is the re-arming a
*boring* pass needs — a heartbeat, or a timeout with nothing actionable and
dispatches still open. `--once` runs a single accounting pass with no wait at
all: a safe, read-only snapshot that never touches the message queue, so it
is the mode to reach for when inspecting a Run you are not the coordinator
of — unless combined with `--reap` (see below), which performs real closes
and removals regardless of `--once`.

Only one `worker-wait` may hold a given Run: a second one refuses with exit 2
rather than corrupting the first's wait state (measured 2026-09-29: two
waiters on one Run corrupted each other's signal file). `worker-wait` also
exits 2, never 0, when `orca orchestration worker-list` itself fails or
returns malformed JSON — a listing failure is not evidence the Run has
settled, and reporting it as one would be the exact false-success bug the
tool exists to avoid.

## Why this exists

A coordinator's `check --wait` returns on one signal or a timeout and must be
re-armed by hand; both seats measured forgetting this the same day. A worker
that dies without sending `worker_done` (API connection lost mid-turn, a
session limit, a backgrounded wait that ends the turn) leaves its dispatch
`dispatched` forever, found only when the owner happens to look at the pane.
Heartbeats do not cover this: a headless `claude -p` worker never heartbeats
at all (three of four dispatches at the ops seat had `last_heartbeat_at` null
through completion), so a heartbeat-only stall check has no signal for that
class of worker. `worker-list`/`worker-show` report `liveness` null for a
headless dispatch, which is the harness naming absence, not proof of death.
`worker-pane-sweep` already classifies every live pane; this loop is the
place that combines that classifier with the registered pid and `lastOutputAt`
into one verdict per dispatch, on a schedule, without ever acting on what it
finds.

## Verdicts

| Verdict | Condition |
|---|---|
| `working` | Pid alive and output younger than the stall window, or the sweep already says `working` |
| `DEAD` | Pid recorded and not alive (no `worker_done` — the dispatch is still `dispatched`) |
| `STALL` | Pid alive, output older than the stall window, sweep class `idle`, `shell`, `limit`, `start-screen`, `update`, or `approval` |
| `UNKNOWN` | No pid recorded and the sweep cannot classify the pane |
| `OPEN_PANE` | A settled dispatch (`completed`/`failed`/`accepted`/`abandoned`) whose pane is still listed |

A row without a recorded pid never reads `DEAD` or `STALL` — those verdicts
require a measured pid, per contract. `dispatch` cannot supply one today: it
always creates the worker's terminal through `orca terminal create`, an RPC
to the Orca host, so it never has a local OS pid to record — every real row
on this seat is a no-pid row. When a no-pid row's sweep class is one this
table has no name for (e.g. `idle` with no pid), `worker-wait` reports the
sweep class verbatim (lowercase, e.g. `idle`) rather than forcing it into
`UNKNOWN` or `STALL`; this row does not wake the caller. This is a documented
extension beyond the contract's literal verdict enum, not a sixth verdict —
the contract's four verdicts plus `OPEN_PANE` are the only verdict values the
loop reports; only `DEAD`, `STALL`, and `OPEN_PANE` wake the caller.

Only `DEAD`, `STALL`, and `OPEN_PANE` wake the caller — the loop returns
control on that row, same as a `worker_done`/`escalation`/`question`
delivery, for the coordinator to act and then re-run `worker-wait`.
`working` and `UNKNOWN` are visible in the table but never wake anything.

## What the coordinator does per verdict

- **`working`** — leave it alone.
- **`DEAD`** — read the pane first (`orca terminal read --terminal <pane>`) to
  confirm no agent is actually there; only then `orca orchestration
  worker-abandon --dispatch <id>` (fences the worker without claiming its
  process stopped — see its own `--help`). Never abandon from the table alone.
- **`STALL`** with sweep class `approval` — clear the in-scope approval per
  the review-and-routing charter section; anything else in scope is the
  owner's call. A codex "Hooks need review" modal is read before it is
  answered: read the hook commands it names and pick a trusting option only
  when each one is a path on this machine, a shell keyword or builtin, or a
  tool on `PATH`, exactly the rule the wrapper's vet applies; when the
  commands cannot be read (a plugin hook
  source), choose option 3, continue without trusting, and file what was
  seen. It is cleared by the owner's own keystroke in the pane, the only
  way now: Orca 1.4.290 refuses any agent-issued send to this modal
  outright, `agent_prompt_blocked`, whether the coordinator's own `orca
  terminal send` tries it or `scripts/dispatch` does, and a
  `--retry-request` on that same id is refused the same way, so there is no
  scripted retry that lands it. Tell the owner, in plain language, which
  numbered option the
  rule above picks and why, and wait for them to type it into the pane
  themselves; the coordinator's part ends at that judgment, not at the
  keystroke. Redispatch into the cleared pane
  passes `--terminal <pane>` alone; pre-trust is skipped on a reused pane,
  and the post-inject `hook-trust` check still stops the dispatch if the
  modal is back. `scripts/dispatch` never clicks an option itself;
  `scripts/test-dispatch-runtime.sh` checks that no modal keystroke is sent.
  When
  `codex_start_screen_problem` reads this modal, `scripts/dispatch` first
  runs `codex_hooks_vet_homes`. A vet failure reports at once (exit 3, pane
  left open, claim released) without running the script. On a vet pass it
  uses [`scripts/codex-hooks-review-answer`](../../scripts/codex-hooks-review-answer) to confirm the modal
  and read its hook count, then reports the same way; it never sends a
  keystroke. An Orca that could not confirm the modal and a different
  blocked prompt each print their own distinct message. For a structured approval that should be refused, use `orca
  orchestration deny --dispatch <id> --prompt <approval_id> --reason <text>`
  (flag shapes read from the installed Orca CLI's own `orca orchestration
  deny --help`, 1.4.258, since this template's own grounding docs do not
  cover `deny` yet).
- **`STALL`** with sweep class `limit` or `shell` — redispatch elsewhere; the
  worktree and terminal are not reusable as-is.
- **`STALL`** with sweep class `start-screen` or `update` — dismiss/restart
  per `worker-pane-sweep`'s own notes; never inject text into a start screen.
- **`OPEN_PANE`** — `scripts/worker-reap` for the settled dispatch once its
  worktree is confirmed safe to remove, or pass `--reap` to `worker-wait`
  itself so every `OPEN_PANE` row carries the reaper's own measured verdict
  (see below) instead of a follow-up step.
- **`UNKNOWN`** or a bare sweep-class row — read the pane; this is the
  contract's own answer for a case it cannot resolve from measured state.

`scripts/inbox-drain` records each
`worker_done` it reads that names a dispatch id with `scripts/dispatch
--ledger-event worker_done --dispatch-id <id>`. That call is an endpoint check:
it compares the dirty and untracked files of the repository's main checkout at
launch with those at the round end (#289; see "End of a round" in
`docs/runbooks/dispatch.md`), so a change to a path that was clean at launch
and is committed during the round leaves both snapshots clean and is not
named. Each `worker_done` with no dispatch id prints one stderr line naming
the message, is skipped, and makes the drain exit `2` because the round is not
in the ledger. Run the ledger call by hand for a round that was
read some other way, or when the drain reports a ledger failure.

Run the drain in the foreground. It bounds `orca orchestration check` at
30 s (`INBOX_DRAIN_ORCA_TIMEOUT`) and each `dispatch --ledger-event` call at
120 s (`INBOX_DRAIN_DISPATCH_TIMEOUT`). On expiry it kills the whole descendant
process tree, including the inner session `ledger_locked_command` creates.
When `ps` is unavailable or cannot enumerate processes, timeout cleanup reaches
only the outer process group, so descendants in separate sessions can remain.
It saves the raw stdout and any stderr before parsing or reporting failure.
Its exit statuses are:

| Status | Meaning |
|---|---|
| `0` | Batch saved, parsed with `ok: true`, printed, and every `worker_done` recorded in the ledger and settled. |
| `1` | Raw response could not be saved, or Orca exited `0` with an empty, unparsable, or rejected (`ok` is not `true`) response; no `worker_done` was recorded. |
| `2` | Batch consumed and printed, and at least one `worker_done` was not settled: its ledger call failed, timed out or exited nonzero (including dispatch status `4`), or the message has no dispatch id. The stderr line names each failure. |
| `3` | `orca orchestration check` exited nonzero, including Orca's own `2` and `124`; stderr names Orca's status. No `worker_done` was recorded. |
| `124` | `orca orchestration check` timed out; the process tree was killed and the partial raw response was saved. |
| Signal death | SIGINT, SIGTERM or SIGHUP stops and reaps the Orca or ledger child process groups, then restores the signal's default action and re-raises it. Callers see `WIFSIGNALED` or Python's negative `returncode`; shells report `130` (INT), `143` (TERM) or `129` (HUP). Stderr names the signal. |

An argument-parsing error also exits `2`; stderr names the source. When
`dispatch --ledger-event worker_done` or `reap` writes the event row but the
settle fails, it exits `4` and marks the row `settle_failed`. Re-run the same
ledger call for that dispatch id to retry settlement.

A signal received while a child is spawning is deferred until the child is
owned by the reaping context. Orca may already have marked an interrupted batch
handled. Inspect the saved `.json` and `.stderr` files when present and re-run
the ledger call for each
`worker_done` dispatch id in the batch. The `ps` fallback described above also
applies to interrupted child cleanup.

More work for a pane whose dispatch already sent `worker_done` goes as a new
dispatch to the same pane (`scripts/dispatch --terminal <handle> --contract
<path> --spec "<task>" ...`, both required together). When that follow-up
omits `--card`, `--no-card`, and `--parent`, `scripts/dispatch` reuses the
newest tracker card only when the newest matching ledger record identifies a
readable card with a nonempty, non-closed status; otherwise supply an open epic
with `--parent`, choose an explicit card flag, or use `--no-card <reason>`. Text typed
into the pane is outside any dispatch, so Orca sends no stop alerts for it.
Messages to a running worker use `orca orchestration send --to dispatch:<id>`;
because these workers are unsupervised, delivery depends on the worker
running `orca orchestration check` before `worker_done` (the
`mail-before-done` standing rule). Orca's own guide says `send` reopens a
closed worker; that describes `worker-start` workers, not these, so a closed
or finished `scripts/dispatch` worker gets more work only by the new dispatch
above.

For a Codex worker that must push, also pass `--worktree path:<absolute-worktree-path>` so
the wrapper can measure the push destination. Without that binding the brief carries no push
authority. A dispatch still open on the pane blocks a new one; settle the old dispatch through
the measured `worker-abandon` flow before redispatching.

**A handle is not the worker's identity.** Handles rotate when Orca re-attaches a pane
(template #339); a send or `dispatch --terminal` to the old handle fails with `inject_rejected` or reads `exited`;
keep the task and dispatch ids and resolve the live handle before each read, send, dispatch, approval or close:
`orca orchestration dispatch-show --task <task> --json` gives `result.dispatch.assignee_pane_key`; the `orca
worktree ps --json` agent with that `paneKey` is the worker; the `orca terminal list --json` row whose `tabId` and
`leafId` equal the two parts of `assignee_pane_key` is the worker's pane and its `handle` is the live handle; a
worktree can hold several terminals, so never pick the row by worktree alone; never match on a terminal `title`.

**A re-attach can close a dispatch while its agent lives.** After a re-attach,
`dispatch-show` can read `failed` with `termination_reason: operator_close` and no operator close; `reply` to an
open question then fails with `dispatch_inactive` and the inbox gets `Worker lost without reporting`; resolve the
pane as above before treating the worker as dead; if the agent is alive, re-dispatch through `scripts/dispatch
--terminal <live handle>` with a contract that carries the answer; never type the answer into the pane.

Without `--reap`, `worker-wait` never closes a pane, never abandons a
dispatch, and never sends to a pane. It reports; the coordinator decides —
the same rule `worker-pane-sweep` states at its own line 19. With `--reap`,
this no longer holds for `OPEN_PANE` rows: see below.

## `--reap`

Default is off (owner decision): an `OPEN_PANE` row is printed exactly as
described above, with no side effect, regardless of `--once`. With `--reap`,
every `OPEN_PANE` row additionally calls `scripts/worker-reap --task-id <id>
--json` — with no `--dry-run` — for that row's dispatch (the task id comes
from whichever worker-list row last claimed that pane), and folds the
reaper's own record into the row under a `reap` key. This is a real close:
`WorkerReaper.reap(execute=True)` runs `orca terminal close` and `git
worktree remove` for real when its own measurements clear, so `worker-wait
--once --reap` on a Run you do not coordinate can close its settled panes and
delete its worktrees — it is not a read-only inspection in that mode. The
reaper measures, before closing anything: the pane is still present in `orca
terminal list`; no currently-`dispatched` worker-list row claims that same
pane (a newer dispatch may have reused it); and no agent CLI process
(`claude`, `codex`, `cursor`, `cursor-agent`, `agy`, `grok`) has its current
working directory inside the dispatch's worktree. Any one of those failing —
including a measurement that could not be taken at all — refuses the close
and names the reason; the reaper never guesses. A worktree is removed only
when it is clean (untracked `__pycache__/` litter does not count as dirty,
but a tracked change under a `__pycache__/` path still does) and its branch
is contained in `origin/main`, including a squash-merged branch.

A missing `scripts/worker-reap` (a template-applied tree with no sibling
orchestrator checkout) reports `worker_reap_not_found` on the row rather than
raising; `--reap` never aborts the accounting pass over one row's reap call.

## Usage

```bash
# One read-only snapshot of a Run's live dispatches — safe to run from any
# seat, does not touch the message queue or take the lock.
scripts/worker-wait --once --json --run run_abc123

# The continuous loop, for the Run's own coordinator. Holds the per-Run lock
# for as long as any dispatch of the Run is `dispatched`.
scripts/worker-wait --run run_abc123

# Default --run is the Run bound to this terminal; default --stall-minutes is 10.
scripts/worker-wait --stall-minutes 5
```

`--ledger` overrides the dispatch ledger path (default
`~/.mogui/dispatch-ledger.jsonl`, the same file `scripts/dispatch-gate
register` writes to via its `--worker-pid`/`--pane` flags).

The lock is an exclusive `flock` on `<state dir>/worker-wait/<run_id>.lock`
(`~/.mogui` unless `MOGUI_STATE_DIR` is set). The kernel releases it when the
waiter exits, so an empty or leftover lockfile never locks anyone out; the pid
inside is informational only.

## Related docs

- `scripts/inbox-monitor` and `scripts/inbox-drain` — complementary inbox
  readers: the monitor uses non-consuming `check --peek --wait` for wake
  visibility, and the drain performs a one-shot consuming `check` for the
  coordinator's own inbox.
- `scripts/worker-pane-sweep` — the pane classifier this loop calls once per
  pass.
- `docs/charter/05-dispatch-gate.md` — the register step that can now record
  a worker's pid and pane.
- `docs/runbooks/dispatch-timeline.md` — reading back the lifecycle events
  `dispatch`, `dispatch-gate register`, `worker-wait`, and `worker-reap` each
  emit, joined with the ledger and the live `dispatch-show` record.
