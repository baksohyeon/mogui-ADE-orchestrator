"""Property tests for ticket-plus-sha registration in DispatchGate (mgm-5ov1, mgm-6x4).

The invariant, in my own words: a registration that names a contract sha may be
allowed only onto a pending dispatch for that exact contract and runtime. When no
such pending row is left, the gate must refuse with NO_MATCHING_TICKET and leave
the ledger and the ticket directory untouched, rather than raising or borrowing a
pending row that belongs to something else.

Before the fix, the ticket-plus-sha branch of ``_registration_candidate`` built
``matching_pending`` without the emptiness guard its two sibling branches already
had, so a ticket whose pending dispatch had been used reached
``matching_pending[0]`` and raised IndexError instead of refusing.

Each case builds a random ledger (pending ALLOW rows, rows for already registered
jobs) and random on-disk tickets, then runs registrations naming a full sha, a sha
prefix, or no sha, on a named runtime or with none. Every decision is compared
with the one the invariant prescribes for that state, and the decision is then
checked for what it did to the ledger and to the tickets.

The random domain holds composite steps beside single ones. A composite replays a
whole history: an ALLOW that a registration then used, its ticket re-issued, and
another registration naming that sha while the consumed state holds; one contract
allowed on both runtimes; one ALLOW for two agents with both slots filled. The
single steps stay in the domain too, since a weight that favours the composites
crowds them out and the states they reach go unvisited.

A few edge cases sit outside the random domain as named cases, because the draw
cannot be relied on to reach them: a pending row on one runtime with only the
other runtime's ticket on disk, a registration by sha prefix, and an expired
ticket offered to the no-sha path.

Tickets are drawn fresh and expired, since a registration that names a sha still
registers onto an expired ticket while one that names none may not.

Set MOGUI_DISPATCH_GATE_MODULE_OVERRIDE to a copy of the module to replay the same
property against another revision; unset, it exercises the installed one.
"""

from __future__ import annotations

import importlib.util
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Callable, Iterable, Sequence

import pytest

import master_runtime.core.dispatch_gate as installed_gate
from property_support import check_property, enumerate_sequences, seeded_sequences

MODULE_OVERRIDE_ENV = "MOGUI_DISPATCH_GATE_MODULE_OVERRIDE"

LEDGER_NAME = "ledger.jsonl"
TICKET_DIR_NAME = "tickets"

NOW = 1_000.0
CONTRACT_COUNT = 3
# 64 lowercase hex characters each, with distinct 12-character prefixes, so a
# prefix registration can only ever match one contract.
SHAS = tuple(f"{number:02d}" * 32 for number in range(CONTRACT_COUNT))
RUNTIMES = ("codex", "claude")
COMPLETION_CHANNEL = "sentinel-log"
MODEL = "gpt-5.6-luna"
EST_CHARS = (100, 200, 300)
FANOUT_CAP = 1_000

RANDOM_BASE_SEED = 20261228
RANDOM_CASES = 500
RANDOM_MIN_LEN = 3
RANDOM_MAX_LEN = 4
# The floor the generator is held to, under the 278 to 340 registrations that
# selected a consumed dispatch across 21 base seeds when this was measured.
RANDOM_MIN_REACHED_REGISTRATIONS = 250
ENUM_MAX_LEN = 3

NO_MATCHING_TICKET = "NO_MATCHING_TICKET"
AMBIGUOUS_TICKET = "AMBIGUOUS_TICKET"


def _load_gate_module():
    """The installed gate module, or the copy named by the override variable."""

    override = os.environ.get(MODULE_OVERRIDE_ENV)
    if not override:
        return installed_gate
    path = Path(override).resolve()
    name = f"dispatch_gate_override_{abs(hash(str(path)))}"
    if name in sys.modules:
        return sys.modules[name]
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


GATE = _load_gate_module()
GATE_MODULE_PATH = str(Path(GATE.__file__).resolve())

# The gate's own defaults, so an expired ticket here is expired for the module
# under test and still inside the grace window that keeps it on disk.
TICKET_TTL_SECONDS = GATE.DEFAULT_TICKET_TTL_SECONDS
FRESH_AGE = 0
EXPIRED_AGE = TICKET_TTL_SECONDS + 1

