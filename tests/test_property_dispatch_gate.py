"""Property tests for DispatchGate.register_job (BUG-06, fix #532).

BUG-06: register_job accepted a job_id that was already registered, which left
the second ledger row unsettled for good. Each operation here is one
check-then-register of a job id from a small pool, driven through the public API.
"""

from __future__ import annotations

import tempfile
from collections.abc import Sequence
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
ENUM_POOL = JOB_IDS[:2]
RANDOM_BASE_SEED = 20261224
RANDOM_CASES = 200
RANDOM_MAX_LEN = 8
ENUM_MAX_LEN = 4
FANOUT_CAP = 1_000


def _new_gate(root: Path) -> tuple[DispatchGate, DispatchRequest]:
    policy = root / "model-tier-policy.json"
    policy.write_text(
        '{"version": 2, "tiers": {"efficient": ["gpt-5.6-luna"]},'
        f' "fanout_caps": {{"efficient": {FANOUT_CAP}}}, "window_seconds": 86400,'
        ' "runtimes": ["codex"]}\n',
        encoding="utf-8",
    )
    contract = root / "contract.md"
    contract.write_text("property pilot\n", encoding="utf-8")
    gate = DispatchGate(
        DispatchGateConfig(
            ledger_path=root / "ledger.jsonl",
            ticket_dir=root / "tickets",
            known_roots_path=root / "missing-known-roots.json",
            tier_policy_path=policy,
        ),
        clock=lambda: 1_000,
    )
    request = DispatchRequest(
        runtime="codex",
        model="gpt-5.6-luna",
        contract_path=contract,
        est_input_chars=100,
        n_agents=1,
        completion_channel="sentinel-log",
    )
    return gate, request


def _registrations(gate: DispatchGate, job_id: str) -> int:
    return sum(
        1
        for row in gate.ledger_entries()
        if row.get("job_id") == job_id and row.get("decision") == "ALLOW"
    )


def _run(ops: Sequence[str], prop: str) -> str | None:
    """Drive the gate through ``ops``; return a violation of ``prop`` or None."""

    with tempfile.TemporaryDirectory() as tmp:
        gate, request = _new_gate(Path(tmp))
        registered: set[str] = set()
        for step, job_id in enumerate(ops):
            checked = gate.check(request)
            if not checked.allow:
                return f"step {step}: check denied ({checked.reason}), harness is invalid"
            before = gate.ledger_entries()
            decision = gate.register_job(
                job_id,
                lambda _: True,
                contract_sha=checked.contract_sha,
                runtime="codex",
            )
            if prop == "P2" and job_id in registered:
                if decision.allow or decision.reason != ReasonCode.DUPLICATE_JOB_ID:
                    return (
                        f"step {step}: repeat of {job_id} gave allow={decision.allow} "
                        f"reason={decision.reason}, want DUPLICATE_JOB_ID"
                    )
                if gate.ledger_entries() != before:
                    return f"step {step}: denied repeat of {job_id} changed the ledger"
            if decision.allow:
                registered.add(job_id)
            if prop == "P1":
                for known in JOB_IDS:
                    count = _registrations(gate, known)
                    if count > 1:
                        return f"step {step}: {known} has {count} registrations"
    return None


@pytest.mark.parametrize("prop", ["P1", "P2"])
def test_random_sequences_hold_the_property(prop: str) -> None:
    cases = seeded_sequences(
        JOB_IDS,
        base_seed=RANDOM_BASE_SEED,
        count=RANDOM_CASES,
        min_len=1,
        max_len=RANDOM_MAX_LEN,
    )
    ran = check_property(lambda ops: _run(ops, prop), cases)
    assert ran == RANDOM_CASES, f"seeds {RANDOM_BASE_SEED}..{RANDOM_BASE_SEED + RANDOM_CASES - 1}"


@pytest.mark.parametrize("prop", ["P1", "P2"])
def test_every_short_sequence_over_two_ids_holds_the_property(prop: str) -> None:
    cases = (
        (f"enum:{'>'.join(ops)}", ops)
        for ops in enumerate_sequences(ENUM_POOL, max_len=ENUM_MAX_LEN)
    )
    ran = check_property(lambda ops: _run(ops, prop), cases)
    assert ran == sum(len(ENUM_POOL) ** n for n in range(1, ENUM_MAX_LEN + 1))
