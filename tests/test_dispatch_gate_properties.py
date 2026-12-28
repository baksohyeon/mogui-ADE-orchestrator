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

import pytest

import master_runtime.core.dispatch_gate as installed_gate
from property_support import check_property, enumerate_sequences, seeded_sequences

MODULE_OVERRIDE_ENV = "MOGUI_DISPATCH_GATE_MODULE_OVERRIDE"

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
RANDOM_MAX_LEN = 7
ENUM_MAX_LEN = 3

NO_MATCHING_TICKET = "NO_MATCHING_TICKET"
AMBIGUOUS_TICKET = "AMBIGUOUS_TICKET"

# One step of a scenario, as (kind, first, second, third):
#   allow      -> contract index, runtime index, agent count
#   registered -> contract index, runtime index, unused
#   ticket     -> contract index, runtime index, unused (every ticket carries one slot)
#   register   -> contract index, sha mode, runtime index or None
Step = tuple[str, object, object, object]

FULL_RANDOM_OPS: tuple[Step, ...] = (
    *(("allow", contract, runtime, agents)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))
      for agents in (1, 2)),
    *(("registered", contract, runtime, 0)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))),
    *(("ticket", contract, runtime, 0)
      for contract in range(CONTRACT_COUNT)
      for runtime in range(len(RUNTIMES))),
    *(("register", contract, sha_mode, runtime_mode)
      for contract in range(CONTRACT_COUNT)
      for sha_mode in ("full", "prefix", "none")
      for runtime_mode in (0, 1, None)),
)

# The exhaustive pass stays small: two contracts, one runtime, one agent, and a
# full-sha registration only.
ENUM_OPS: tuple[Step, ...] = (
    *(("allow", contract, 0, 1) for contract in range(2)),
    *(("registered", contract, 0, 0) for contract in range(2)),
    *(("ticket", contract, 0, 0) for contract in range(2)),
    *(("register", contract, "full", 0) for contract in range(2)),
)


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
        self.tickets: dict[tuple[str, str], int] = {}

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

    def add_ticket(self, contract: int, runtime: int) -> None:
        sha, name = _pair(contract, runtime)
        self.tickets[(sha, name)] = 1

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
            ledger_path=root / "ledger.jsonl",
            ticket_dir=root / "tickets",
            known_roots_path=root / "missing-known-roots.json",
            tier_policy_path=policy,
        ),
        clock=lambda: NOW,
    )


