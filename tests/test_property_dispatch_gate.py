"""Property tests for DispatchGate.register_job (BUG-06, fix #532).

BUG-06: register_job accepted a job_id that was already registered, which left
the second ledger row unsettled for good. Each operation here is one
check-then-register of a job id under one of two contracts and one of two
runtimes, driven through the public API.

Safety: at most one successful registration per job_id across all contracts and
runtimes (P1), and a repeat is denied with DUPLICATE_JOB_ID and leaves the
ledger unchanged (P2). Liveness: the first registration of a job_id is allowed,
so a gate that denies everything cannot pass.
"""

from __future__ import annotations

import json
import random
import shutil
import tempfile
from collections.abc import Mapping, Sequence
from pathlib import Path

import pytest

from master_runtime.core.dispatch_gate import (
    DispatchGate,
    DispatchGateConfig,
    DispatchRequest,
    GateDecision,
    ReasonCode,
)
from property_support import check_property, enumerate_sequences, seeded_sequences

JOB_IDS = ("job-a", "job-b", "job-c")
CONTRACT_COUNT = 2
RUNTIME_MODELS = {"codex": "gpt-5.6-luna", "claude": "claude-haiku-4-5"}
RUNTIMES = tuple(RUNTIME_MODELS)
RANDOM_BASE_SEED = 20261224
RANDOM_CASES = 200
RANDOM_MAX_LEN = 8
ENUM_MAX_LEN = 4
FANOUT_CAP = 1_000

# One operation: register `job_id` under contract number `contract` on `runtime`.
Op = tuple[str, int, str]
RANDOM_OPS: tuple[Op, ...] = tuple(
    (job, contract, runtime)
    for job in JOB_IDS
    for contract in range(CONTRACT_COUNT)
    for runtime in RUNTIMES
)
# Exhaustive enumeration stays small: two ids and both contracts on one runtime.
ENUM_OPS: tuple[Op, ...] = tuple(
    (job, contract, RUNTIMES[0]) for job in JOB_IDS[:2] for contract in range(CONTRACT_COUNT)
)


def _new_gate(root: Path) -> tuple[DispatchGate, list[Path]]:
    policy = root / "model-tier-policy.json"
    policy.write_text(
        '{"version": 2, "tiers": {"efficient": ["gpt-5.6-luna", "claude-haiku-4-5"]},'
        f' "fanout_caps": {{"efficient": {FANOUT_CAP}}}, "window_seconds": 86400,'
        ' "runtimes": ["codex", "claude"]}\n',
        encoding="utf-8",
    )
    contracts = []
    for number in range(CONTRACT_COUNT):
        contract = root / f"contract-{number}.md"
        contract.write_text(f"property pilot {number}\n", encoding="utf-8")
        contracts.append(contract)
    gate = DispatchGate(
        DispatchGateConfig(
            ledger_path=root / "ledger.jsonl",
            ticket_dir=root / "tickets",
            known_roots_path=root / "missing-known-roots.json",
            tier_policy_path=policy,
        ),
        clock=lambda: 1_000,
    )
    return gate, contracts


def _request(contract: Path, runtime: str, n_agents: int = 1) -> DispatchRequest:
    return DispatchRequest(
        runtime=runtime,
        model=RUNTIME_MODELS[runtime],
        contract_path=contract,
        est_input_chars=100,
        n_agents=n_agents,
        completion_channel="sentinel-log",
    )


def _registrations(rows: Sequence[Mapping[str, object]], job_id: str) -> int:
    return sum(
        1 for row in rows if row.get("job_id") == job_id and row.get("decision") == "ALLOW"
    )


def _run(ops: Sequence[Op], prop: str) -> str | None:
    """Drive the gate through ``ops``; return a ``KIND: detail`` violation of ``prop`` or None."""

    with tempfile.TemporaryDirectory() as tmp:
        gate, contracts = _new_gate(Path(tmp))
        registered: set[str] = set()
        for step, (job_id, contract, runtime) in enumerate(ops):
            checked = gate.check(_request(contracts[contract], runtime))
            if not checked.allow:
                return f"HARNESS: step {step}: check denied ({checked.reason}), harness is invalid"
            before = gate.ledger_entries()
            decision = gate.register_job(
                job_id,
                lambda _: True,
                contract_sha=checked.contract_sha,
                runtime=runtime,
            )
            if job_id not in registered and not decision.allow:
                return (
                    f"LIVENESS: step {step}: first registration of {job_id} was denied "
                    f"({decision.reason})"
                )
            if prop == "P2" and job_id in registered:
                if decision.allow or decision.reason != ReasonCode.DUPLICATE_JOB_ID:
                    return (
                        f"P2: step {step}: repeat of {job_id} gave allow={decision.allow} "
                        f"reason={decision.reason}, want DUPLICATE_JOB_ID"
                    )
                if gate.ledger_entries() != before:
                    return f"P2: step {step}: denied repeat of {job_id} changed the ledger"
            if decision.allow:
                registered.add(job_id)
            if prop == "P1":
                after = gate.ledger_entries()
                added = _registrations(after, job_id) - _registrations(before, job_id)
                wanted = 1 if decision.allow else 0
                if added != wanted:
                    return (
                        f"P1: step {step}: allow={decision.allow} for {job_id} "
                        f"added {added} ALLOW rows, want {wanted}"
                    )
                for known in JOB_IDS:
                    count = _registrations(after, known)
                    if count > 1:
                        return f"P1: step {step}: {known} has {count} registrations"
    return None