# One step of a scenario, as (kind, first, second, third):
#   allow      -> contract index, runtime index, agent count
#   registered -> contract index, runtime index, unused
#   ticket     -> contract index, runtime index, age in seconds
#   register   -> contract index, sha mode, runtime index or None
#   composite  -> a tuple of steps replayed as one unit, so a generator that
#                 draws uniformly can still reach a state that needs a history
Step = tuple[str, object, object, object]


def _consumed_dispatch(contract: int, runtime: int) -> Step:
    """A dispatch allowed and then used, a ticket re-issued, then a registration
    naming that sha while the consumed state holds."""

    return (
        "composite",
        (
            ("allow", contract, runtime, 1),
            ("ticket", contract, runtime, FRESH_AGE),
            ("register", contract, "full", runtime),
            ("ticket", contract, runtime, FRESH_AGE),
            ("register", contract, "full", runtime),
        ),
    )


def _both_slots_used(contract: int, runtime: int) -> Step:
    """One ALLOW for two agents, with two registrations filling both its slots."""

    return (
        "composite",
        (
            ("allow", contract, runtime, 2),
            ("ticket", contract, runtime, FRESH_AGE),
            ("register", contract, "full", runtime),
            ("ticket", contract, runtime, FRESH_AGE),
            ("register", contract, "full", runtime),
        ),
    )


def _cross_runtime_dispatch(contract: int) -> Step:
    """One contract allowed on both runtimes, so a registration for one must not
    consume the other's ALLOW row."""

    return (
        "composite",
        (
            ("allow", contract, 0, 1),
            ("allow", contract, 1, 1),
            ("ticket", contract, 0, FRESH_AGE),
            ("ticket", contract, 1, FRESH_AGE),
            ("register", contract, "full", 0),
            ("register", contract, "full", 1),
        ),
    )


def _expired_ticket_used(contract: int, runtime: int) -> Step:
    """A dispatch allowed, then registered by a sha whose ticket has expired."""

    return (
        "composite",
        (
            ("allow", contract, runtime, 1),
            ("ticket", contract, runtime, EXPIRED_AGE),
            ("register", contract, "full", runtime),
        ),
    )


SINGLE_RANDOM_OPS: tuple[Step, ...] = (
    *(("allow", contract, runtime, agents)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))
      for agents in (1, 2)),
    *(("registered", contract, runtime, 0)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))),
    *(("ticket", contract, runtime, age)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))
      for age in (FRESH_AGE, EXPIRED_AGE)),
    *(("register", contract, sha_mode, runtime_mode)
      for contract in range(CONTRACT_COUNT)
      for sha_mode in ("full", "prefix", "none")
      for runtime_mode in (0, 1, None)),
)

COMPOSITE_RANDOM_OPS: tuple[Step, ...] = (
    *(_consumed_dispatch(contract, runtime)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))),
    *(_expired_ticket_used(contract, runtime)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))),
    *(_cross_runtime_dispatch(contract) for contract in range(CONTRACT_COUNT)),
    *(_both_slots_used(contract, runtime)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))),
)

# The draw is uniform over the domain, so a composite repeated in it is drawn
# that many times as often. A high weight crowds out the single steps, and the
# mutants the single steps catch then pass; four keeps both populations drawn.
COMPOSITE_WEIGHT = 4

FULL_RANDOM_OPS: tuple[Step, ...] = (
    SINGLE_RANDOM_OPS + COMPOSITE_RANDOM_OPS * COMPOSITE_WEIGHT
)

# The exhaustive pass stays small: two contracts, one runtime, one agent, and a
# full-sha registration only. It cannot reach the consumed-dispatch state, which
# needs four steps; the composite steps in the random domain cover that.
ENUM_OPS: tuple[Step, ...] = (
    *(("allow", contract, 0, 1) for contract in range(2)),
    *(("registered", contract, 0, 0) for contract in range(2)),
    *(("ticket", contract, 0, FRESH_AGE) for contract in range(2)),
    *(("register", contract, "full", 0) for contract in range(2)),
)