def _materialize(root: Path, ledger: _Ledger) -> None:
    """Write the ledger and the tickets the scenario has built so far."""

    (root / "ledger.jsonl").write_text(
        "".join(json.dumps(row, sort_keys=True) + "\n" for row in ledger.rows),
        encoding="utf-8",
    )
    ticket_dir = root / "tickets"
    ticket_dir.mkdir(parents=True, exist_ok=True)
    for path in ticket_dir.glob("*.json"):
        path.unlink()
    for (sha, runtime) in ledger.tickets:
        (ticket_dir / f"{runtime}-{sha[:12]}.json").write_text(
            json.dumps(
                {"runtime": runtime, "contract_sha": sha, "issued_ts": NOW, "count": 1},
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )


def _ticket_pairs(root: Path) -> set[tuple[str, str]]:
    return {
        (payload["contract_sha"], payload["runtime"])
        for payload in (
            json.loads(path.read_text(encoding="utf-8"))
            for path in sorted((root / "tickets").glob("*.json"))
        )
    }


def _ticket_snapshot(root: Path) -> dict[str, bytes]:
    """Every ticket file by name and exact bytes, so a rewrite of any field shows."""

    return {
        path.name: path.read_bytes() for path in sorted((root / "tickets").glob("*.json"))
    }


def _read_rows(root: Path) -> list[dict[str, object]]:
    path = root / "ledger.jsonl"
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
    """The decision the invariant prescribes, and the pair it may register onto."""

    tickets = sorted(
        pair for pair in ledger.tickets if runtime is None or pair[1] == runtime
    )
    if sha_filter is not None:
        matching = sorted(pair for pair in tickets if pair[0].startswith(sha_filter))
        if len(matching) > 1:
            return False, AMBIGUOUS_TICKET, None
        if matching:
            pair = matching[0]
            if ledger.pending_for(pair):
                return True, None, pair
            return False, NO_MATCHING_TICKET, None
        # No ticket carries this sha. The gate refuses while any ticket exists at
        # all, and otherwise falls back to the pending rows themselves, where two
        # rows for one contract are as ambiguous as two contracts.
        if tickets:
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

    if not tickets:
        return False, NO_MATCHING_TICKET, None
    if len(tickets) > 1:
        return False, AMBIGUOUS_TICKET, None
    pair = tickets[0]
    if ledger.pending_for(pair):
        return True, None, pair
    return False, NO_MATCHING_TICKET, None


def _run(steps: "tuple[Step, ...] | list[Step]") -> str | None:
    """Drive one scenario; return a ``KIND: detail`` violation, or None if it holds."""

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        gate = _new_gate(root)
        ledger = _Ledger()
        for index, (kind, first, second, third) in enumerate(steps):
            where = f"step {index} ({kind}, {first}, {second}, {third})"
            if kind == "allow":
                ledger.add_allow(int(first), int(second), int(third))
                continue
            if kind == "registered":
                ledger.add_registered(int(first), int(second), f"seed-{index}")
                continue
            if kind == "ticket":
                ledger.add_ticket(int(first), int(second))
                continue
            if kind != "register":
                return f"HARNESS: {where}: unknown step kind"

            contract = int(first)
            runtime = None if third is None else RUNTIMES[int(third)]
            sha_filter = _sha_filter(second, contract)
            allow, reason, pair = _expected(ledger, sha_filter, runtime)
            job_id = f"job-{index}"

            _materialize(root, ledger)
            tickets_before = _ticket_pairs(root)
            snapshot_before = _ticket_snapshot(root)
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
            tickets_after = _ticket_pairs(root)
            snapshot_after = _ticket_snapshot(root)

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

            ledger.rows.append(recorded)
            ledger.tickets = {kept: 1 for kept in tickets_after}
    return None


def test_random_ledgers_and_registrations_hold_the_invariant() -> None:
    # Arrange
    cases = seeded_sequences(
        FULL_RANDOM_OPS,
        base_seed=RANDOM_BASE_SEED,
        count=RANDOM_CASES,
        min_len=1,
        max_len=RANDOM_MAX_LEN,
    )

    # Act
    ran = check_property(_run, cases)

    # Assert
    assert ran == RANDOM_CASES, (
        f"seeds {RANDOM_BASE_SEED}..{RANDOM_BASE_SEED + RANDOM_CASES - 1}"
    )


def test_every_short_ledger_over_two_contracts_holds_the_invariant() -> None:
    # Arrange
    cases = (
        (f"enum:{steps}", steps)
        for steps in enumerate_sequences(ENUM_OPS, max_len=ENUM_MAX_LEN)
    )

    # Act
    ran = check_property(_run, cases)

    # Assert
    assert ran == sum(len(ENUM_OPS) ** length for length in range(1, ENUM_MAX_LEN + 1))


def test_a_ticket_without_a_pending_dispatch_is_refused() -> None:
    """The case the fix restores: a ticket on disk, no pending row to register against."""

    # Arrange: one contract has a ticket, and its pending dispatch was already used.
    steps: tuple[Step, ...] = (
        ("allow", 1, 0, 1),
        ("ticket", 1, 0, 0),
        ("register", 1, "none", 0),
        ("ticket", 1, 0, 0),
        ("register", 1, "full", 0),
    )

    # Act
    violation = _run(steps)

    # Assert
    assert violation is None


@pytest.mark.parametrize("sha_mode", ["full", "prefix"])
def test_a_consumed_pending_dispatch_is_not_reused_by_a_named_sha(sha_mode: str) -> None:
    """One ALLOW, one registration, then a registration naming the same contract."""

    # Arrange
    steps: tuple[Step, ...] = (
        ("allow", 0, 0, 1),
        ("ticket", 0, 0, 0),
        ("register", 0, "none", 0),
        ("ticket", 0, 0, 0),
        ("register", 0, sha_mode, 0),
    )

    # Act
    violation = _run(steps)

    # Assert
    assert violation is None