@pytest.mark.parametrize("prop", ["P1", "P2"])
def test_random_sequences_hold_the_property(prop: str) -> None:
    cases = seeded_sequences(
        RANDOM_OPS,
        base_seed=RANDOM_BASE_SEED,
        count=RANDOM_CASES,
        min_len=1,
        max_len=RANDOM_MAX_LEN,
    )
    ran = check_property(lambda ops: _run(ops, prop), cases)
    assert ran == RANDOM_CASES, f"seeds {RANDOM_BASE_SEED}..{RANDOM_BASE_SEED + RANDOM_CASES - 1}"


@pytest.mark.parametrize("prop", ["P1", "P2"])
def test_every_short_sequence_over_two_ids_and_contracts_holds_the_property(prop: str) -> None:
    cases = (
        (f"enum:{ops}", ops) for ops in enumerate_sequences(ENUM_OPS, max_len=ENUM_MAX_LEN)
    )
    ran = check_property(lambda ops: _run(ops, prop), cases)
    assert ran == sum(len(ENUM_OPS) ** n for n in range(1, ENUM_MAX_LEN + 1))


# ---------------------------------------------------------------------------
# BUG-02 to BUG-05 (fix #532). Test names carry the finding id so `-k bug0N`
# selects one finding. Reason codes are compared by value because the code
# before the fix has no LEDGER_CORRUPT member.
# ---------------------------------------------------------------------------

BUG02_BASE_SEED = 20261230
BUG03_BASE_SEED = 20261240
BUG04_BASE_SEED = 20261250
BUG05_BASE_SEED = 20261260
BUG_RANDOM_CASES = 100
BUG_RANDOM_MAX_LEN = 6
BUG_ENUM_MAX_LEN = 3
MAX_AGENTS = 4
GARBAGE_CASES = 40
GARBAGE_MAX_LEN = 12
GARBAGE_ALPHABET = '{}[]":,0 1abc\\'
CUT_MARGIN = 8
NO_MATCHING_TICKET = "NO_MATCHING_TICKET"
LEDGER_CORRUPT = "LEDGER_CORRUPT"

CONTRACT_RUNTIME_PAIRS: tuple[tuple[int, str], ...] = tuple(
    (contract, runtime) for contract in range(CONTRACT_COUNT) for runtime in RUNTIMES
)


def _reason(decision: GateDecision) -> str:
    return getattr(decision.reason, "value", str(decision.reason))


def _random_cases(ops: Sequence[object], base_seed: int, max_len: int = BUG_RANDOM_MAX_LEN):
    return seeded_sequences(
        ops, base_seed=base_seed, count=BUG_RANDOM_CASES, min_len=1, max_len=max_len
    )


def _enum_cases(ops: Sequence[object], max_len: int):
    return ((f"enum:{seq}", seq) for seq in enumerate_sequences(ops, max_len=max_len))


def _enum_total(ops: Sequence[object], max_len: int) -> int:
    return sum(len(ops) ** n for n in range(1, max_len + 1))


# BUG-02: a registration under one runtime must not change what another runtime can register.

BUG02_OPS: tuple[tuple[str, int, str], ...] = tuple(
    (kind, contract, runtime)
    for kind in ("check", "register")
    for contract in range(CONTRACT_COUNT)
    for runtime in RUNTIMES
)


def _registrable(root: Path, contract_sha: str, runtime: str) -> bool:
    """Whether a registration would succeed, probed on a copy so the state is untouched."""

    with tempfile.TemporaryDirectory() as tmp:
        copy = Path(tmp) / "state"
        shutil.copytree(root, copy)
        gate, _ = _new_gate(copy)
        return gate.register_job(
            "probe", lambda _: True, contract_sha=contract_sha, runtime=runtime
        ).allow