def _module_note() -> str:
    """Name the module under test, when an override supplied it."""

    if not os.environ.get(MODULE_OVERRIDE_ENV):
        return ""
    return f" (gate module: {GATE_MODULE_PATH})"


def _check(
    prop: Callable[[Sequence[Step]], str | None],
    cases: Iterable[tuple[object, Sequence[Step]]],
) -> int:
    """Run the property, and name the module under test on any failure."""

    try:
        return check_property(prop, cases)
    except AssertionError as error:
        raise AssertionError(f"{error}{_module_note()}") from error


def _reason(decision) -> str:  # noqa: ANN001 - the override module has its own GateDecision
    return getattr(decision.reason, "value", str(decision.reason))


def _pair(contract: int, runtime: int) -> tuple[str, str]:
    return SHAS[contract], RUNTIMES[runtime]


class _Ledger:
    """The rows and tickets a scenario has built, and the dispatches still pending.

    Pending is recomputed from the rows the same way the gate recomputes it:
    walk backwards, give each registration row one slot of an earlier ALLOW row
    for the same (contract sha, runtime), and keep the ALLOW rows whose slots are
    not all used.
    """

    def __init__(self) -> None:
        self.rows: list[dict[str, object]] = []
        self.tickets: dict[tuple[str, str], float] = {}

    def add_allow(self, contract: int, runtime: int, agents: int) -> None:
        sha, name = _pair(contract, runtime)
        self.rows.append(
            {
                "ts": NOW,
                "contract_sha": sha,
                "runtime": name,
                "n_agents": agents,
                "est_chars": EST_CHARS[contract],
                "decision": "ALLOW",
                "reason": "OK",
                "completion_channel": COMPLETION_CHANNEL,
            }
        )

    def add_registered(self, contract: int, runtime: int, job_id: str) -> None:
        sha, name = _pair(contract, runtime)
        self.rows.append(
            {
                "ts": NOW,
                "contract_sha": sha,
                "runtime": name,
                "n_agents": 1,
                "est_chars": EST_CHARS[contract],
                "decision": "ALLOW",
                "reason": "OK",
                "completion_channel": COMPLETION_CHANNEL,
                "job_id": job_id,
            }
        )

    def add_ticket(self, contract: int, runtime: int, age: int) -> None:
        sha, name = _pair(contract, runtime)
        self.tickets[(sha, name)] = NOW - age

    def is_expired(self, pair: tuple[str, str]) -> bool:
        return self.tickets[pair] < NOW - TICKET_TTL_SECONDS

    def valid_tickets(self) -> list[tuple[str, str]]:
        return sorted(pair for pair in self.tickets if not self.is_expired(pair))

    def registered_for(self, pair: tuple[str, str]) -> int:
        return sum(
            1
            for row in self.rows
            if row.get("job_id")
            and (row.get("contract_sha"), row.get("runtime")) == pair
        )

    def pending_entries(self) -> list[dict[str, object]]:
        """The ALLOW rows that still have an unused registration slot."""

        registered: dict[tuple[str, str], int] = {}
        pending: list[dict[str, object]] = []
        for row in reversed(self.rows):
            key = (str(row.get("contract_sha")), str(row.get("runtime")))
            if row.get("job_id"):
                registered[key] = registered.get(key, 0) + 1
            elif row.get("decision") == "ALLOW":
                slots = int(row.get("n_agents") or 1)
                used = min(slots, registered.get(key, 0))
                registered[key] = registered.get(key, 0) - used
                if used < slots:
                    pending.append(row)
        return pending

    def pending_for(self, pair: tuple[str, str]) -> list[dict[str, object]]:
        return [
            row
            for row in self.pending_entries()
            if (row.get("contract_sha"), row.get("runtime")) == pair
        ]

    def consumed_pairs(self) -> list[tuple[str, str]]:
        """Every pair whose dispatch was allowed, then used, with its ticket on disk."""

        return sorted(
            pair
            for pair in self.tickets
            if self.registered_for(pair) > 0 and not self.pending_for(pair)
        )


