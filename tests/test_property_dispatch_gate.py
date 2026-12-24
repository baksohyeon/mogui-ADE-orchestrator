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

import tempfile
from collections.abc import Mapping, Sequence
from pathlib import Path

import pytest

from master_runtime.core.dispatch_gate import (
    DispatchGate,
    DispatchGateConfig,
    DispatchRequest,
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


def _request(contract: Path, runtime: str) -> DispatchRequest:
    return DispatchRequest(
        runtime=runtime,
        model=RUNTIME_MODELS[runtime],
        contract_path=contract,
        est_input_chars=100,
        n_agents=1,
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