def _run_bug02(ops: Sequence[tuple[str, int, str]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        gate, contracts = _new_gate(root)
        shas = [
            gate.check(_request(contract, RUNTIMES[0]), record=False).contract_sha
            for contract in contracts
        ]
        registered = 0
        for step, (kind, contract, runtime) in enumerate(ops):
            if kind == "check":
                gate.check(_request(contracts[contract], runtime))
                if not _registrable(root, shas[contract], runtime):
                    return f"LIVENESS: step {step}: a fresh ALLOW cannot be registered"
                continue
            others = [other for other in RUNTIMES if other != runtime]

            def view() -> dict[tuple[int, str], bool]:
                return {
                    (number, other): _registrable(root, shas[number], other)
                    for number in range(CONTRACT_COUNT)
                    for other in others
                }

            before = view()
            registered += 1
            gate.register_job(
                f"job-{registered}",
                lambda _: True,
                contract_sha=shas[contract],
                runtime=runtime,
            )
            after = view()
            if before != after:
                return (
                    f"BUG02: step {step}: registering {runtime} changed what {others} can "
                    f"register, {before} -> {after}"
                )
    return None


def test_bug02_random_sequences_keep_other_runtimes_pending_allows() -> None:
    cases = _random_cases(BUG02_OPS, BUG02_BASE_SEED)
    ran = check_property(_run_bug02, cases)
    assert ran == BUG_RANDOM_CASES, f"seeds from {BUG02_BASE_SEED}"


def test_bug02_every_short_sequence_keeps_other_runtimes_pending_allows() -> None:
    ran = check_property(_run_bug02, _enum_cases(BUG02_OPS, BUG_ENUM_MAX_LEN))
    assert ran == _enum_total(BUG02_OPS, BUG_ENUM_MAX_LEN)


# BUG-03: register_job(contract_sha=None) must consume its ticket.


def _orphan_tickets(gate: DispatchGate, root: Path) -> list[str]:
    slots: dict[tuple[object, object], int] = {}
    for row in gate.ledger_entries():
        if row.get("decision") != "ALLOW":
            continue
        key = (row.get("contract_sha"), row.get("runtime"))
        change = -1 if row.get("job_id") else int(row.get("n_agents") or 1)
        slots[key] = slots.get(key, 0) + change
    orphans = []
    for path in sorted((root / "tickets").glob("*.json")):
        ticket = json.loads(path.read_text(encoding="utf-8"))
        if slots.get((ticket["contract_sha"], ticket["runtime"]), 0) <= 0:
            orphans.append(path.name)
    return orphans


def _run_bug03(ops: Sequence[tuple[int, str]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        gate, contracts = _new_gate(root)
        for step, (contract, runtime) in enumerate(ops):
            checked = gate.check(_request(contracts[contract], runtime))
            if not checked.allow:
                return f"HARNESS: step {step}: check denied ({checked.reason})"
            registered = gate.register_job(f"job-{step}", lambda _: True)
            if not registered.allow:
                return (
                    f"LIVENESS: step {step}: pair {step + 1} of {len(ops)} was denied "
                    f"({_reason(registered)})"
                )
            orphans = _orphan_tickets(gate, root)
            if orphans:
                return f"BUG03: step {step}: tickets left for registered ALLOWs: {orphans}"
    return None


def test_bug03_random_pairs_without_contract_sha_each_register() -> None:
    cases = _random_cases(CONTRACT_RUNTIME_PAIRS, BUG03_BASE_SEED)
    ran = check_property(_run_bug03, cases)
    assert ran == BUG_RANDOM_CASES, f"seeds from {BUG03_BASE_SEED}"


def test_bug03_every_short_pair_sequence_without_contract_sha_registers() -> None:
    ran = check_property(_run_bug03, _enum_cases(CONTRACT_RUNTIME_PAIRS, BUG_ENUM_MAX_LEN))
    assert ran == _enum_total(CONTRACT_RUNTIME_PAIRS, BUG_ENUM_MAX_LEN)


# BUG-04: check(n_agents=k) gives k registration slots, no more.

BUG04_OPS: tuple[tuple[int, int, str], ...] = tuple(
    (agents, contract, runtime)
    for agents in range(1, MAX_AGENTS + 1)
    for contract in range(CONTRACT_COUNT)
    for runtime in RUNTIMES
)


def _run_bug04(ops: Sequence[tuple[int, int, str]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        gate, contracts = _new_gate(root)
        jobs = 0
        for step, (agents, contract, runtime) in enumerate(ops):
            checked = gate.check(_request(contracts[contract], runtime, agents))
            if not checked.allow:
                return f"HARNESS: step {step}: check denied ({checked.reason})"
            for slot in range(1, agents + 2):
                jobs += 1
                decision = gate.register_job(
                    f"job-{jobs}",
                    lambda _: True,
                    contract_sha=checked.contract_sha,
                    runtime=runtime,
                )
                if slot <= agents and not decision.allow:
                    return (
                        f"BUG04: step {step}: registration {slot} of {agents} approved "
                        f"agents was denied ({_reason(decision)})"
                    )
                if slot > agents and (decision.allow or _reason(decision) != NO_MATCHING_TICKET):
                    return (
                        f"BUG04: step {step}: registration {slot} for {agents} approved "
                        f"agents gave allow={decision.allow} reason={_reason(decision)}"
                    )
            if list((root / "tickets").glob("*.json")):
                return f"BUG04: step {step}: a ticket is left after all {agents} slots were used"
    return None


def test_bug04_random_rounds_register_every_approved_agent_and_no_more() -> None:
    ran = check_property(_run_bug04, _random_cases(BUG04_OPS, BUG04_BASE_SEED, max_len=3))
    assert ran == BUG_RANDOM_CASES, f"seeds from {BUG04_BASE_SEED}"


def test_bug04_every_agent_count_registers_every_approved_agent_and_no_more() -> None:
    ran = check_property(_run_bug04, _enum_cases(BUG04_OPS, 2))
    assert ran == _enum_total(BUG04_OPS, 2)


# BUG-05: a torn or garbled ledger row must produce a decision, never an exception.
# Garbage here is valid UTF-8 text. Bytes that are not UTF-8 still raise
# UnicodeDecodeError in _read_entries, which #532 does not cover; src/ is out of
# scope for this unit, so that case is reported, not asserted.


def _last_line_length() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        gate, contracts = _new_gate(Path(tmp))
        gate.check(_request(contracts[1], RUNTIMES[1]))
        return len((Path(tmp) / "ledger.jsonl").read_text(encoding="utf-8").rstrip("\n"))


def _garbage_ops() -> tuple[tuple[str, str], ...]:
    rng = random.Random(BUG05_BASE_SEED)
    return tuple(
        (
            "garbage",
            "{" + "".join(rng.choice(GARBAGE_ALPHABET) for _ in range(rng.randint(0, GARBAGE_MAX_LEN))),
        )
        for _ in range(GARBAGE_CASES)
    )


def _has_torn_line(text: str) -> bool:
    for line in text.splitlines():
        if not line.strip():
            continue
        try:
            json.loads(line)
        except json.JSONDecodeError:
            return True
    return False


def _mutate(text: str, op: tuple[str, object]) -> str:
    kind, arg = op
    if kind == "garbage":
        return text + str(arg)
    head, newline, last = text.rstrip("\n").rpartition("\n")
    return head + newline + last[: int(str(arg))]


def _run_bug05(ops: Sequence[tuple[str, object]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        gate, contracts = _new_gate(root)
        gate.check(_request(contracts[0], RUNTIMES[0]))
        gate.check(_request(contracts[1], RUNTIMES[1]))
        ledger = root / "ledger.jsonl"
        text = ledger.read_text(encoding="utf-8")
        for op in ops:
            text = _mutate(text, op)
        ledger.write_text(text, encoding="utf-8")
        decision = gate.check(_request(contracts[0], RUNTIMES[0]))
        if not _has_torn_line(text):
            return None
        if decision.allow or _reason(decision) != LEDGER_CORRUPT:
            return (
                f"BUG05: torn ledger gave allow={decision.allow} reason={_reason(decision)}, "
                f"want a {LEDGER_CORRUPT} denial"
            )
        if ledger.read_text(encoding="utf-8") != text:
            return "BUG05: a denied check changed the torn ledger"
    return None


def test_bug05_every_truncation_point_of_the_last_row_gives_a_decision() -> None:
    cuts = tuple(("cut", point) for point in range(_last_line_length() + CUT_MARGIN))
    ran = check_property(_run_bug05, _enum_cases(cuts, 1))
    assert ran == len(cuts)


def test_bug05_random_truncation_and_garbage_give_a_decision() -> None:
    cuts = tuple(("cut", point) for point in range(_last_line_length() + CUT_MARGIN))
    cases = _random_cases(cuts + _garbage_ops(), BUG05_BASE_SEED, max_len=3)
    ran = check_property(_run_bug05, cases)
    assert ran == BUG_RANDOM_CASES, f"seeds from {BUG05_BASE_SEED}"