def _new_gate(root: Path):
    policy = root / "model-tier-policy.json"
    policy.write_text(
        json.dumps(
            {
                "version": 2,
                "tiers": {"efficient": [MODEL]},
                "fanout_caps": {"efficient": FANOUT_CAP},
                "window_seconds": 86_400,
                "runtimes": list(RUNTIMES),
            },
            sort_keys=True,
        )
        + "\n",
        encoding="utf-8",
    )
    return GATE.DispatchGate(
        GATE.DispatchGateConfig(
            ledger_path=root / LEDGER_NAME,
            ticket_dir=root / TICKET_DIR_NAME,
            known_roots_path=root / "missing-known-roots.json",
            tier_policy_path=policy,
        ),
        clock=lambda: NOW,
    )


def _ticket_path(ticket_dir: Path, pair: tuple[str, str]) -> Path:
    """The file a ticket for this (contract sha, runtime) lives in."""

    sha, runtime = pair
    return ticket_dir / f"{runtime}-{sha[:12]}.json"


class _Disk:
    """The ledger and the ticket directory, kept in step with the model.

    The ledger is only appended to, since a row written once never changes, and a
    ticket file is only rewritten when its age changed, so a scenario of a dozen
    registrations costs a dozen appends and a handful of writes.
    """

    def __init__(self, root: Path) -> None:
        self.root = root
        self.ledger_path = root / LEDGER_NAME
        self.ticket_dir = root / TICKET_DIR_NAME
        self.ledger_path.write_text("", encoding="utf-8")
        self.ticket_dir.mkdir(parents=True, exist_ok=True)
        self.rows_written = 0
        self.tickets_written: dict[tuple[str, str], float] = {}

    def sync(self, ledger: _Ledger) -> None:
        with self.ledger_path.open("a", encoding="utf-8") as handle:
            for row in ledger.rows[self.rows_written :]:
                handle.write(json.dumps(row, sort_keys=True) + "\n")
        self.rows_written = len(ledger.rows)

        for pair, issued_ts in ledger.tickets.items():
            if self.tickets_written.get(pair) == issued_ts:
                continue
            sha, runtime = pair
            _ticket_path(self.ticket_dir, pair).write_text(
                json.dumps(
                    {
                        "runtime": runtime,
                        "contract_sha": sha,
                        "issued_ts": issued_ts,
                        "count": 1,
                    },
                    sort_keys=True,
                )
                + "\n",
                encoding="utf-8",
            )
            self.tickets_written[pair] = issued_ts

        for pair in set(self.tickets_written) - set(ledger.tickets):
            _ticket_path(self.ticket_dir, pair).unlink(missing_ok=True)
            del self.tickets_written[pair]


def _consumed_names(
    snapshot_before: dict[str, bytes],
    snapshot_after: dict[str, bytes],
    pairs_before: dict[str, tuple[str, str]],
    consumed: set[tuple[str, str]],
) -> set[str]:
    """The ticket file names the consumed pairs lived in, gone or not.

    A consumed ticket is normally deleted, so its pair is simply absent. This
    names the file instead, so the comparison can exclude it by name.
    """

    return {
        name
        for name in snapshot_before
        if name not in snapshot_after or pairs_before[name] in consumed
    }


def _ticket_state(
    root: Path,
) -> tuple[dict[str, bytes], set[tuple[str, str]], dict[str, tuple[str, str]]]:
    """Every ticket file by name and exact bytes, the pairs they name, and the
    pair each file holds.

    One pass over the directory serves every check, so a refusal is compared on
    bytes and an allow on identity without reading the files twice.
    """

    snapshot: dict[str, bytes] = {}
    pairs: set[tuple[str, str]] = set()
    by_name: dict[str, tuple[str, str]] = {}
    for path in sorted((root / TICKET_DIR_NAME).glob("*.json")):
        raw = path.read_bytes()
        snapshot[path.name] = raw
        payload = json.loads(raw)
        pair = (payload["contract_sha"], payload["runtime"])
        pairs.add(pair)
        by_name[path.name] = pair
    return snapshot, pairs, by_name


def _read_rows(root: Path) -> list[dict[str, object]]:
    path = root / LEDGER_NAME
    if not path.exists():
        return []
    return [
        json.loads(line)
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]


def _sha_filter(sha_mode: object, contract: int) -> str | None:
    if sha_mode == "none":
        return None
    if sha_mode == "prefix":
        return SHAS[contract][:12]
    return SHAS[contract]


def _expected(
    ledger: _Ledger,
    sha_filter: str | None,
    runtime: str | None,
) -> tuple[bool, str | None, tuple[str, str] | None]:
    """The decision the invariant prescribes, and the pair the gate selects.

    The third value is the pair this registration selects, whether it is then
    allowed or refused, and None when ambiguity or a missing ticket means it
    selects nothing. That is what says whether a case exercised a consumed
    dispatch rather than merely building one.
    """

    all_tickets = sorted(
        pair for pair in ledger.tickets if runtime is None or pair[1] == runtime
    )
    if sha_filter is not None:
        # A named sha may still register onto an expired ticket, so the ticket
        # lookup here sees every ticket on disk.
        matching = sorted(pair for pair in all_tickets if pair[0].startswith(sha_filter))
        if len(matching) > 1:
            return False, AMBIGUOUS_TICKET, None
        if matching:
            pair = matching[0]
            if ledger.pending_for(pair):
                return True, None, pair
            return False, NO_MATCHING_TICKET, pair
        # No ticket carries this sha. The gate refuses while any ticket exists at
        # all, and otherwise falls back to the pending rows themselves, where two
        # rows for one contract are as ambiguous as two contracts.
        if all_tickets:
            return False, NO_MATCHING_TICKET, None
        candidates = [
            row
            for row in ledger.pending_entries()
            if str(row.get("contract_sha")).startswith(sha_filter)
            and (runtime is None or row.get("runtime") == runtime)
        ]
        if len(candidates) > 1:
            return False, AMBIGUOUS_TICKET, None
        if len(candidates) == 1:
            row = candidates[0]
            return True, None, (str(row.get("contract_sha")), str(row.get("runtime")))
        return False, NO_MATCHING_TICKET, None

    # Without a sha only a fresh ticket can be picked, so an expired one is
    # invisible here.
    tickets = [
        pair
        for pair in ledger.valid_tickets()
        if runtime is None or pair[1] == runtime
    ]
    if not tickets:
        return False, NO_MATCHING_TICKET, None
    if len(tickets) > 1:
        return False, AMBIGUOUS_TICKET, None
    pair = tickets[0]
    if ledger.pending_for(pair):
        return True, None, pair
    return False, NO_MATCHING_TICKET, pair


class _Reaches:
    """How many registrations actually selected a consumed dispatch.

    The expected decision already says which pair a registration may register
    onto, so a case counts only when that pair is one whose dispatch was allowed,
    then used, with its ticket still on disk. An expired ticket the no-sha path
    cannot select, or an ambiguity that refuses before selection, does not count.
    The exact count comes from a scratch run, so a passing test stays quiet.
    """

    def __init__(self) -> None:
        self.registrations = 0

    def note(self, ledger: _Ledger, pair: tuple[str, str] | None) -> None:
        if pair is not None and pair in ledger.consumed_pairs():
            self.registrations += 1


def _flatten(steps: Sequence[Step]) -> tuple[Step, ...]:
    """Replay composite steps as the single steps they hold."""

    flat: list[Step] = []
    for step in steps:
        if step[0] == "composite":
            flat.extend(step[1])  # type: ignore[arg-type]
        else:
            flat.append(step)
    return tuple(flat)


def _run(
    steps: Sequence[Step],
    *,
    reaches: _Reaches | None = None,
) -> str | None:
    """Drive one scenario; return a ``KIND: detail`` violation, or None if it holds."""

    def note(ledger: _Ledger, pair: tuple[str, str] | None) -> None:
        if reaches is not None:
            reaches.note(ledger, pair)

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        gate = _new_gate(root)
        disk = _Disk(root)
        ledger = _Ledger()
        for index, (kind, first, second, third) in enumerate(_flatten(steps)):
            where = f"step {index} ({kind}, {first}, {second}, {third})"
            if kind == "allow":
                ledger.add_allow(int(first), int(second), int(third))
                continue
            if kind == "registered":
                ledger.add_registered(int(first), int(second), f"seed-{index}")
                continue
            if kind == "ticket":
                ledger.add_ticket(int(first), int(second), int(third))
                continue
            if kind != "register":
                return f"HARNESS: {where}: unknown step kind"

            contract = int(first)
            runtime = None if third is None else RUNTIMES[int(third)]
            sha_filter = _sha_filter(second, contract)
            allow, reason, pair = _expected(ledger, sha_filter, runtime)
            note(ledger, pair)
            job_id = f"job-{index}"

            disk.sync(ledger)
            snapshot_before, tickets_before, pairs_before = _ticket_state(root)
            rows_before = list(ledger.rows)
            try:
                decision = gate.register_job(
                    job_id,
                    lambda _: True,
                    contract_sha=sha_filter,
                    runtime=runtime,
                )
            except Exception as exc:  # noqa: BLE001 - the property is that no state raises
                return f"RAISED: {where}: {type(exc).__name__}: {exc}"
            rows_after = _read_rows(root)
            snapshot_after, tickets_after, _pairs_after = _ticket_state(root)

            if decision.allow != allow or (reason is not None and _reason(decision) != reason):
                return (
                    f"DECISION: {where}: got allow={decision.allow} "
                    f"reason={_reason(decision)}, want allow={allow} reason={reason}"
                )
            if not allow:
                if rows_after != rows_before:
                    return f"REFUSAL_WROTE: {where}: a refused registration changed the ledger"
                if snapshot_after != snapshot_before:
                    return (
                        f"REFUSAL_TOUCHED: {where}: a refused registration changed the "
                        f"ticket files from {sorted(snapshot_before)} to {sorted(snapshot_after)}"
                    )
                continue

            assert pair is not None
            if len(rows_after) != len(rows_before) + 1:
                return (
                    f"ROW_COUNT: {where}: an allowed registration added "
                    f"{len(rows_after) - len(rows_before)} rows"
                )
            recorded = rows_after[-1]
            if (recorded.get("contract_sha"), recorded.get("runtime")) != pair:
                return (
                    f"WRONG_PAIR: {where}: recorded "
                    f"{(recorded.get('contract_sha'), recorded.get('runtime'))} "
                    f"but the pending dispatch it registered against was {pair}"
                )
            if recorded.get("job_id") != job_id or recorded.get("decision") != "ALLOW":
                return f"BAD_ROW: {where}: the appended row is not this registration"
            if not any(
                row.get("n_agents") == recorded.get("n_agents")
                and row.get("est_chars") == recorded.get("est_chars")
                for row in ledger.pending_for(pair)
            ):
                return (
                    f"NOT_PENDING: {where}: registered against "
                    f"(n_agents={recorded.get('n_agents')}, "
                    f"est_chars={recorded.get('est_chars')}), which is not one of the "
                    f"pending rows for {pair}"
                )
            consumed = tickets_before - tickets_after
            expected_consumed = {pair} if pair in tickets_before else set()
            if consumed != expected_consumed:
                return (
                    f"WRONG_TICKET: {where}: consumed {sorted(consumed)}, "
                    f"want {sorted(expected_consumed)}"
                )
            # The ticket directory after an allow has to be exactly the directory
            # before it, minus the ticket this registration consumed. The bytes
            # were read before the call, so a rewritten survivor and a newly
            # created file both show, and a copy left beside its original is an
            # addition here. The common case is no change at all, so the detail is
            # built only when something differs.
            consumed_names = _consumed_names(
                snapshot_before, snapshot_after, pairs_before, consumed
            )
            added = sorted(set(snapshot_after) - set(snapshot_before))
            changed = sorted(
                name
                for name, raw in snapshot_after.items()
                if name in snapshot_before
                and raw != snapshot_before[name]
                and name not in consumed_names
            )
            vanished = sorted(
                name
                for name in snapshot_before
                if name not in snapshot_after and name not in consumed_names
            )
            if added or changed or vanished:
                return (
                    f"ALLOW_TOUCHED: {where}: an allowed registration added {added}, "
                    f"changed {changed} and removed {vanished} among the ticket "
                    f"files it did not consume"
                )

            ledger.rows.append(recorded)
            # The gate wrote this row itself, so it is already on disk.
            disk.rows_written = len(ledger.rows)
            ledger.tickets = {pair: ledger.tickets[pair] for pair in tickets_after}
            # The gate deleted any ticket it consumed; the cache has to forget it,
            # or a re-issued ticket at the same age would never be rewritten.
            for pair in set(disk.tickets_written) - tickets_after:
                del disk.tickets_written[pair]
    return None


def test_random_ledgers_and_registrations_hold_the_invariant() -> None:
    # Arrange
    cases = seeded_sequences(
        FULL_RANDOM_OPS,
        base_seed=RANDOM_BASE_SEED,
        count=RANDOM_CASES,
        min_len=RANDOM_MIN_LEN,
        max_len=RANDOM_MAX_LEN,
    )
    reaches = _Reaches()

    # Act
    ran = _check(lambda steps: _run(steps, reaches=reaches), cases)

    # Assert
    assert ran == RANDOM_CASES, (
        f"seeds {RANDOM_BASE_SEED}..{RANDOM_BASE_SEED + RANDOM_CASES - 1}"
    )
    assert reaches.registrations >= RANDOM_MIN_REACHED_REGISTRATIONS, (
        f"the generator ran {reaches.registrations} registrations that selected a "
        f"consumed dispatch; the property exists to register against that state "
        f"many times, not to build it"
    )


def test_every_short_ledger_over_two_contracts_holds_the_invariant() -> None:
    # Arrange
    cases = (
        (f"enum:{steps}", steps)
        for steps in enumerate_sequences(ENUM_OPS, max_len=ENUM_MAX_LEN)
    )

    # Act
    ran = _check(_run, cases)

    # Assert
    assert ran == sum(len(ENUM_OPS) ** length for length in range(1, ENUM_MAX_LEN + 1))


@pytest.mark.parametrize("sha_mode", ["full", "prefix"])
def test_a_consumed_pending_dispatch_is_not_reused_by_a_named_sha(sha_mode: str) -> None:
    """One ALLOW, one registration, then a registration naming the same contract.

    The ticket for that contract is still on disk when the second registration
    names its sha, so the state the fix restores is reached: the gate refuses,
    leaving the pending row the first registration used where it is.
    """

    # Arrange
    steps: tuple[Step, ...] = (
        ("allow", 0, 0, 1),
        ("ticket", 0, 0, FRESH_AGE),
        ("register", 0, "full", 0),
        ("ticket", 0, 0, FRESH_AGE),
        ("register", 0, sha_mode, 0),
    )

    # Act
    violation = _run(steps)

    # Assert
    assert violation is None, f"{violation}{_module_note()}"


FIXED_CASES: tuple[tuple[str, tuple[Step, ...]], ...] = (
    (
        "a runtime the pending row does not belong to",
        (("allow", 0, 1, 1), ("ticket", 0, 0, FRESH_AGE), ("register", 0, "none", None)),
    ),
    (
        "a ticket matched by a sha prefix",
        (("allow", 0, 0, 1), ("ticket", 0, 0, FRESH_AGE), ("register", 0, "prefix", 0)),
    ),
    (
        "an expired ticket under the no-sha path",
        (("allow", 0, 0, 1), ("ticket", 0, 0, EXPIRED_AGE), ("register", 0, "none", 0)),
    ),
)


@pytest.mark.parametrize(
    ("description", "steps"),
    FIXED_CASES,
    ids=[description for description, _ in FIXED_CASES],
)
def test_a_named_edge_case_holds_the_invariant(
    description: str,
    steps: tuple[Step, ...],
) -> None:
    """Edge cases the random domain cannot be relied on to draw.

    The first allows a dispatch on one runtime and registers with no runtime
    filter while only the other runtime's ticket is on disk, so the pending match
    has to respect the runtime. The second registers by sha prefix, where an exact
    match would find nothing. The third offers only an expired ticket to the
    no-sha path, which may not pick one.
    """

    # Act
    violation = _run(steps)

    # Assert
    assert violation is None, f"{description}: {violation}{_module_note()}"
