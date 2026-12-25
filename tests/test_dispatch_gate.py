from __future__ import annotations

from windows_exec_surface import skip_windows_exec_surface
import hashlib
import json
import os
import re
import runpy
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

import master_runtime.core.dispatch_gate as dispatch_gate
import master_runtime.core.dispatch_timeline as dispatch_timeline
from master_runtime.core.dispatch_gate import (
    DispatchGate,
    DispatchGateConfig,
    DispatchRequest as _DispatchRequest,
    GateDecision,
    ReasonCode,
)
from master_runtime.core.watchdog import StallStatus, check_stall


def DispatchRequest(*args, **kwargs):
    kwargs.setdefault("completion_channel", "sentinel-log")
    kwargs.setdefault("model", "gpt-5.6-luna")
    return _DispatchRequest(*args, **kwargs)


def test_dispatch_gate_config_preserves_old_positional_arity(tmp_path: Path) -> None:
    config = DispatchGateConfig(
        tmp_path / "ledger.jsonl",
        tmp_path / "tickets",
        tmp_path / "known-roots.json",
        101,
        202,
        303,
        frozenset({"premium"}),
        404,
        505,
    )

    assert config.single_dispatch_char_limit == 101
    assert config.batch_dispatch_char_limit == 202
    assert config.duplicate_window_seconds == 303
    assert config.high_cost_runtimes == frozenset({"premium"})
    assert config.ticket_ttl_seconds == 404
    assert config.expired_ticket_gc_grace_seconds == 505
    assert config.tier_policy_path == dispatch_gate._default_tier_policy_path()


def test_check_without_completion_channel_records_denial_in_ledger(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "missing completion channel")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            model="gpt-5.6-luna",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.NO_COMPLETION_CHANNEL
    assert _ledger_entries(tmp_path)[-1]["reason"] == "NO_COMPLETION_CHANNEL"


def test_check_records_orchestration_completion_channel(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "orchestration completion channel")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
            model="gpt-5.6-luna",
        )
    )

    assert decision.allow is True
    assert _ledger_entries(tmp_path)[-1]["completion_channel"] == "orchestration"


def test_ledger_append_preserves_existing_bytes(tmp_path: Path) -> None:
    first_contract = _contract(tmp_path, "first ledger decision")
    second_contract = _contract(tmp_path, "second ledger decision")
    gate = _gate(tmp_path, now=1_000)

    gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=first_contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
            model="gpt-5.6-luna",
        )
    )
    ledger = tmp_path / "ledger.jsonl"
    first_line = ledger.read_bytes().splitlines(keepends=True)[0]

    gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=second_contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
            model="gpt-5.6-luna",
        )
    )

    assert ledger.read_bytes().startswith(first_line)
    assert len(_ledger_entries(tmp_path)) == 2


def test_check_without_model_records_denial_in_ledger(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "missing model")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.NO_MODEL
    assert _ledger_entries(tmp_path)[-1]["reason"] == "NO_MODEL"


def test_model_session_roots_cover_supported_runtimes(tmp_path: Path) -> None:
    roots = dispatch_gate._model_session_roots(
        {dispatch_gate.MODEL_SESSION_ROOTS_ENV: str(tmp_path)}
    )

    assert set(roots) == {"codex", "claude", "cursor", "agy", "grok"}
    assert roots["cursor"] == (tmp_path.resolve(),)


def test_check_records_model(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "model recorded")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
            model="gpt-5.6-luna",
        )
    )

    assert decision.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["model"] == "gpt-5.6-luna"
    assert entry["cost_proxy"] == 10_000


def test_tier_policy_allows_worker_model(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "allowed tier model")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK


def test_check_can_evaluate_without_recording(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "dry-run allowed tier model")
    dry_run_contract = _contract(tmp_path, "dry-run separate contract")
    gate = _gate(tmp_path, now=1_000)

    recorded = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )
    before = (tmp_path / "ledger.jsonl").read_text(encoding="utf-8")

    dry_run = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=dry_run_contract,
            est_input_chars=10_000,
            n_agents=1,
        ),
        record=False,
    )

    assert recorded.allow is True
    assert dry_run.allow is True
    assert (tmp_path / "ledger.jsonl").read_text(encoding="utf-8") == before
    dry_run_ticket = (
        tmp_path
        / "dispatch-tickets"
        / f"codex-{_sha256(dry_run_contract)[:12]}.json"
    )
    assert not dry_run_ticket.exists()


def test_tier_policy_denies_top_tier_and_ledgers_model(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "denied tier model")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-sol",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    entry = _ledger_entries(tmp_path)[-1]
    assert decision.allow is False
    assert decision.reason == ReasonCode.TIER_POLICY
    assert entry["reason"] == "TIER_POLICY"
    assert entry["model"] == "gpt-5.6-sol"


def test_tier_override_allows_top_tier_and_ledgers_reason(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "overridden tier model")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-sol",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            tier_override="owner approved incident response",
        )
    )

    entry = _ledger_entries(tmp_path)[-1]
    assert decision.allow is True
    assert decision.tier_override == "owner approved incident response"
    assert entry["model"] == "gpt-5.6-sol"
    assert entry["tier_override"] == "owner approved incident response"


def test_empty_tier_override_is_invalid(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "empty tier override")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-sol",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            tier_override="   ",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.INVALID_REQUEST


@skip_windows_exec_surface
def test_dispatch_report_backticks_block_dispatch_when_version_changed(tmp_path: Path) -> None:
    dispatch = (Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "dispatch").read_text(
        encoding="utf-8"
    )
    start = dispatch.index("release_wrapper_break_blocks() {")
    end = dispatch.index("\n}\n\n# Keep stdout and stderr separate", start) + 2
    release_function = dispatch[start:end]

    fake_orca = tmp_path / "orca"
    fake_orca.write_text(
        "#!/bin/bash\n"
        "if [ \"$1\" = \"status\" ] && [ \"$2\" = \"--json\" ]; then "
        "printf '%s\\n' '{\"result\":{\"runtime\":{\"appVersion\":\"1.4.282\"}}}'; "
        "if [ -n \"${FAIL_STATUS:-}\" ] && [ -f \"$FAIL_STATUS\" ]; then exit 1; fi; fi\n",
        encoding="utf-8",
    )
    fake_orca.chmod(0o755)
    release = tmp_path / "release-check"
    release.write_text(
        "#!/bin/bash\n"
        "echo called >> \"$RELEASE_LOG\"\n"
        "if [ -n \"${FORCE_UNMEASURABLE:-}\" ]; then "
        "if [ -n \"${FORCE_EXIT2_BROKEN:-}\" ]; then "
        "printf '%s\\n' '- `terminal create`: **broken**' > \"$ORCA_RELEASE_REPORT\"; "
        "else printf '%s\\n' 'Orca release: R5 (0 changed, 0 broken)' > \"$ORCA_RELEASE_REPORT\"; fi; "
        "exit 2; fi\n"
        "printf '%s\\n' '- `terminal create`: **broken**' > \"$ORCA_RELEASE_REPORT\"\n"
        "echo 'Orca release: R3 (1 changed, 1 broken)'\n"
        "exit 1\n",
        encoding="utf-8",
    )
    release.chmod(0o755)
    state = tmp_path / "state.json"
    report = tmp_path / "report.md"
    log = tmp_path / "calls.log"
    state.write_text(
        json.dumps({"version": "1.4.281", "state": "R2", "checkerVersion": "2"}),
        encoding="utf-8",
    )
    for index in range(6):
        (tmp_path / f"orca-release-report.{index}.md").write_text(f"old {index}\n", encoding="utf-8")
    active_report = tmp_path / "orca-release-report.0.md"
    (tmp_path / "orca-release-report.0.md.active").write_text("active\n", encoding="utf-8")

    script = tmp_path / "run.sh"
    script.write_text(
        "set -u\n"
        f"{release_function}\n"
        "orca_release_check_before_dispatch\n",
        encoding="utf-8",
    )
    env = dict(
        os.environ,
        SCRIPTS_DIR=str(tmp_path),
        STATE_DIR=str(tmp_path),
        ORCA_RELEASE_CHECK=str(release),
        ORCA_RELEASE_STATE=str(state),
        ORCA_BIN=str(fake_orca),
        RELEASE_LOG=str(log),
        FAIL_STATUS=str(tmp_path / "fail-status"),
    )
    changed = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)
    assert changed.returncode == 2
    assert log.read_text(encoding="utf-8").splitlines() == ["called"]
    assert len(list(tmp_path.glob("orca-release-report.*.md"))) <= 6
    assert active_report.exists()

    state.write_text(
        json.dumps({"version": "1.4.282", "state": "R2", "checkerVersion": "3"}),
        encoding="utf-8",
    )
    log.unlink()
    cached = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)
    assert cached.returncode == 0
    assert "Orca release: cached R2 (1.4.282)" in cached.stdout
    assert not log.exists()

    (tmp_path / "fail-status").write_text("status fails after emitting JSON\n", encoding="utf-8")
    forced = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)
    assert forced.returncode == 2
    assert log.read_text(encoding="utf-8").splitlines() == ["called"]

    env["FORCE_UNMEASURABLE"] = "1"
    unmeasured = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)
    assert unmeasured.returncode == 0
    assert "unmeasurable" in unmeasured.stdout

    env["FORCE_EXIT2_BROKEN"] = "1"
    broken_unmeasured = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)
    assert broken_unmeasured.returncode == 2
    assert "blocks dispatch" in broken_unmeasured.stderr


@skip_windows_exec_surface
def test_dispatch_does_not_reuse_old_checker_version(tmp_path: Path) -> None:
    dispatch = (Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "dispatch").read_text(
        encoding="utf-8"
    )
    start = dispatch.index("orca_release_check_before_dispatch() {")
    end = dispatch.index("\n}\n\n# Keep stdout and stderr separate", start) + 2
    release_function = dispatch[start:end]

    fake_orca = tmp_path / "orca"
    fake_orca.write_text(
        "#!/bin/bash\n"
        "printf '%s\\n' '{\"result\":{\"runtime\":{\"appVersion\":\"1.4.282\"}}}'\n",
        encoding="utf-8",
    )
    fake_orca.chmod(0o755)
    release = tmp_path / "release-check"
    release.write_text(
        "#!/bin/bash\n"
        "echo called >> \"$RELEASE_LOG\"\n"
        "printf '%s\\n' 'Orca release: R5 (0 changed, 0 broken)'\n"
        "exit 2\n",
        encoding="utf-8",
    )
    release.chmod(0o755)
    state = tmp_path / "state.json"
    state.write_text(
        json.dumps({"version": "1.4.282", "state": "R2", "checkerVersion": "2"}),
        encoding="utf-8",
    )
    report = tmp_path / "report.md"
    log = tmp_path / "calls.log"
    script = tmp_path / "run.sh"
    script.write_text(
        "set -u\n" + release_function + "\n" + "orca_release_check_before_dispatch\n",
        encoding="utf-8",
    )
    env = dict(
        os.environ,
        SCRIPTS_DIR=str(tmp_path),
        STATE_DIR=str(tmp_path),
        ORCA_RELEASE_CHECK=str(release),
        ORCA_RELEASE_STATE=str(state),
        ORCA_RELEASE_REPORT=str(report),
        ORCA_BIN=str(fake_orca),
        RELEASE_LOG=str(log),
    )

    result = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)

    assert result.returncode == 0
    assert "Orca release: cached R2" not in result.stdout
    assert log.read_text(encoding="utf-8").splitlines() == ["called"]


@skip_windows_exec_surface
def test_dispatch_creates_report_parent_before_active_marker(tmp_path: Path) -> None:
    dispatch = (Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "dispatch").read_text(
        encoding="utf-8"
    )
    start = dispatch.index("release_wrapper_break_blocks() {")
    end = dispatch.index("\n}\n\n# Keep stdout and stderr separate", start) + 2
    release_function = dispatch[start:end]

    fake_orca = tmp_path / "orca"
    fake_orca.write_text(
        "#!/bin/bash\n"
        "printf '%s\\n' '{\"result\":{\"runtime\":{\"appVersion\":\"1.4.282\"}}}'\n",
        encoding="utf-8",
    )
    fake_orca.chmod(0o755)
    release = tmp_path / "release-check"
    release.write_text(
        "#!/bin/bash\n"
        "printf '%s\\n' 'Orca release: R2 (0 changed, 0 broken)' > \"$ORCA_RELEASE_REPORT\"\n",
        encoding="utf-8",
    )
    release.chmod(0o755)
    state = tmp_path / "state.json"
    state.write_text(
        json.dumps({"version": "1.4.281", "state": "R2", "checkerVersion": "2"}),
        encoding="utf-8",
    )
    report = tmp_path / "reports" / "report.md"
    script = tmp_path / "run.sh"
    script.write_text(
        "set -u\n"
        f"{release_function}\n"
        "orca_release_check_before_dispatch\n",
        encoding="utf-8",
    )
    env = dict(
        os.environ,
        SCRIPTS_DIR=str(tmp_path),
        STATE_DIR=str(tmp_path),
        ORCA_RELEASE_CHECK=str(release),
        ORCA_RELEASE_STATE=str(state),
        ORCA_RELEASE_REPORT=str(report),
        ORCA_BIN=str(fake_orca),
    )

    result = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, check=False)

    assert result.returncode == 0
    assert list(report.parent.glob("report.*.md"))


@skip_windows_exec_surface
def test_dispatch_wrapper_summary_matches_complete_command_entries(tmp_path: Path) -> None:
    dispatch = (Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "dispatch").read_text(
        encoding="utf-8"
    )
    start = dispatch.index("release_wrapper_break_blocks() {")
    end = dispatch.index("\n}\n\norca_release_check_before_dispatch", start) + 2
    helper = dispatch[start:end]
    script = tmp_path / "run.sh"
    script.write_text(
        "set -u\n"
        f"{helper}\n"
        "if release_wrapper_break_blocks \"$1\" \"$2\"; then exit 2; fi\n",
        encoding="utf-8",
    )

    false_positive = subprocess.run(
        ["bash", str(script), str(tmp_path / "missing.md"), "WARN: broken commands: terminal create-extra"],
        capture_output=True,
        text=True,
        check=False,
    )
    exact_match = subprocess.run(
        ["bash", str(script), str(tmp_path / "missing.md"), "WARN: broken commands: terminal create, terminal create-extra"],
        capture_output=True,
        text=True,
        check=False,
    )

    assert false_positive.returncode == 0
    assert exact_match.returncode == 2


def test_missing_tier_policy_fails_closed(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "missing tier policy")
    gate = _gate(
        tmp_path,
        now=1_000,
        tier_policy_path=tmp_path / "missing-policy.json",
    )

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.TIER_POLICY_UNAVAILABLE
    assert _ledger_entries(tmp_path)[-1]["reason"] == "TIER_POLICY_UNAVAILABLE"


def test_default_tier_policy_env_overrides_paths(tmp_path: Path) -> None:
    override = tmp_path / "override-policy.json"
    override.write_text("{}", encoding="utf-8")
    assert (
        dispatch_gate._default_tier_policy_path(
            repo_root=tmp_path,
            environ={"DISPATCH_TIER_POLICY": str(override)},
        )
        == override
    )


def test_default_tier_policy_uses_template_when_instance_absent(tmp_path: Path) -> None:
    """Without DISPATCH_TIER_POLICY and without instance file → template path."""
    # Isolate under tmp_path so an onboarded checkout cannot poison the assertion.
    (tmp_path / "master-ops").mkdir()
    template = tmp_path / dispatch_gate.DEFAULT_TIER_POLICY_RELATIVE_PATH
    template.write_text("{}", encoding="utf-8")
    (tmp_path / "config").mkdir()
    assert (
        dispatch_gate._default_tier_policy_path(repo_root=tmp_path, environ={})
        == template
    )


def test_default_tier_policy_prefers_instance_when_present(tmp_path: Path) -> None:
    """When config/model-tier-policy.json exists, it is preferred over template."""
    (tmp_path / "master-ops").mkdir()
    (tmp_path / dispatch_gate.DEFAULT_TIER_POLICY_RELATIVE_PATH).write_text(
        "{}", encoding="utf-8"
    )
    (tmp_path / "config").mkdir()
    instance = tmp_path / dispatch_gate.INSTANCE_TIER_POLICY_RELATIVE_PATH
    instance.write_text(
        json.dumps(
            {
                "version": 2,
                "tiers": {"top": [], "efficient": []},
                "fanout_caps": {"top": 1, "unknown": 1},
                "window_seconds": 86400,
            }
        ),
        encoding="utf-8",
    )
    assert (
        dispatch_gate._default_tier_policy_path(repo_root=tmp_path, environ={})
        == instance
    )


def test_instance_tier_policy_example_is_loadable_version_2() -> None:
    """The shipped example must parse as a version-2 policy the gate accepts."""
    example = (
        Path(dispatch_gate.__file__).resolve().parents[3]
        / "config"
        / "model-tier-policy.example.json"
    )
    policy = dispatch_gate._load_tier_policy(example)
    assert policy.version >= 2
    # Example ships no top cap and no unknown cap. Top-tier approval is asked by
    # master-ops/scripts/dispatch; an unlisted model is not blocked on fanout,
    # while the gate treats missing caps as uncapped for every tier.
    assert policy.fanout_caps == {}
    assert policy.cap_for("unknown") is None
    assert policy.cap_for("top") is None


def test_unparseable_tier_policy_fails_closed(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "unparseable tier policy")
    policy = tmp_path / "broken-policy.json"
    policy.write_text("not-json\n", encoding="utf-8")
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.TIER_POLICY_UNAVAILABLE


def test_noncanonical_denied_tier_never_fails_open(tmp_path: Path) -> None:
    for unknown_model in ("deny", "warn"):
        case_dir = tmp_path / unknown_model
        case_dir.mkdir()
        contract = _contract(case_dir, f"noncanonical denied tier {unknown_model}")
        policy = case_dir / "model-tier-policy.json"
        policy.write_text(
            json.dumps(
                {
                    "version": 1,
                    "worker_allowed": [],
                    "worker_denied_tiers": ["gpt-5.6-sol "],
                    "unknown_model": unknown_model,
                }
            ),
            encoding="utf-8",
        )
        gate = _gate(case_dir, now=1_000, tier_policy_path=policy)

        decision = gate.check(
            DispatchRequest(
                runtime="codex",
                model="gpt-5.6-sol",
                contract_path=contract,
                est_input_chars=10_000,
                n_agents=1,
            )
        )

        assert decision.allow is False
        assert decision.reason == ReasonCode.TIER_POLICY_UNAVAILABLE
        assert _ledger_entries(case_dir)[-1]["reason"] == "TIER_POLICY_UNAVAILABLE"
        assert not (case_dir / "dispatch-tickets").exists()


def test_noncanonical_requested_model_is_invalid_request(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "noncanonical requested model")
    gate = _gate(
        tmp_path,
        now=1_000,
        tier_policy_path=_tier_policy(tmp_path, unknown_model="warn"),
    )

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-sol ",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.INVALID_REQUEST
    assert _ledger_entries(tmp_path)[-1]["reason"] == "INVALID_REQUEST"
    assert not (tmp_path / "dispatch-tickets").exists()


def test_unknown_model_is_warned_even_by_legacy_deny_setting(tmp_path: Path) -> None:
    deny_dir = tmp_path / "deny"
    deny_dir.mkdir()
    deny_contract = _contract(deny_dir, "unknown model denied")
    deny_gate = _gate(
        deny_dir,
        now=1_000,
        tier_policy_path=_tier_policy(deny_dir, unknown_model="deny"),
    )
    deny_decision = deny_gate.check(
        DispatchRequest(
            runtime="codex",
            model="future-model",
            contract_path=deny_contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    warn_dir = tmp_path / "warn"
    warn_dir.mkdir()
    warn_contract = _contract(warn_dir, "unknown model warned")
    warn_gate = _gate(
        warn_dir,
        now=1_000,
        tier_policy_path=_tier_policy(warn_dir, unknown_model="warn"),
    )
    warn_decision = warn_gate.check(
        DispatchRequest(
            runtime="codex",
            model="future-model",
            contract_path=warn_contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert deny_decision.allow is True
    assert deny_decision.reason == ReasonCode.OK
    assert deny_decision.warnings[0] == ReasonCode.TIER_POLICY
    assert _ledger_entries(deny_dir)[-1]["model_status"] == "needs measurement"
    assert warn_decision.allow is True
    assert warn_decision.warnings == (
        ReasonCode.TIER_POLICY,
        ReasonCode.CONTRACT_FRONT_MATTER_MISSING,
    )


def test_check_records_sentinel_log_completion_channel(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "sentinel-log completion channel")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="sentinel-log",
            model="gpt-5.6-luna",
        )
    )

    assert decision.allow is True
    assert _ledger_entries(tmp_path)[-1]["completion_channel"] == "sentinel-log"


def test_r1_allows_dispatch_under_budget(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "normal contract")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            purpose="small dispatch",
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert decision.cost_proxy == 10_000


def test_r1_denies_single_contract_over_limit(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "oversized contract")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=500_001,
            n_agents=1,
            purpose="too large",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.BUDGET_EXCEEDED


def test_r1_denies_batch_cost_over_limit(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "large batch contract")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=400_000,
            n_agents=3,
            purpose="large batch",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.BUDGET_EXCEEDED
    assert decision.cost_proxy == 1_200_000
    assert _ledger_entries(tmp_path)[-1]["cost_proxy"] == 1_200_000


def test_unmeasured_contract_fails_closed_before_validation_and_budget(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "readable but deliberately unmeasured")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=None,
            n_agents=1_000_000,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.CONTRACT_UNREADABLE
    assert decision.cost_proxy == 0
    assert _ledger_entries(tmp_path)[-1]["est_chars"] is None


def test_r2_allows_single_high_cost_runtime_with_warning(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "single fable contract")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="fable",
            contract_path=contract,
            est_input_chars=120_000,
            n_agents=1,
            purpose="single high-cost analysis",
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert decision.warnings == (
        ReasonCode.CONTRACT_FRONT_MATTER_MISSING,
        ReasonCode.HIGH_COST_RUNTIME,
    )


def test_check_allow_issues_dispatch_ticket_with_contract_fixture(
    tmp_path: Path,
) -> None:
    contract = _dispatch_contract(tmp_path, runtime="grok")
    gate = _gate(tmp_path, now=1_700_000_000)

    decision = gate.check(
        DispatchRequest(
            runtime="grok",
            contract_path=contract,
            est_input_chars=25_000,
            n_agents=3,
            purpose="u5 ticket issuance",
        )
    )

    contract_sha = _sha256(contract)
    ticket = tmp_path / "dispatch-tickets" / f"grok-{contract_sha[:12]}.json"

    assert decision.allow is True
    assert decision.contract_sha == contract_sha
    assert json.loads(ticket.read_text(encoding="utf-8")) == {
        "runtime": "grok",
        "contract_sha": contract_sha,
        "issued_ts": 1_700_000_000,
        "count": 3,
    }


def test_check_deny_does_not_issue_dispatch_ticket(tmp_path: Path) -> None:
    contract = _dispatch_contract(tmp_path, runtime="codex")
    gate = _gate(tmp_path, now=1_700_000_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=500_001,
            n_agents=1,
            purpose="u5 denial path",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.BUDGET_EXCEEDED
    assert not (tmp_path / "dispatch-tickets").exists()


def test_check_rejects_invalid_runtimes_without_ticket(
    tmp_path: Path,
) -> None:
    contract = _dispatch_contract(tmp_path, runtime="codex")
    invalid_runtimes = ("../escape", "Codex", "a" * 33)

    for runtime in invalid_runtimes:
        case_dir = tmp_path / runtime.replace("/", "_")
        gate = DispatchGate(
            DispatchGateConfig(
                ledger_path=case_dir / "ledger.jsonl",
                ticket_dir=case_dir / "dispatch-tickets",
            ),
            clock=lambda: 1_700_000_000,
        )

        decision = gate.check(
            DispatchRequest(
                runtime=runtime,
                contract_path=contract,
                est_input_chars=25_000,
                n_agents=1,
                purpose="u5 invalid runtime regression",
            )
        )

        assert decision.allow is False
        assert decision.reason == ReasonCode.INVALID_REQUEST
        assert not (case_dir / "dispatch-tickets").exists()
        assert not (case_dir.parent / "escape").exists()


def test_runtime_allowlist_denies_unknown_runtime(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "unknown runtime")
    gate = _gate(
        tmp_path,
        now=1_000,
        tier_policy_path=_tier_policy_v2(tmp_path, runtimes=["codex", "cursor"]),
    )

    decision = gate.check(
        DispatchRequest(
            runtime="orca",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.UNKNOWN_RUNTIME
    assert "runtime=orca" in decision.message
    assert not (tmp_path / "dispatch-tickets").exists()


def test_runtime_allowlist_allows_known_runtime(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "known runtime")
    gate = _gate(
        tmp_path,
        now=1_000,
        tier_policy_path=_tier_policy_v2(tmp_path, runtimes=["codex", "cursor"]),
    )

    decision = gate.check(
        DispatchRequest(
            runtime="cursor",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK


def test_runtime_allowlist_missing_key_keeps_existing_behavior(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "runtime key omitted")
    gate = _gate(tmp_path, now=1_000, tier_policy_path=_tier_policy_v2(tmp_path))

    decision = gate.check(
        DispatchRequest(
            runtime="orca",
            model="gpt-5.6-luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK


def test_issue_dispatch_ticket_confines_runtime_path_escape(
    tmp_path: Path,
) -> None:
    contract = _dispatch_contract(tmp_path, runtime="codex")
    gate = _gate(tmp_path, now=1_700_000_000)

    gate._issue_dispatch_ticket(
        DispatchRequest(
            runtime="../escape",
            contract_path=contract,
            est_input_chars=25_000,
            n_agents=1,
            purpose="u5 ticket confinement regression",
        ),
        GateDecision(
            allow=True,
            reason=ReasonCode.OK,
            contract_sha="b" * 64,
            cost_proxy=25_000,
        ),
    )

    assert list((tmp_path / "dispatch-tickets").glob("*.json")) == []
    assert not (tmp_path / "escape-bbbbbbbbbbbb.json").exists()


def test_issue_dispatch_ticket_uses_tmp_then_os_replace(
    tmp_path: Path,
    monkeypatch,
) -> None:
    contract = _dispatch_contract(tmp_path, runtime="codex")
    gate = _gate(tmp_path, now=1_700_000_000)
    contract_sha = _sha256(contract)
    ticket = tmp_path / "dispatch-tickets" / f"codex-{contract_sha[:12]}.json"
    replace_calls: list[tuple[Path, Path]] = []
    real_replace = dispatch_gate.os.replace

    def tracking_replace(
        src: str | os.PathLike[str],
        dst: str | os.PathLike[str],
    ) -> None:
        src_path = Path(src)
        dst_path = Path(dst)
        replace_calls.append((src_path, dst_path))
        assert src_path.name.startswith(f".{ticket.name}.")
        assert src_path.name.endswith(".tmp")
        assert src_path.exists()
        assert not dst_path.exists()
        real_replace(src, dst)

    monkeypatch.setattr(dispatch_gate.os, "replace", tracking_replace)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=25_000,
            n_agents=1,
            purpose="u5 atomic ticket regression",
        )
    )

    assert decision.allow is True
    assert len(replace_calls) == 1
    tmp_ticket, final_ticket = replace_calls[0]
    assert final_ticket == ticket
    assert ticket.exists()
    assert not tmp_ticket.exists()
    assert json.loads(ticket.read_text(encoding="utf-8"))["count"] == 1


def test_issue_dispatch_ticket_allow_guard_skips_deny_decision(
    tmp_path: Path,
) -> None:
    contract = _dispatch_contract(tmp_path, runtime="codex")
    gate = _gate(tmp_path, now=1_700_000_000)

    gate._issue_dispatch_ticket(
        DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=500_001,
            n_agents=1,
            purpose="u5 allow guard regression",
        ),
        GateDecision(
            allow=False,
            reason=ReasonCode.BUDGET_EXCEEDED,
            contract_sha="c" * 64,
            cost_proxy=500_001,
        ),
    )

    assert not (tmp_path / "dispatch-tickets").exists()


def test_r2_denies_multi_agent_high_cost_runtime(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "multi fable contract")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="fable",
            contract_path=contract,
            est_input_chars=120_000,
            n_agents=2,
            purpose="fanout",
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.ROUTING_VIOLATION


def test_r3_allows_same_contract_twice_with_hash_attempt_lineage(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "same contract")
    now = _MutableClock(1_000)
    gate = _gate(tmp_path, clock=now)

    first = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )
    second = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert first.allow is True
    assert second.allow is True
    assert second.reason == ReasonCode.OK
    entries = _ledger_entries(tmp_path)
    assert [entry["attempt"] for entry in entries] == [1, 2]
    assert {entry["contract_sha"] for entry in entries} == {_sha256(contract)}


def test_r3_check_does_not_change_subsequent_dispatch_outcome(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "repeatable later")
    now = _MutableClock(1_000)
    gate = _gate(tmp_path, clock=now)

    first = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )
    now.value += 1_801
    second = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert first.allow is True
    assert second.allow is True
    assert second.reason == ReasonCode.OK


def test_r4_registers_verified_job_id(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "verified job")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job("job-123", lambda job_id: job_id == "job-123")

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert _ledger_entries(tmp_path)[-1]["job_id"] == "job-123"
    assert _ledger_entries(tmp_path)[-1]["completion_channel"] == "sentinel-log"
    assert _ledger_entries(tmp_path)[-1]["attempt"] == 2


def test_register_records_tracker_card_and_reason_columns(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "verified job with tracker card")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job(
        "job-card",
        lambda job_id: job_id == "job-card",
        card="tk-card1",
        card_reason="",
    )

    assert decision.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["card"] == "tk-card1"
    assert entry["card_reason"] == ""


def test_register_records_explicit_no_card_reason(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "verified job without tracker card")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job(
        "job-no-card",
        lambda job_id: job_id == "job-no-card",
        card="",
        card_reason="tracker unavailable",
    )

    assert decision.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["card"] == ""
    assert entry["card_reason"] == "tracker unavailable"


def test_register_job_with_contract_sha_refuses_when_ticket_consumed(
    tmp_path: Path,
) -> None:
    """The ticket for this contract was already consumed by the first,
    sha-less register_job call; its unlink only runs when a contract sha was
    given (dispatch_gate.py), so the ticket file itself stays on disk. A
    second call naming that ticket's contract sha must refuse, not crash:
    the contract-sha-and-ticket branch of _registration_candidate built
    `matching_pending` with no emptiness guard, unlike its two sibling
    branches, and indexing it raised IndexError.
    """

    contract = _contract(tmp_path, "second registration with ticket consumed")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    first = gate.register_job("job-first", lambda job_id: job_id == "job-first")
    assert first.allow is True

    second = gate.register_job(
        "job-second",
        lambda job_id: job_id == "job-second",
        contract_sha=_sha256(contract),
    )

    assert second.allow is False
    assert second.reason == ReasonCode.NO_MATCHING_TICKET


def test_register_job_round_trips_worker_pid_and_pane_through_the_ledger(
    tmp_path: Path,
) -> None:
    """worker-wait maps a dispatch id to a pid and a pane through this ledger row."""

    contract = _contract(tmp_path, "worker pid and pane")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job(
        "job-456",
        lambda job_id: job_id == "job-456",
        worker_pid="4242",
        pane="term_abc123",
    )

    assert decision.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["worker_pid"] == "4242"
    assert entry["pane"] == "term_abc123"


def test_register_job_omits_worker_pid_and_pane_keys_when_not_given(
    tmp_path: Path,
) -> None:
    """A stray `"worker_pid": null` would read as a recorded pid to worker-wait
    (and therefore DEAD-eligible) rather than the UNKNOWN a real absence is."""

    contract = _contract(tmp_path, "no pid no pane")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job("job-789", lambda job_id: job_id == "job-789")

    assert decision.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert "worker_pid" not in entry
    assert "pane" not in entry


def test_register_job_treats_an_empty_or_whitespace_worker_pid_as_absent(
    tmp_path: Path,
) -> None:
    """A shell caller expanding an unset variable can pass `--worker-pid ""`;
    that must not write a `worker_pid` key, or worker-wait would read a live
    worker as DEAD (empty pid recorded, `ps -p` on it never confirms alive)."""

    contract = _contract(tmp_path, "empty pid and pane")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job(
        "job-empty",
        lambda job_id: job_id == "job-empty",
        worker_pid="   ",
        pane="",
    )

    assert decision.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert "worker_pid" not in entry
    assert "pane" not in entry
    # Failability: a guard that only checked `is not None` would let this
    # whitespace-only pid through.
    assert entry.get("worker_pid") != "   "


def test_cli_register_accepts_worker_pid_and_pane_flags(
    tmp_path: Path,
    monkeypatch,
) -> None:
    contract = _contract(tmp_path, "cli worker pid and pane")
    ledger = tmp_path / "ledger.jsonl"
    # Patch Path.home() itself, not $HOME: the default ticket_dir the CLI falls
    # back to (no --ticket-dir flag exists) is Path.home()/".mogui"/..., and
    # $HOME alone does not redirect Path.home() on every platform — a stray
    # ticket left in the real shared home directory would leak into whichever
    # test runs next.
    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "sentinel-log",
            ]
        )
        == 0
    )

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-cli",
                "--probe-cmd",
                "printf job-cli",
                "--worker-pid",
                "4242",
                "--pane",
                "term_abc123",
                "--card",
                "tk-cli1",
            ]
        )
        == 0
    )
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["worker_pid"] == "4242"
    assert entry["pane"] == "term_abc123"
    assert entry["card"] == "tk-cli1"
    assert entry["card_reason"] == ""


def test_cli_register_accepts_card_reason_without_card(tmp_path: Path, monkeypatch) -> None:
    contract = _contract(tmp_path, "cli card reason")
    ledger = tmp_path / "ledger.jsonl"
    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")

    assert script["main"](
        [
            "--ledger",
            str(ledger),
            "check",
            "--runtime",
            "codex",
            "--model",
            "gpt-5.6-luna",
            "--contract",
            str(contract),
            "--agents",
            "1",
            "--est-chars",
            "1000",
            "--completion-channel",
            "sentinel-log",
        ]
    ) == 0
    assert script["main"](
        [
            "--ledger",
            str(ledger),
            "register",
            "--job-id",
            "job-card-reason",
            "--probe-cmd",
            "printf job-card-reason",
            "--card-reason",
            "tracker unavailable",
        ]
    ) == 0
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["card"] == ""
    assert entry["card_reason"] == "tracker unavailable"


def test_cli_register_rejects_card_and_reason_together(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    assert script["main"](
        [
            "--ledger",
            str(tmp_path / "ledger.jsonl"),
            "register",
            "--job-id",
            "job-both-card-values",
            "--probe-cmd",
            "printf job-both-card-values",
            "--card",
            "tk-card1",
            "--card-reason",
            "tracker unavailable",
        ]
    ) == 2


def test_cli_register_rejects_empty_card_and_reason_together(
    tmp_path: Path, monkeypatch
) -> None:
    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    assert script["main"](
        [
            "--ledger",
            str(tmp_path / "ledger.jsonl"),
            "register",
            "--job-id",
            "job-empty-card-values",
            "--probe-cmd",
            "printf job-empty-card-values",
            "--card",
            "",
            "--card-reason",
            "",
        ]
    ) == 2


def test_cli_register_with_verified_orchestration_task_records_task(
    tmp_path: Path,
    monkeypatch,
) -> None:
    contract = _contract(tmp_path, "orchestration registration")
    ledger = tmp_path / "ledger.jsonl"
    home = tmp_path / "home"
    monkeypatch.setenv("HOME", str(home))
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "orchestration",
            ]
        )
        == 0
    )

    def successful_probe(command, **kwargs):
        if isinstance(command, list):
            return subprocess.CompletedProcess(
                command,
                0,
                stdout='{"ok": true, "result": {"dispatch": {"id": "d1"}}}',
                stderr="",
            )
        return subprocess.CompletedProcess(
            command,
            0,
            stdout="job-orch",
            stderr="",
        )

    monkeypatch.setattr(subprocess, "run", successful_probe)

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-orch",
                "--probe-cmd",
                "printf job-orch",
                "--orchestration-task",
                "task-orch-123",
            ]
        )
        == 0
    )
    assert _ledger_entries(tmp_path)[-1]["orchestration_task"] == "task-orch-123"


def test_cli_register_requires_orchestration_task(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    contract = _contract(tmp_path, "orchestration task required")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "ledger.jsonl"
    monkeypatch.setenv("HOME", str(tmp_path / "home"))

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "orchestration",
            ]
        )
        == 0
    )
    capsys.readouterr()

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-without-task",
                "--probe-cmd",
                "printf job-without-task",
            ]
        )
        == 2
    )
    output = capsys.readouterr()
    assert '"reason":"ORCHESTRATION_UNVERIFIED"' in output.out
    assert "ORCHESTRATION_UNVERIFIED" in output.err
    ledger_entry = _ledger_entries(tmp_path)[-1]
    assert ledger_entry["reason"] == "ORCHESTRATION_UNVERIFIED"
    assert ledger_entry["probe_failure"] == "task_omitted"


def test_cli_register_emits_finding_event_for_unverified_orchestration_denial(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    """_deny_unverified_orchestration returns before gate.register_job ever
    runs, so the dispatch_registered event previously only emitted on that
    later path never fired for this denial. It must fire here too, with
    outcome "finding"."""
    contract = _contract(tmp_path, "orchestration denial emits a finding")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "ledger.jsonl"
    monkeypatch.setenv("HOME", str(tmp_path / "home"))

    emitted: list[dict] = []

    def fake_mogui_emit(level, event, outcome, **fields):
        emitted.append({"level": level, "event": event, "outcome": outcome, **fields})
        return {}

    script["main"].__globals__["mogui_emit"] = fake_mogui_emit

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "orchestration",
            ]
        )
        == 0
    )
    capsys.readouterr()

    rc = script["main"](
        [
            "--ledger",
            str(ledger),
            "register",
            "--job-id",
            "job-orch-denied",
            "--probe-cmd",
            "printf job-orch-denied",
        ]
    )
    assert rc == 2

    findings = [e for e in emitted if e["event"] == "dispatch_registered"]
    assert len(findings) == 1
    assert findings[0]["outcome"] == "finding"
    assert findings[0]["dispatch_id"] == "job-orch-denied"
    assert findings[0]["reason"] == "ORCHESTRATION_UNVERIFIED"
    # Failability: a version that only emitted dispatch_registered after a
    # successful gate.register_job call would leave `emitted` empty here,
    # since this denial path returns long before that call.


@skip_windows_exec_surface
def test_cli_register_allows_sentinel_log_without_orchestration_task(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    contract = _contract(tmp_path, "sentinel log registration")
    ledger = tmp_path / "ledger.jsonl"
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("ORCA_CLI_COMMAND", str(tmp_path / "missing-orca"))

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "sentinel-log",
            ]
        )
        == 0
    )
    capsys.readouterr()

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-sentinel",
                "--probe-cmd",
                "printf job-sentinel",
            ]
        )
        == 0
    )
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["job_id"] == "job-sentinel"
    assert entry["completion_channel"] == "sentinel-log"
    assert "orchestration_task" not in entry


@skip_windows_exec_surface
def test_cli_register_rechecks_expected_completion_channel_under_register_lock(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    contract = _contract(tmp_path, "stale sentinel channel decision")
    ledger = tmp_path / "ledger.jsonl"
    home = tmp_path / "home"
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("ORCA_CLI_COMMAND", str(tmp_path / "missing-orca"))

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "orchestration",
            ]
        )
        == 0
    )
    capsys.readouterr()

    contract_sha = _sha256(contract)
    ticket = home / ".mogui" / "dispatch-tickets" / f"codex-{contract_sha[:12]}.json"
    assert ticket.exists()

    def stale_channel(self, contract_sha=None, runtime=None):
        return "sentinel-log"

    monkeypatch.setattr(
        script["DispatchGate"],
        "completion_channel_for_registration",
        stale_channel,
    )

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-channel-race",
                "--probe-cmd",
                "printf job-channel-race",
            ]
        )
        == 2
    )
    output = capsys.readouterr()
    assert '"reason":"INVALID_REQUEST"' in output.out
    assert "expected_completion_channel=sentinel-log" in output.err
    assert "actual_completion_channel=orchestration" in output.err
    entries = _ledger_entries(tmp_path)
    assert len(entries) == 1
    assert not any(
        entry.get("job_id") == "job-channel-race"
        and entry.get("decision") == "ALLOW"
        for entry in entries
    )
    assert ticket.exists()


@skip_windows_exec_surface
def test_cli_register_sentinel_log_denies_failing_probe(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    contract = _contract(tmp_path, "sentinel log failing probe")
    ledger = tmp_path / "ledger.jsonl"
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("ORCA_CLI_COMMAND", str(tmp_path / "missing-orca"))

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "sentinel-log",
            ]
        )
        == 0
    )
    capsys.readouterr()

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-sentinel-missing",
                "--probe-cmd",
                "printf different-job",
            ]
        )
        == 2
    )
    output = capsys.readouterr()
    assert '"reason":"UNVERIFIED_JOB"' in output.out
    assert "UNVERIFIED_JOB" in output.err
    assert all(
        entry.get("job_id") != "job-sentinel-missing"
        for entry in _ledger_entries(tmp_path)
    )


@skip_windows_exec_surface
def test_cli_register_without_matching_ticket_keeps_no_matching_ticket_denial(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    ledger = tmp_path / "ledger.jsonl"
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    orca = tmp_path / "orca"
    orca.write_text(
        '#!/bin/sh\nprintf \'%s\\n\' \'{"ok":true,"result":{"dispatch":{"id":"d1"}}}\'\n',
        encoding="utf-8",
    )
    orca.chmod(0o755)
    monkeypatch.setenv("ORCA_CLI_COMMAND", str(orca))

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-missing-ticket",
                "--probe-cmd",
                "printf job-missing-ticket",
                "--orchestration-task",
                "task-missing-ticket",
            ]
        )
        == 2
    )
    output = capsys.readouterr()
    assert '"reason":"NO_MATCHING_TICKET"' in output.out
    assert "NO_MATCHING_TICKET: candidate_contract_shas=<none>" in output.err


def test_cli_register_denies_unverified_orchestration_task_with_ledger_entry(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    contract = _contract(tmp_path, "failed orchestration registration")
    ledger = tmp_path / "ledger.jsonl"
    home = tmp_path / "home"
    monkeypatch.setenv("HOME", str(home))
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "orchestration",
            ]
        )
        == 0
    )
    capsys.readouterr()

    def null_dispatch_probe(command, **kwargs):
        return subprocess.CompletedProcess(
            command,
            0,
            stdout='{"ok": true, "result": {"dispatch": null}}',
            stderr="",
        )

    monkeypatch.setattr(subprocess, "run", null_dispatch_probe)

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "register",
                "--job-id",
                "job-orch-failed",
                "--probe-cmd",
                "printf job-orch-failed",
                "--orchestration-task",
                "task-orch-failed",
            ]
        )
        == 2
    )
    output = capsys.readouterr()
    assert '"reason":"ORCHESTRATION_UNVERIFIED"' in output.out
    assert "ORCHESTRATION_UNVERIFIED" in output.err
    assert any(
        entry.get("job_id") == "job-orch-failed"
        and entry.get("reason") == "ORCHESTRATION_UNVERIFIED"
        and entry.get("probe_failure") == "task_not_found"
        for entry in _ledger_entries(tmp_path)
    )


def test_cli_orchestration_probe_requires_success_ok_true_and_dispatch(
    monkeypatch,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    results = iter(
        (
            type("Result", (), {"returncode": 1, "stdout": '{"ok": true}'})(),
            type("Result", (), {"returncode": 0, "stdout": '{"ok": false}'})(),
            type(
                "Result",
                (),
                {
                    "returncode": 0,
                    "stdout": '{"ok": true, "result": {"dispatch": null}}',
                },
            )(),
            type(
                "Result",
                (),
                {
                    "returncode": 0,
                    "stdout": '{"ok": true, "result": {"dispatch": {"id": "d1"}}}',
                },
            )(),
        )
    )
    monkeypatch.setattr(subprocess, "run", lambda *args, **kwargs: next(results))

    probe_failure = script["ProbeFailure"]
    assert (
        script["_probe_orchestration_task"]("task-nonzero")
        == probe_failure.TASK_NOT_FOUND
    )
    assert (
        script["_probe_orchestration_task"]("task-not-ok")
        == probe_failure.TASK_NOT_FOUND
    )
    assert (
        script["_probe_orchestration_task"]("task-null-dispatch")
        == probe_failure.TASK_NOT_FOUND
    )
    assert script["_probe_orchestration_task"]("task-with-dispatch") is None


def test_cli_orchestration_probe_uses_resolved_command_and_timeout(monkeypatch) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    calls = []

    def successful_probe(command, **kwargs):
        calls.append((command, kwargs))
        return type(
            "Result",
            (),
            {
                "returncode": 0,
                "stdout": '{"ok": true, "result": {"dispatch": {"id": "d1"}}}',
            },
        )()

    monkeypatch.setenv("ORCA_CLI_COMMAND", "orca-custom")
    monkeypatch.setattr(subprocess, "run", successful_probe)

    assert script["_probe_orchestration_task"]("task-timeout") is None
    assert calls[0][0][0] == "orca-custom"
    assert calls[0][1]["timeout"] == script["ORCHESTRATION_PROBE_TIMEOUT_SECONDS"]


def test_cli_orchestration_probe_treats_timeout_as_unverified(monkeypatch) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")

    def timed_out_probe(command, **kwargs):
        raise subprocess.TimeoutExpired(command, kwargs["timeout"])

    monkeypatch.setattr(subprocess, "run", timed_out_probe)

    assert (
        script["_probe_orchestration_task"]("task-timeout")
        == script["ProbeFailure"].PROBE_TIMEOUT
    )


def test_cli_register_records_distinct_orchestration_probe_failures(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    cases = (
        (
            "orca_missing",
            lambda command, **kwargs: (_ for _ in ()).throw(
                FileNotFoundError(command[0])
            ),
        ),
        (
            "probe_timeout",
            lambda command, **kwargs: (_ for _ in ()).throw(
                subprocess.TimeoutExpired(command, kwargs["timeout"])
            ),
        ),
        (
            "probe_unparseable",
            lambda command, **kwargs: subprocess.CompletedProcess(
                command, 0, stdout="not-json", stderr=""
            ),
        ),
        (
            "task_not_found",
            lambda command, **kwargs: subprocess.CompletedProcess(
                command, 1, stdout="", stderr="task not found"
            ),
        ),
    )

    for failure_reason, probe in cases:
        ledger = tmp_path / f"{failure_reason}.jsonl"
        monkeypatch.setattr(subprocess, "run", probe)
        assert (
            script["main"](
                [
                    "--ledger",
                    str(ledger),
                    "register",
                    "--job-id",
                    f"job-{failure_reason}",
                    "--probe-cmd",
                    f"printf job-{failure_reason}",
                    "--orchestration-task",
                    f"task-{failure_reason}",
                ]
            )
            == 2
        )
        capsys.readouterr()
        entry = json.loads(ledger.read_text(encoding="utf-8"))
        assert entry["reason"] == "ORCHESTRATION_UNVERIFIED"
        assert entry["probe_failure"] == failure_reason


def test_cli_check_missing_contract_without_estimate_returns_gate_denial(
    tmp_path: Path, capsys
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    missing_contract = tmp_path / "missing-contract.md"
    ledger = tmp_path / "ledger.jsonl"

    assert (
        script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(missing_contract),
                "--agents",
                "1",
                "--completion-channel",
                "orchestration",
            ]
        )
        == 2
    )
    output = capsys.readouterr()
    assert '"reason":"CONTRACT_UNREADABLE"' in output.out
    assert "Traceback" not in output.err
    assert json.loads(ledger.read_text(encoding="utf-8"))["est_chars"] is None


def test_cli_ledger_after_subcommand_is_rejected_and_writes_nothing(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    """--ledger is declared only on the top-level parser, never on a
    subparser (scripts/dispatch-gate). Giving it after the subcommand must
    keep exiting 2 on argparse's own unrecognized-arguments refusal and
    write no file in the cwd; a future change that moves --ledger onto the
    subparsers, or that switches to parse_known_args, would instead accept
    it and write a cwd-relative ledger that worker-wait never reads.
    """

    contract = _contract(tmp_path, "ledger after subcommand")
    ledger = tmp_path / "ledger.jsonl"
    cwd = tmp_path / "cwd"
    cwd.mkdir()
    monkeypatch.chdir(cwd)
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")

    with pytest.raises(SystemExit) as excinfo:
        script["main"](
            [
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "sentinel-log",
                "--ledger",
                str(ledger),
            ]
        )

    assert excinfo.value.code == 2
    assert "unrecognized arguments" in capsys.readouterr().err
    assert list(cwd.iterdir()) == []


def test_register_consumes_matching_pending_dispatch_by_contract_sha(
    tmp_path: Path,
) -> None:
    first_contract = _contract(tmp_path, "first parallel dispatch")
    second_contract = _contract(tmp_path, "second parallel dispatch")
    gate = _gate(tmp_path, now=1_000)
    gate.check(
        DispatchRequest("codex", first_contract, est_input_chars=10_000, n_agents=1)
    )
    gate.check(
        DispatchRequest("codex", second_contract, est_input_chars=10_000, n_agents=1)
    )

    first_sha = _sha256(first_contract)
    decision = gate.register_job(
        "job-first",
        lambda job_id: job_id == "job-first",
        contract_sha=first_sha[:12],
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert _ledger_entries(tmp_path)[-1]["contract_sha"] == first_sha


def test_register_with_expected_completion_channel_matches(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "expected sentinel channel")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job(
        "job-expected-channel",
        lambda job_id: job_id == "job-expected-channel",
        expected_completion_channel="sentinel-log",
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["job_id"] == "job-expected-channel"
    assert entry["completion_channel"] == "sentinel-log"


def test_register_expected_completion_channel_mismatch_denies_before_write(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "expected channel mismatch")
    gate = _gate(tmp_path, now=1_000)
    gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
            model="gpt-5.6-luna",
        )
    )
    ticket = tmp_path / "dispatch-tickets" / f"codex-{_sha256(contract)[:12]}.json"
    assert ticket.exists()

    decision = gate.register_job(
        "job-channel-mismatch",
        lambda job_id: job_id == "job-channel-mismatch",
        expected_completion_channel="sentinel-log",
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.INVALID_REQUEST
    assert "expected_completion_channel=sentinel-log" in decision.message
    assert "actual_completion_channel=orchestration" in decision.message
    entries = _ledger_entries(tmp_path)
    assert len(entries) == 1
    assert all(entry.get("job_id") != "job-channel-mismatch" for entry in entries)
    assert ticket.exists()


def test_register_without_expected_completion_channel_keeps_current_behavior(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "omitted expected channel")
    gate = _gate(tmp_path, now=1_000)
    gate.check(
        _DispatchRequest(
            runtime="codex",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
            completion_channel="orchestration",
            model="gpt-5.6-luna",
        )
    )

    decision = gate.register_job(
        "job-no-expected-channel",
        lambda job_id: job_id == "job-no-expected-channel",
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["job_id"] == "job-no-expected-channel"
    assert entry["completion_channel"] == "orchestration"


def test_register_denies_ambiguous_pending_dispatch_without_contract_sha(
    tmp_path: Path,
) -> None:
    first_contract = _contract(tmp_path, "first ambiguous dispatch")
    second_contract = _contract(tmp_path, "second ambiguous dispatch")
    gate = _gate(tmp_path, now=1_000)
    gate.check(
        DispatchRequest("codex", first_contract, est_input_chars=10_000, n_agents=1)
    )
    gate.check(
        DispatchRequest("codex", second_contract, est_input_chars=10_000, n_agents=1)
    )

    decision = gate.register_job("job-ambiguous", lambda job_id: job_id)

    assert decision.allow is False
    assert decision.reason == ReasonCode.AMBIGUOUS_TICKET
    assert _sha256(first_contract) in decision.message
    assert _sha256(second_contract) in decision.message
    assert all("job_id" not in entry for entry in _ledger_entries(tmp_path))


def test_register_ignores_expired_tickets_but_preserves_them_within_grace_window(
    tmp_path: Path,
) -> None:
    first_contract = _contract(tmp_path, "expired dispatch")
    second_contract = _contract(tmp_path, "fresh dispatch")
    now = _MutableClock(1_000)
    gate = _gate(tmp_path, clock=now)
    gate.check(
        DispatchRequest("codex", first_contract, est_input_chars=10_000, n_agents=1)
    )
    now.value += 601
    gate.check(
        DispatchRequest("codex", second_contract, est_input_chars=10_000, n_agents=1)
    )

    decision = gate.register_job("job-fresh", lambda job_id: job_id == "job-fresh")

    assert decision.allow is True
    assert decision.contract_sha == _sha256(second_contract)
    assert (
        tmp_path / "dispatch-tickets" / f"codex-{_sha256(first_contract)[:12]}.json"
    ).exists()
    assert _ledger_entries(tmp_path)[-1]["contract_sha"] == _sha256(second_contract)


def test_register_without_contract_sha_requires_one_valid_ticket(
    tmp_path: Path,
) -> None:
    first_contract = _contract(tmp_path, "first valid ticket")
    second_contract = _contract(tmp_path, "second valid ticket")
    gate = _gate(tmp_path, now=1_000)
    gate.check(
        DispatchRequest("codex", first_contract, est_input_chars=10_000, n_agents=1)
    )
    gate.check(
        DispatchRequest("cursor", second_contract, est_input_chars=10_000, n_agents=1)
    )

    decision = gate.register_job("job-ambiguous", lambda job_id: job_id)

    assert decision.allow is False
    assert decision.reason == ReasonCode.AMBIGUOUS_TICKET
    assert decision.message == (
        "candidate_contract_shas="
        + ",".join(sorted([_sha256(first_contract), _sha256(second_contract)]))
    )


def test_register_with_contract_sha_allows_expired_ticket_and_consumes_it(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "expired ticket can still register")
    now = _MutableClock(1_000)
    gate = _gate(tmp_path, clock=now)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))
    contract_sha = _sha256(contract)
    ticket = tmp_path / "dispatch-tickets" / f"codex-{contract_sha[:12]}.json"
    now.value += 601

    decision = gate.register_job(
        "job-expired-ticket",
        lambda job_id: job_id == "job-expired-ticket",
        contract_sha=contract_sha,
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert decision.contract_sha == contract_sha
    assert not ticket.exists()
    assert _ledger_entries(tmp_path)[-1]["job_id"] == "job-expired-ticket"


def test_register_with_contract_sha_allows_ledger_fallback_when_ticket_absent(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "ticket absent uses ledger fallback")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))
    contract_sha = _sha256(contract)
    ticket = tmp_path / "dispatch-tickets" / f"codex-{contract_sha[:12]}.json"
    ticket.unlink()

    decision = gate.register_job(
        "job-ledger-fallback",
        lambda job_id: job_id == "job-ledger-fallback",
        contract_sha=contract_sha[:12],
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert decision.contract_sha == contract_sha
    assert "ticket_absent" in decision.message
    assert _ledger_entries(tmp_path)[-1]["job_id"] == "job-ledger-fallback"


def test_register_with_contract_sha_denies_when_ticket_and_ledger_are_absent(
    tmp_path: Path,
) -> None:
    gate = _gate(tmp_path, now=1_000)

    decision = gate.register_job(
        "job-no-evidence",
        lambda job_id: job_id == "job-no-evidence",
        contract_sha="a" * 12,
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.NO_MATCHING_TICKET
    assert decision.message == "candidate_contract_shas=<none>"


def test_register_runtime_filter_limits_ticket_candidates(tmp_path: Path) -> None:
    codex_contract = _contract(tmp_path, "codex ticket")
    cursor_contract = _contract(tmp_path, "cursor ticket")
    gate = _gate(tmp_path, now=1_000)
    gate.check(
        DispatchRequest("codex", codex_contract, est_input_chars=10_000, n_agents=1)
    )
    gate.check(
        DispatchRequest("cursor", cursor_contract, est_input_chars=10_000, n_agents=1)
    )

    decision = gate.register_job(
        "job-cursor",
        lambda job_id: job_id == "job-cursor",
        runtime="cursor",
    )

    assert decision.allow is True
    assert decision.contract_sha == _sha256(cursor_contract)


def test_repeated_check_writes_next_attempt_and_dispatch_ticket(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "refresh duplicate ticket")
    now = _MutableClock(1_000)
    gate = _gate(tmp_path, clock=now)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))
    now.value += 701

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    ticket = tmp_path / "dispatch-tickets" / f"codex-{_sha256(contract)[:12]}.json"
    payload = json.loads(ticket.read_text(encoding="utf-8"))
    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert _ledger_entries(tmp_path)[-1]["attempt"] == 2
    assert payload["issued_ts"] == 1_701
    assert payload["count"] == 1


def test_concurrent_repeated_checks_receive_distinct_attempts(
    tmp_path: Path,
    monkeypatch,
) -> None:
    contract = _contract(tmp_path, "concurrent same contract")
    gate = _gate(tmp_path, now=1_000)
    first_in_append = threading.Event()
    release_first = threading.Event()
    append_calls = 0
    real_append_entry = gate._append_entry

    def delayed_first_append(entry):
        nonlocal append_calls
        append_calls += 1
        if append_calls == 1:
            first_in_append.set()
            assert release_first.wait(timeout=2)
        real_append_entry(entry)

    monkeypatch.setattr(gate, "_append_entry", delayed_first_append)
    decisions: list[GateDecision] = []

    def check_contract() -> None:
        decisions.append(
            gate.check(
                DispatchRequest(
                    "codex",
                    contract,
                    est_input_chars=10_000,
                    n_agents=1,
                )
            )
        )

    first_thread = threading.Thread(target=check_contract)
    first_thread.start()
    assert first_in_append.wait(timeout=2)
    second_thread = threading.Thread(target=check_contract)
    second_thread.start()
    release_first.set()
    first_thread.join(timeout=2)
    second_thread.join(timeout=2)

    assert not first_thread.is_alive()
    assert not second_thread.is_alive()
    assert len(decisions) == 2
    assert all(decision.reason == ReasonCode.OK for decision in decisions)
    assert sorted(entry["attempt"] for entry in _ledger_entries(tmp_path)) == [1, 2]


def test_register_uses_ledger_and_ticket_flocks(
    tmp_path: Path,
    monkeypatch,
) -> None:
    contract = _contract(tmp_path, "locked registration")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))
    calls: list[int] = []

    class FakeFcntl:
        LOCK_EX = 1
        LOCK_UN = 2

        @staticmethod
        def flock(fd: int, operation: int) -> None:
            calls.append(operation)

    monkeypatch.setattr(dispatch_gate, "fcntl", FakeFcntl)

    decision = gate.register_job("job-locked", lambda job_id: job_id == "job-locked")

    assert decision.allow is True
    assert calls == [
        FakeFcntl.LOCK_EX,
        FakeFcntl.LOCK_EX,
        FakeFcntl.LOCK_UN,
        FakeFcntl.LOCK_UN,
    ]


def test_register_denies_contract_sha_without_matching_pending_dispatch(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "pending dispatch")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job(
        "job-mismatch",
        lambda job_id: job_id == "job-mismatch",
        contract_sha="f" * 12,
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.NO_MATCHING_TICKET
    assert decision.message == "candidate_contract_shas=" + _sha256(contract)
    assert all("job_id" not in entry for entry in _ledger_entries(tmp_path))


def test_contract_lint_warns_for_mcp_without_trust_handling(
    tmp_path: Path,
) -> None:
    contract = _contract(tmp_path, "Use the MCP tool mcp__review for this contract.")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK
    assert ReasonCode.MCP_TRUST_UNHANDLED in decision.warnings
    assert _ledger_entries(tmp_path)[-1]["warnings"] == [
        "MCP_TRUST_UNHANDLED",
        "CONTRACT_FRONT_MATTER_MISSING",
    ]


def test_contract_lint_accepts_mcp_with_trust_handling(
    tmp_path: Path,
) -> None:
    contract = _contract(
        tmp_path,
        "Use MCP after the trust dialog is handled by the worker.",
    )
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.MCP_TRUST_UNHANDLED not in decision.warnings


def test_contract_lint_accepts_mcp_with_korean_trust_handling(
    tmp_path: Path,
) -> None:
    contract = _contract(
        tmp_path,
        "MCP 도구를 쓴다. 신뢰 다이얼로그는 워커가 처리한다.",
    )
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.MCP_TRUST_UNHANDLED not in decision.warnings


def test_contract_lint_warns_for_path_outside_known_roots(
    tmp_path: Path,
) -> None:
    known_roots = tmp_path / "known-roots.json"
    known_roots.write_text(
        json.dumps(["/Users/dev/workspace/example-product"]),
        encoding="utf-8",
    )
    contract = _contract(
        tmp_path,
        "Inspect /Users/dev/projects/mogui-ADE-orchestrator/src.",
    )
    gate = _gate(tmp_path, now=1_000, known_roots_path=known_roots)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.PATH_OUTSIDE_KNOWN_ROOTS in decision.warnings


@skip_windows_exec_surface
def test_contract_lint_accepts_paths_inside_known_roots(
    tmp_path: Path,
) -> None:
    known_roots = tmp_path / "known-roots.json"
    known_roots.write_text(
        json.dumps(["/Users/dev/workspace/example-product"]),
        encoding="utf-8",
    )
    contract = _contract(
        tmp_path,
        "Inspect /Users/dev/workspace/example-product/example-ops.",
    )
    gate = _gate(tmp_path, now=1_000, known_roots_path=known_roots)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.PATH_OUTSIDE_KNOWN_ROOTS not in decision.warnings


def test_contract_lint_skips_path_check_without_known_roots(
    tmp_path: Path,
) -> None:
    contract = _contract(
        tmp_path,
        "Inspect /Users/dev/projects/mogui-ADE-orchestrator/src.",
    )
    gate = _gate(tmp_path, now=1_000, known_roots_path=tmp_path / "missing.json")

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.PATH_OUTSIDE_KNOWN_ROOTS not in decision.warnings


def test_contract_lint_warns_for_worktree_as_repo_root(
    tmp_path: Path,
) -> None:
    contract = _contract(
        tmp_path,
        "repo_root=/Users/dev/workspace/example-product/.orca/worktrees/unit-a",
    )
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.WORKTREE_AS_REPO_ROOT in decision.warnings


def test_contract_lint_accepts_worktree_path_without_repo_root_context(
    tmp_path: Path,
) -> None:
    contract = _contract(
        tmp_path,
        "workspace=/Users/dev/workspace/example-product/.orca/worktrees/unit-a",
    )
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert ReasonCode.WORKTREE_AS_REPO_ROOT not in decision.warnings


def test_r4_denies_unverified_job_id(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "unverified job")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job("ghost-job", lambda job_id: False)

    assert decision.allow is False
    assert decision.reason == ReasonCode.UNVERIFIED_JOB
    assert all("job_id" not in entry for entry in _ledger_entries(tmp_path))


@skip_windows_exec_surface
def test_cli_check_register_and_watch_commands(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "cli contract")
    ledger = tmp_path / "cli-ledger.jsonl"
    home = tmp_path / "cli-home"
    env = os.environ.copy()
    env["HOME"] = str(home)
    orca = tmp_path / "orca"
    orca.write_text(
        '#!/bin/sh\nprintf \'%s\\n\' \'{"ok":true,"result":{"dispatch":{"id":"d1"}}}\'\n',
        encoding="utf-8",
    )
    orca.chmod(0o755)
    env["ORCA_CLI_COMMAND"] = str(orca)

    check_result = subprocess.run(
        [
            str(_script()),
            "--ledger",
            str(ledger),
            "check",
            "--runtime",
            "codex",
            "--model",
            "gpt-5.6-luna",
            "--contract",
            str(contract),
            "--agents",
            "1",
            "--est-chars",
            "1000",
            "--completion-channel",
            "sentinel-log",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )
    register_result = subprocess.run(
        [
            str(_script()),
            "--ledger",
            str(ledger),
            "register",
            "--job-id",
            "job-cli",
            "--probe-cmd",
            "printf job-cli",
            "--orchestration-task",
            "task-cli",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )
    log = tmp_path / "worker.log"
    log.write_text("progress\n", encoding="utf-8")
    watch_result = subprocess.run(
        [
            str(_script()),
            "watch",
            "--log",
            str(log),
            "--max-idle",
            "9999999999",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )

    assert check_result.returncode == 0, check_result.stderr
    assert register_result.returncode == 0, register_result.stderr
    assert watch_result.returncode == 0, watch_result.stderr


def test_cli_report_rolls_up_models_denials_and_overrides(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "report-ledger.jsonl"
    policy = _tier_policy(tmp_path)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))

    cases = (
        ("gpt-5.6-luna", "allowed report model", 2, None, 0),
        ("gpt-5.6-sol", "denied report model", 1, None, 2),
        (
            "gpt-5.6-sol",
            "overridden report model",
            3,
            "owner approved benchmark",
            0,
        ),
    )
    for model, content, agents, override, expected_status in cases:
        command = [
            "--ledger",
            str(ledger),
            "check",
            "--runtime",
            "codex",
            "--model",
            model,
            "--tier-policy",
            str(policy),
            "--contract",
            str(_contract(tmp_path, content)),
            "--agents",
            str(agents),
            "--est-chars",
            "1000",
            "--completion-channel",
            "orchestration",
        ]
        if override is not None:
            command.extend(("--tier-override", override))
        assert script["main"](command) == expected_status
        capsys.readouterr()

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out
    assert "Dispatch gate report" in output
    assert "gpt-5.6-luna: dispatches=1 est_cost_proxy=2000" in output
    assert "gpt-5.6-sol: dispatches=1 est_cost_proxy=3000" in output
    assert "TIER_POLICY: 1" in output
    assert (
        'gpt-5.6-sol: reason="owner approved benchmark" count=1' in output
    )
    assert "Model measurement:" in output
    assert "  unmeasured: 0" in output
    assert "  mismatch: 0" in output


def test_cli_report_counts_unmeasured_and_mismatched_models(
    tmp_path: Path,
    capsys,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_measurement_report_test")
    ledger = tmp_path / "measurement-report-ledger.jsonl"
    rows = (
        {
            "ts": 1_785_000_000,
            "decision": "ALLOW",
            "reason": "OK",
            "job_id": "job-unmeasured",
            "model": "future-model",
            "model_status": "needs measurement",
        },
        {
            "ts": 1_785_000_001,
            "decision": "ALLOW",
            "reason": "OK",
            "job_id": "job-mismatch",
            "model": "future-model",
            "model_mismatch": True,
        },
        {
            "ts": 1_785_000_002,
            "decision": "ALLOW",
            "reason": "OK",
            "job_id": "job-warning-mismatch",
            "model": "known-model",
            "warnings": ["MODEL_MISMATCH"],
        },
        {
            "ts": 1_785_000_003,
            "decision": "ALLOW",
            "reason": "OK",
            "model": "future-model",
            "model_status": "needs measurement",
        },
    )
    with ledger.open("w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row) + "\n")

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out
    assert "  unmeasured: 1" in output
    assert "  mismatch: 2" in output


def test_cli_report_shows_every_policy_a_day_was_judged_against(
    tmp_path: Path,
    capsys,
) -> None:
    """Two rows here mean the day was not judged against one policy."""

    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "policy-report-ledger.jsonl"
    rows = (
        {"tier_policy_path": "/policies/installation.json", "tier_policy_sha256": "a" * 64},
        {"tier_policy_path": "/policies/installation.json", "tier_policy_sha256": "a" * 64},
        {"tier_policy_path": "/tmp/substituted.json", "tier_policy_sha256": "b" * 64},
        {"tier_policy_path": "/policies/legacy-entry.json"},
    )
    with ledger.open("w", encoding="utf-8") as handle:
        for index, row in enumerate(rows):
            entry = {
                "ts": 1_785_000_000 + index,
                "decision": "ALLOW",
                "reason": "OK",
                "model": "gpt-5.6-luna",
                "cost_proxy": 10,
                **row,
            }
            handle.write(json.dumps(entry) + "\n")

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out
    installation_path = str(Path("/policies/installation.json"))
    substituted_path = str(Path("/tmp/substituted.json"))
    legacy_path = str(Path("/policies/legacy-entry.json"))
    assert f"{installation_path}: sha256={'a' * 12} decisions=2" in output
    assert f"{substituted_path}: sha256={'b' * 12} decisions=1" in output
    assert f"{legacy_path}: sha256=<unrecorded> decisions=1" in output


def test_cli_report_counts_absolute_and_tilde_home_policy_paths_together(
    tmp_path: Path,
    capsys,
    monkeypatch,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    fake_home = tmp_path / "home"
    _set_fake_home(monkeypatch, fake_home)
    ledger = tmp_path / "policy-report-ledger.jsonl"
    rows = (
        {
            "tier_policy_path": str(fake_home / "policies" / "installation.json"),
            "tier_policy_sha256": "a" * 64,
        },
        {
            "tier_policy_path": "~/policies/installation.json",
            "tier_policy_sha256": "a" * 64,
        },
    )
    with ledger.open("w", encoding="utf-8") as handle:
        for index, row in enumerate(rows):
            entry = {
                "ts": 1_785_000_000 + index,
                "decision": "ALLOW",
                "reason": "OK",
                "model": "gpt-5.6-luna",
                "cost_proxy": 10,
                **row,
            }
            handle.write(json.dumps(entry) + "\n")

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out
    expected_path = str(Path("~") / "policies" / "installation.json")
    assert (
        f"{expected_path}: sha256={'a' * 12} decisions=2"
        in output
    )


def test_cli_report_preserves_unknown_user_tilde_policy_paths(
    tmp_path: Path,
    capsys,
    monkeypatch,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "policy-report-ledger.jsonl"
    unknown_user_path = "~mogui-unknown-user/policies/installation.json"
    expanduser = os.path.expanduser

    def preserve_unknown_user(path: str) -> str:
        if path == unknown_user_path:
            return path
        return expanduser(path)

    monkeypatch.setattr(dispatch_gate.os.path, "expanduser", preserve_unknown_user)
    entry = {
        "ts": 1_785_000_000,
        "decision": "ALLOW",
        "reason": "OK",
        "model": "gpt-5.6-luna",
        "cost_proxy": 10,
        "tier_policy_path": unknown_user_path,
        "tier_policy_sha256": "b" * 64,
    }
    ledger.write_text(json.dumps(entry) + "\n", encoding="utf-8")

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out
    expected_path = str(Path(unknown_user_path))
    assert (
        f"{expected_path}: sha256={'b' * 12} decisions=1"
        in output
    )


def test_cli_report_uses_stored_cost_and_labels_legacy_computation(
    tmp_path: Path,
    capsys,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "report-ledger.jsonl"
    entries = (
        {
            "ts": 1_000,
            "decision": "ALLOW",
            "model": "stored-model",
            "cost_proxy": 7,
            "est_chars": 999,
            "n_agents": 999,
        },
        {
            "ts": 2_000,
            "decision": "ALLOW",
            "model": "legacy-model",
            "est_chars": 20,
            "n_agents": 3,
        },
    )
    ledger.write_text(
        "".join(json.dumps(entry) + "\n" for entry in entries),
        encoding="utf-8",
    )

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out

    assert "stored-model: dispatches=1 est_cost_proxy=7" in output
    assert "legacy-model: dispatches=1 est_cost_proxy=60" in output
    assert "legacy-model: dispatches=1 est_cost_proxy=60 computed_legacy_entries=1" in output


def test_cli_report_skips_non_object_and_invalid_timestamps(
    tmp_path: Path,
    capsys,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    ledger = tmp_path / "damaged-ledger.jsonl"
    ledger.write_text(
        "[]\n"
        '{"ts":1e309,"decision":"DENY","reason":"BAD_TS"}\n'
        f'{{"ts":{10**400},"decision":"ALLOW","model":"damaged-model",'
        '"cost_proxy":12}\n'
        '{"ts":0,"decision":"ALLOW","model":"healthy-model","cost_proxy":3}\n',
        encoding="utf-8",
    )

    assert script["main"](["--ledger", str(ledger), "report"]) == 0
    output = capsys.readouterr().out

    assert "Skipped malformed: 1" in output
    assert "Time span: 1970-01-01T00:00:00Z to 1970-01-01T00:00:00Z" in output
    assert "BAD_TS: 1" in output
    assert "damaged-model: dispatches=1 est_cost_proxy=12" in output
    assert "healthy-model: dispatches=1 est_cost_proxy=3" in output


@skip_windows_exec_surface
def test_cli_check_creates_default_ticket_directory(tmp_path: Path) -> None:
    contract = _dispatch_contract(tmp_path, runtime="codex")
    ledger = tmp_path / "cli-ledger.jsonl"
    home = tmp_path / "home"
    env = os.environ.copy()
    env["HOME"] = str(home)

    result = subprocess.run(
        [
            str(_script()),
            "--ledger",
            str(ledger),
            "check",
            "--runtime",
            "codex",
            "--model",
            "gpt-5.6-luna",
            "--contract",
            str(contract),
            "--agents",
            "2",
            "--est-chars",
            "24000",
            "--completion-channel",
            "sentinel-log",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )

    contract_sha = _sha256(contract)
    ticket_dir = home / ".mogui" / "dispatch-tickets"
    ticket = ticket_dir / f"codex-{contract_sha[:12]}.json"

    assert result.returncode == 0, result.stderr
    assert ticket_dir.is_dir()
    payload = json.loads(ticket.read_text(encoding="utf-8"))
    assert payload["runtime"] == "codex"
    assert payload["contract_sha"] == contract_sha
    assert payload["count"] == 2
    assert isinstance(payload["issued_ts"], (int, float))


@skip_windows_exec_surface
@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="ledger file locking is unavailable on this platform",
)
def test_cli_check_reports_held_lock_timeout_and_bad_override(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_lock_timeout_test")
    monkeypatch.setattr(dispatch_gate, "DEFAULT_LEDGER_LOCK_TIMEOUT_SECONDS", 0.01)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv(dispatch_gate.LEDGER_LOCK_TIMEOUT_ENV, "not-a-duration")

    contract = _dispatch_contract(tmp_path, runtime="codex")
    ledger = tmp_path / "cli-ledger.jsonl"
    policy = _tier_policy(tmp_path)
    lock_path = dispatch_gate.ledger_lock_path(ledger)
    holder_script = """
import fcntl, sys
from pathlib import Path
lock_path = Path(sys.argv[1])
with lock_path.open('a', encoding='utf-8') as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    print('ready', flush=True)
    sys.stdin.read(1)
"""
    holder = subprocess.Popen(
        [sys.executable, "-c", holder_script, str(lock_path)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == "ready"

        returncode = script["main"](
            [
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--tier-policy",
                str(policy),
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "sentinel-log",
            ]
        )
        captured = capsys.readouterr()
        payload = json.loads(captured.out)

        assert returncode == 2
        assert payload["reason"] == "LEDGER_LOCK_TIMEOUT"
        assert str(lock_path) in payload["message"]
        warning_lines = [
            line for line in captured.err.splitlines() if "invalid" in line
        ]
        assert warning_lines == [
            "dispatch-gate: invalid DISPATCH_LEDGER_LOCK_TIMEOUT_SECONDS="
            "'not-a-duration'; using default 0.01 seconds"
        ]
    finally:
        _finish_holder(holder)


@skip_windows_exec_surface
def test_cli_check_honors_mogui_state_dir_for_ticket_and_known_roots(
    tmp_path: Path,
) -> None:
    """MOGUI_STATE_DIR (testability seam, docs/runbooks/host-harness-inventory.md)
    redirects the default ticket_dir and known_roots_path off ~/.mogui: a
    `check` run writes its ticket under the state dir, reads known-roots.json
    from the state dir, and leaves the real (fake-HOME) ticket dir and
    known-roots.json alone."""
    contract = _dispatch_contract(tmp_path, runtime="codex")
    contract_payload = json.loads(contract.read_text(encoding="utf-8"))
    contract_payload["workspace"] = "/srv/roots/alpha/workspace/example-product"
    contract_payload["repo"] = "/srv/roots/alpha/projects/mogui-ADE-orchestrator"
    contract.write_text(
        json.dumps(contract_payload, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    ledger = tmp_path / "cli-ledger.jsonl"
    home = tmp_path / "home"
    state_dir = tmp_path / "state"
    state_dir.mkdir()
    real_mogui_dir = home / ".mogui"
    real_mogui_dir.mkdir(parents=True)
    # The contract's paths (/srv/roots/alpha/...) sit under /srv/roots/alpha: the
    # state-dir file allows that root, the fake-HOME file does not, so a fallback
    # to ~/.mogui surfaces a PATH_OUTSIDE_KNOWN_ROOTS warning that this test fails on.
    (state_dir / "known-roots.json").write_text(
        json.dumps(["/srv/roots/alpha"]), encoding="utf-8"
    )
    (real_mogui_dir / "known-roots.json").write_text(
        json.dumps(["/srv/roots/beta"]), encoding="utf-8"
    )
    env = os.environ.copy()
    env["HOME"] = str(home)
    env["MOGUI_STATE_DIR"] = str(state_dir)

    result = subprocess.run(
        [
            str(_script()),
            "--ledger",
            str(ledger),
            "check",
            "--runtime",
            "codex",
            "--model",
            "gpt-5.6-luna",
            "--contract",
            str(contract),
            "--agents",
            "2",
            "--est-chars",
            "24000",
            "--completion-channel",
            "sentinel-log",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )

    contract_sha = _sha256(contract)
    state_ticket_dir = state_dir / "dispatch-tickets"
    ticket = state_ticket_dir / f"codex-{contract_sha[:12]}.json"
    real_ticket_dir = real_mogui_dir / "dispatch-tickets"

    assert result.returncode == 0, result.stderr
    assert state_ticket_dir.is_dir()
    assert ticket.is_file()
    # The real (fake-HOME) ticket dir is never created: the dispatch's state
    # went entirely to MOGUI_STATE_DIR, never split across both.
    assert not real_ticket_dir.exists()
    payload = json.loads(result.stdout)
    assert "PATH_OUTSIDE_KNOWN_ROOTS" not in payload["warnings"]


@skip_windows_exec_surface
def test_cli_register_ambiguous_prints_candidate_shas(tmp_path: Path) -> None:
    first_contract = _contract(tmp_path, "first cli candidate")
    second_contract = _contract(tmp_path, "second cli candidate")
    ledger = tmp_path / "cli-ledger.jsonl"
    env = os.environ.copy()
    env["HOME"] = str(tmp_path / "home")
    orca = tmp_path / "orca"
    orca.write_text(
        '#!/bin/sh\nprintf \'%s\\n\' \'{"ok":true,"result":{"dispatch":{"id":"d1"}}}\'\n',
        encoding="utf-8",
    )
    orca.chmod(0o755)
    env["ORCA_CLI_COMMAND"] = str(orca)

    for contract in (first_contract, second_contract):
        result = subprocess.run(
            [
                str(_script()),
                "--ledger",
                str(ledger),
                "check",
                "--runtime",
                "codex",
                "--model",
                "gpt-5.6-luna",
                "--contract",
                str(contract),
                "--agents",
                "1",
                "--est-chars",
                "1000",
                "--completion-channel",
                "sentinel-log",
            ],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )
        assert result.returncode == 0, result.stderr

    register_result = subprocess.run(
        [
            str(_script()),
            "--ledger",
            str(ledger),
            "register",
            "--job-id",
            "job-cli-ambiguous",
            "--probe-cmd",
            "printf job-cli-ambiguous",
            "--orchestration-task",
            "task-cli-ambiguous",
        ],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )

    assert register_result.returncode == 2
    assert "AMBIGUOUS_TICKET: candidate_contract_shas=" in register_result.stderr
    assert _sha256(first_contract) in register_result.stderr
    assert _sha256(second_contract) in register_result.stderr


def test_incident_a_fable_fanout_denied(tmp_path: Path) -> None:
    # Scenario A: high-cost model fan-out should be enforced by code, not judgment.
    contract = _contract(tmp_path, "fanout contract")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="fable",
            contract_path=contract,
            est_input_chars=120_000,
            n_agents=6,
            purpose="large fanout",
        )
    )

    assert decision.allow is False
    assert decision.reason in {
        ReasonCode.ROUTING_VIOLATION,
        ReasonCode.BUDGET_EXCEEDED,
    }


def test_incident_b_repeated_contract_records_lineage_attempts(
    tmp_path: Path,
) -> None:
    # Scenario B replacement: repeated contracts are lineage, not denial.
    contract = _contract(tmp_path, "duplicate contract")
    gate = _gate(tmp_path, now=1_000)

    first = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )
    second = gate.check(
        DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1)
    )

    assert first.allow is True
    assert second.allow is True
    assert second.reason == ReasonCode.OK
    assert [entry["attempt"] for entry in _ledger_entries(tmp_path)] == [1, 2]


def test_incident_c_missing_probe_job_id_denies_registration(tmp_path: Path) -> None:
    # Scenario C: worker self-report of a job id is not evidence without a probe.
    contract = _contract(tmp_path, "ghost job")
    gate = _gate(tmp_path, now=1_000)
    gate.check(DispatchRequest("codex", contract, est_input_chars=10_000, n_agents=1))

    decision = gate.register_job("job-404", lambda job_id: False)

    assert decision.allow is False
    assert decision.reason == ReasonCode.UNVERIFIED_JOB


def test_incident_d_old_log_mtime_is_stalled(tmp_path: Path) -> None:
    # Scenario D: long inactivity in a worker log should be detected early.
    log = tmp_path / "worker.log"
    log.write_text("last progress\n", encoding="utf-8")
    os.utime(log, (400, 400))

    decision = check_stall(log, max_idle_seconds=360, now=1_000)

    assert decision.status == StallStatus.STALLED
    assert decision.stalled is True
    assert decision.idle_seconds == 600


def test_watchdog_uses_injected_progress_timestamp(tmp_path: Path) -> None:
    log = tmp_path / "worker.log"
    log.write_text("noise\nprogress at 500\nnoise\n", encoding="utf-8")
    os.utime(log, (990, 990))

    decision = check_stall(
        log,
        max_idle_seconds=360,
        progress_predicate=lambda line: 500 if line.startswith("progress") else None,
        now=1_000,
    )

    assert decision.status == StallStatus.STALLED
    assert decision.last_progress_at == 500


class _MutableClock:
    def __init__(self, value: float) -> None:
        self.value = value

    def __call__(self) -> float:
        return self.value


def test_case_variant_of_denied_tier_is_denied_under_warn(tmp_path: Path) -> None:
    """Exact-string membership let a case variant reach the unknown branch."""

    contract = _contract(tmp_path, "case variant of a denied tier")
    gate = _gate(
        tmp_path,
        now=1_000,
        tier_policy_path=_tier_policy(tmp_path, unknown_model="warn"),
    )

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="GPT-5.6-SOL",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.TIER_POLICY
    assert _ledger_entries(tmp_path)[-1]["model"] == "GPT-5.6-SOL"
    assert not (tmp_path / "dispatch-tickets").exists()


def test_case_variant_of_allowed_model_stays_allowed(tmp_path: Path) -> None:
    contract = _contract(tmp_path, "case variant of an allowed model")
    gate = _gate(tmp_path, now=1_000)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="GPT-5.6-Luna",
            contract_path=contract,
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK


def test_ledger_records_which_tier_policy_decided(
    tmp_path: Path,
    monkeypatch,
) -> None:
    """The policy path is caller-supplied, so the decision must name the file."""

    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    policy = _tier_policy(tmp_path)
    digest = hashlib.sha256(policy.read_bytes()).hexdigest()
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    allowed = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=_contract(tmp_path, "policy identity on allow"),
            est_input_chars=10_000,
            n_agents=1,
        )
    )
    denied = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-sol",
            contract_path=_contract(tmp_path, "policy identity on deny"),
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert allowed.allow is True
    assert denied.allow is False
    entries = _ledger_entries(tmp_path)[-2:]
    expected_path = str(policy)
    assert [entry["tier_policy_path"] for entry in entries] == [expected_path] * 2
    assert [entry["tier_policy_sha256"] for entry in entries] == [digest] * 2


def test_ledger_tier_policy_path_uses_tilde_for_home_path(
    tmp_path: Path,
    monkeypatch,
) -> None:
    fake_home = tmp_path / "home"
    policy = fake_home / "policies" / "model-tier-policy.json"
    policy.parent.mkdir(parents=True)
    policy.write_text(
        json.dumps(
            {
                "version": 1,
                "worker_allowed": ["gpt-5.6-luna"],
                "worker_denied_tiers": ["gpt-5.6-sol"],
                "unknown_model": "deny",
            }
        ),
        encoding="utf-8",
    )
    _set_fake_home(monkeypatch, fake_home)
    gate = _gate(tmp_path, tier_policy_path=policy)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=_contract(tmp_path, "home-relative policy path"),
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is True
    expected_path = str(Path("~") / "policies" / "model-tier-policy.json")
    assert _ledger_entries(tmp_path)[-1]["tier_policy_path"] == expected_path


def test_tier_policy_rejects_case_differing_duplicate_across_sets(
    tmp_path: Path,
) -> None:
    policy = tmp_path / "model-tier-policy.json"
    policy.write_text(
        json.dumps(
            {
                "version": 1,
                "worker_allowed": ["gpt-5.6-luna"],
                "worker_denied_tiers": ["GPT-5.6-LUNA"],
                "unknown_model": "deny",
            }
        ),
        encoding="utf-8",
    )
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-5.6-luna",
            contract_path=_contract(tmp_path, "overlapping policy sets"),
            est_input_chars=10_000,
            n_agents=1,
        )
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.TIER_POLICY_UNAVAILABLE


def test_v2_cap_counts_a_window_not_a_single_fanout(tmp_path: Path) -> None:
    """Ten sequential single-agent dispatches cost what one fan-out of ten costs.

    The incident behind this policy was a top tier multiplied by ten workers.
    Capping concurrency alone would leave the same spend reachable one dispatch
    at a time, so the cap counts agents inside a window.
    """

    policy = _tier_policy_v2(tmp_path)
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    first = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "first top dispatch"),
            est_input_chars=1_000,
            n_agents=1,
        )
    )
    second = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "second top dispatch"),
            est_input_chars=1_000,
            n_agents=1,
        )
    )

    assert first.allow is True
    assert second.allow is False
    assert second.reason == ReasonCode.TIER_FANOUT_CAP
    assert "used=1 cap=1" in second.message
    assert _ledger_entries(tmp_path)[0]["tier"] == "top"


def test_v2_override_passes_the_cap_and_still_consumes_it(tmp_path: Path) -> None:
    """An override bypasses the block for one request; it does not refund cost."""

    policy = _tier_policy_v2(tmp_path)
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    for index in range(2):
        decision = gate.check(
            DispatchRequest(
                runtime="codex",
                model="claude-opus-5",
                contract_path=_contract(tmp_path, f"override dispatch {index}"),
                est_input_chars=1_000,
                n_agents=1,
                tier_override="owner approved benchmark",
            )
        )
        assert decision.allow is True

    blocked = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "third top dispatch"),
            est_input_chars=1_000,
            n_agents=1,
        )
    )
    assert blocked.allow is False
    assert "used=2" in blocked.message


def test_v2_unknown_model_ignores_any_legacy_cap_and_stays_dispatchable(
    tmp_path: Path,
) -> None:
    """A model the policy has never heard of never blocks the dispatch."""

    policy = _tier_policy_v2(tmp_path)
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    allowed = gate.check(
        DispatchRequest(
            runtime="codex",
            model="gpt-6-released-yesterday",
            contract_path=_contract(tmp_path, "unknown model once"),
            est_input_chars=1_000,
            n_agents=1,
        )
    )

    assert allowed.allow is True
    assert ReasonCode.TIER_UNKNOWN_MODEL in allowed.warnings
    assert ReasonCode.TIER_POLICY not in allowed.warnings
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["tier"] == "unknown"
    assert entry["model_status"] == "needs measurement"
    assert entry["warnings"] == ["TIER_UNKNOWN_MODEL", "CONTRACT_FRONT_MATTER_MISSING"]

    for index in range(3):
        repeated = gate.check(
            DispatchRequest(
                runtime="codex",
                model="gpt-6-released-yesterday",
                contract_path=_contract(tmp_path, f"unknown model repeat {index}"),
                est_input_chars=1_000,
                n_agents=1,
            )
        )
        assert repeated.allow is True
        assert ReasonCode.TIER_UNKNOWN_MODEL in repeated.warnings


def test_v2_uncapped_tier_allows_a_large_fanout(tmp_path: Path) -> None:
    """A tier with no cap is uncapped: the guard is tier times fan-out, not size."""

    policy = _tier_policy_v2(tmp_path)
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    decision = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-haiku-4-5",
            contract_path=_contract(tmp_path, "efficient fanout"),
            est_input_chars=1_000,
            n_agents=10,
        )
    )

    assert decision.allow is True
    assert decision.reason == ReasonCode.OK


def test_v2_window_expiry_releases_the_cap(tmp_path: Path) -> None:
    policy = _tier_policy_v2(tmp_path, window_seconds=100)
    clock = _MutableClock(1_000)
    gate = _gate(tmp_path, clock=clock, tier_policy_path=policy)

    assert gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "before the window closes"),
            est_input_chars=1_000,
            n_agents=1,
        )
    ).allow is True

    clock.value = 1_000 + 101
    assert gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "after the window closes"),
            est_input_chars=1_000,
            n_agents=1,
        )
    ).allow is True


def test_v2_policy_validation_fails_closed(tmp_path: Path) -> None:
    """Every malformed v2 shape denies rather than falling back to a default."""

    bad_payloads = (
        {"version": 2, "tiers": {}, "fanout_caps": {"unknown": 1}},
        {
            "version": 2,
            "tiers": {"top": ["a"], "other": ["a"]},
            "fanout_caps": {"unknown": 1},
        },
        {
            "version": 2,
            "tiers": {"unknown": ["a"]},
            "fanout_caps": {"unknown": 1},
        },
        {
            "version": 2,
            "tiers": {"top": ["a"]},
            "fanout_caps": {"top": -1, "unknown": 1},
        },
        {
            "version": 2,
            "tiers": {"top": ["a"]},
            "fanout_caps": {"nosuchtier": 1, "unknown": 1},
        },
        {
            "version": 2,
            "tiers": {"top": ["a"]},
            "fanout_caps": {"unknown": 1},
            "window_seconds": 0,
        },
        {
            "version": 2,
            "runtimes": None,
            "tiers": {"top": ["a"]},
            "fanout_caps": {"unknown": 1},
            "window_seconds": 86_400,
        },
        {
            "version": 2,
            "runtimes": ["ß"],
            "tiers": {"top": ["a"]},
            "fanout_caps": {"unknown": 1},
            "window_seconds": 86_400,
        },
    )
    for index, payload in enumerate(bad_payloads):
        case_dir = tmp_path / f"bad{index}"
        case_dir.mkdir()
        policy = case_dir / "model-tier-policy.json"
        policy.write_text(json.dumps(payload), encoding="utf-8")
        gate = _gate(case_dir, now=1_000, tier_policy_path=policy)

        decision = gate.check(
            DispatchRequest(
                runtime="codex",
                model="claude-haiku-4-5",
                contract_path=_contract(case_dir, f"bad policy {index}"),
                est_input_chars=1_000,
                n_agents=1,
            )
        )
        assert decision.allow is False, payload
        assert decision.reason == ReasonCode.TIER_POLICY_UNAVAILABLE, payload


def test_v2_missing_unknown_cap_is_uncapped_like_any_tier(tmp_path: Path) -> None:
    """Absence of fanout_caps.unknown is uncapped, same as any other missing key.

    Measured asymmetry before the fix: cap_for returned None for a missing
    efficient entry (uncapped), but the loader rejected a policy that omitted
    unknown, so instance revisions could not drop the key and had to invent a
    placeholder value.
    """

    policy = tmp_path / "model-tier-policy.json"
    policy.write_text(
        json.dumps(
            {
                "version": 2,
                "tiers": {
                    "top": ["claude-opus-5"],
                    "efficient": ["claude-haiku-4-5"],
                },
                "fanout_caps": {"top": 1},
                "window_seconds": 86_400,
            }
        )
        + "\n",
        encoding="utf-8",
    )
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    for index in range(3):
        decision = gate.check(
            DispatchRequest(
                runtime="codex",
                model="gpt-6-released-yesterday",
                contract_path=_contract(tmp_path, f"unlisted fanout {index}"),
                est_input_chars=1_000,
                n_agents=1,
            )
        )
        assert decision.allow is True, decision
        assert ReasonCode.TIER_UNKNOWN_MODEL in decision.warnings
        assert _ledger_entries(tmp_path)[-1]["tier"] == "unknown"


def test_v2_tier_resolution_listed_top_efficient_unlisted_and_sonnet5(
    tmp_path: Path,
) -> None:
    """Tier resolution: listed top, listed efficient, unlisted, no-cap tier.

    Pins claude-sonnet-5 by name — the measured regression where an unlisted
    mid-tier id resolved to unknown with the same cap as top and was refused
    with TIER_FANOUT_CAP exactly like claude-opus-5.
    """

    policy = tmp_path / "model-tier-policy.json"
    policy.write_text(
        json.dumps(
            {
                "version": 2,
                "tiers": {
                    "top": ["claude-opus-5"],
                    "efficient": ["claude-haiku-4-5", "claude-sonnet-5"],
                },
                "fanout_caps": {"top": 1},
                "window_seconds": 86_400,
            }
        )
        + "\n",
        encoding="utf-8",
    )
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)

    top = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "listed top id"),
            est_input_chars=1_000,
            n_agents=1,
        )
    )
    assert top.allow is True
    assert _ledger_entries(tmp_path)[-1]["tier"] == "top"

    top_capped = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-opus-5",
            contract_path=_contract(tmp_path, "listed top id again"),
            est_input_chars=1_000,
            n_agents=1,
        )
    )
    assert top_capped.allow is False
    assert top_capped.reason == ReasonCode.TIER_FANOUT_CAP

    efficient = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-haiku-4-5",
            contract_path=_contract(tmp_path, "listed efficient id"),
            est_input_chars=1_000,
            n_agents=10,
        )
    )
    assert efficient.allow is True
    assert _ledger_entries(tmp_path)[-1]["tier"] == "efficient"

    # Measured regression pin: claude-sonnet-5 must resolve as listed efficient,
    # not unknown, and must not inherit the top fan-out cap.
    sonnet = gate.check(
        DispatchRequest(
            runtime="codex",
            model="claude-sonnet-5",
            contract_path=_contract(tmp_path, "claude-sonnet-5 regression pin"),
            est_input_chars=1_000,
            n_agents=5,
        )
    )
    assert sonnet.allow is True
    assert sonnet.reason == ReasonCode.OK
    assert ReasonCode.TIER_UNKNOWN_MODEL not in sonnet.warnings
    sonnet_entry = _ledger_entries(tmp_path)[-1]
    assert sonnet_entry["tier"] == "efficient"
    assert sonnet_entry["model"] == "claude-sonnet-5"

    unlisted = gate.check(
        DispatchRequest(
            runtime="codex",
            model="brand-new-model-id",
            contract_path=_contract(tmp_path, "unlisted model id"),
            est_input_chars=1_000,
            n_agents=5,
        )
    )
    assert unlisted.allow is True
    assert ReasonCode.TIER_UNKNOWN_MODEL in unlisted.warnings
    assert _ledger_entries(tmp_path)[-1]["tier"] == "unknown"


def test_template_policy_resolves_claude_sonnet_5_as_efficient() -> None:
    """Shipped template lists claude-sonnet-5 under efficient (measured fix)."""

    from master_runtime.core.dispatch_gate import _load_tier_policy

    repo_root = Path(__file__).resolve().parents[1]
    template = repo_root / "master-ops" / "model-tier-policy.json"
    policy = _load_tier_policy(template)

    assert policy.version == 2
    assert policy.tier_of("claude-sonnet-5") == "efficient"
    assert policy.tier_of("claude-opus-5") == "top"
    assert policy.tier_of("claude-haiku-4-5") == "efficient"
    assert policy.tier_of("grok-4.6") == "top"
    assert policy.tier_of("grok-4.5") == "efficient"
    assert policy.tier_of("grok-4.5-fast") == "unknown"
    assert policy.tier_of("never-listed-anywhere") == "unknown"
    assert policy.cap_for("top") is None
    assert policy.cap_for("unknown") is None
    assert policy.cap_for("efficient") is None


def test_template_policy_unknown_model_is_allowed_uncapped(tmp_path: Path) -> None:
    """The shipped template no longer caps the unknown tier (owner directive 2026-09-29).

    A dispatch denied only because its model post-dates the tier table is a
    harness error, not a policy decision. Restoring the retired
    fanout_caps.unknown: 8 line makes this case fail on the ninth dispatch
    with TIER_FANOUT_CAP.
    """

    from master_runtime.core.dispatch_gate import _load_tier_policy

    repo_root = Path(__file__).resolve().parents[1]
    template = repo_root / "master-ops" / "model-tier-policy.json"
    policy = _load_tier_policy(template)
    assert policy.fanout_caps == {}
    assert policy.cap_for("unknown") is None

    gate = _gate(tmp_path, now=1_000, tier_policy_path=template)
    for index in range(10):
        decision = gate.check(
            DispatchRequest(
                runtime="codex",
                model="a-model-newer-than-the-tier-table",
                contract_path=_contract(tmp_path, f"unknown model dispatch {index}"),
                est_input_chars=1_000,
                n_agents=1,
            )
        )
        assert decision.allow is True, decision
        assert decision.reason == ReasonCode.OK
        assert ReasonCode.TIER_UNKNOWN_MODEL in decision.warnings
        assert _ledger_entries(tmp_path)[-1]["tier"] == "unknown"


def _registered(
    tmp_path: Path,
    policy: Path,
    declared: str | None,
    measured: str | None,
    probe_failed: bool = False,
    dispatch_model: str = "gpt-5.6-luna",
    label: str = "job",
):
    """Issue a ticket with check, then register with a measured model."""

    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)
    gate.check(
        DispatchRequest(
            runtime="codex",
            model=dispatch_model,
            contract_path=_contract(tmp_path, f"{label} contract"),
            est_input_chars=10_000,
            n_agents=1,
        )
    )
    return gate.register_job(
        label,
        lambda job_id: job_id == label,
        declared_model=declared,
        measured_model=measured,
        model_probe_failed=probe_failed,
    )


def test_register_without_a_declared_model_warns_rather_than_denies(
    tmp_path: Path,
) -> None:
    """A runtime that cannot report its model must still be able to dispatch."""

    decision = _registered(tmp_path, _tier_policy_v2(tmp_path), None, None)

    assert decision.allow is True
    assert ReasonCode.MODEL_UNVERIFIED in decision.warnings
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["model_verified"] is False
    assert entry["warnings"] == ["MODEL_UNVERIFIED"]


def test_register_records_a_failed_model_probe_distinctly(tmp_path: Path) -> None:
    """Not declared and declared-but-unanswered are different states."""

    decision = _registered(
        tmp_path, _tier_policy_v2(tmp_path), "gpt-5.6-luna", None, probe_failed=True
    )

    assert decision.allow is True
    assert ReasonCode.MODEL_PROBE_FAILED in decision.warnings
    assert _ledger_entries(tmp_path)[-1]["model_verified"] is False


def test_register_records_a_verified_match(tmp_path: Path) -> None:
    decision = _registered(
        tmp_path, _tier_policy_v2(tmp_path), "gpt-5.6-luna", "GPT-5.6-Luna"
    )

    assert decision.allow is True
    assert decision.warnings == ()
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["model_verified"] is True
    assert entry["model_declared"] == "gpt-5.6-luna"
    assert entry["model_measured"] == "GPT-5.6-Luna"


def test_register_denies_a_measured_model_in_a_stricter_tier(tmp_path: Path) -> None:
    """The incident was a worker inheriting a tier nobody asked for."""

    decision = _registered(
        tmp_path, _tier_policy_v2(tmp_path), "gpt-5.6-luna", "claude-opus-5"
    )

    assert decision.allow is False
    assert decision.reason == ReasonCode.MODEL_TIER_ESCALATION
    assert "measured=claude-opus-5" in decision.message
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["decision"] == "DENY"
    assert entry["model_declared"] == "gpt-5.6-luna"
    assert entry["model_measured"] == "claude-opus-5"


def test_register_allows_a_measured_model_in_a_looser_tier_with_a_warning(
    tmp_path: Path,
) -> None:
    """Running cheaper than declared is not the failure this guards."""

    decision = _registered(
        tmp_path,
        _tier_policy_v2(tmp_path),
        "claude-opus-5",
        "gpt-5.6-luna",
        dispatch_model="claude-opus-5",
    )

    assert decision.allow is True
    assert ReasonCode.MODEL_MISMATCH in decision.warnings


def test_register_under_a_v1_policy_warns_but_cannot_rank(tmp_path: Path) -> None:
    """Version 1 has no tiers to compare, so a mismatch is all it can say."""

    decision = _registered(
        tmp_path, _tier_policy(tmp_path), "gpt-5.6-luna", "gpt-5.6-sol"
    )

    assert decision.allow is True
    assert ReasonCode.MODEL_MISMATCH in decision.warnings


def test_unknown_declared_model_does_not_escalate_registration(
    tmp_path: Path,
) -> None:
    policy = _tier_policy_v2(tmp_path, caps={"top": 1, "unknown": 0})
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)
    contract = _contract(tmp_path, "unknown declared registration")
    checked = gate.check(
        DispatchRequest(
            runtime="codex",
            model="future-model",
            contract_path=contract,
            est_input_chars=1_000,
            n_agents=1,
        )
    )
    assert checked.allow is True

    registered = gate.register_job(
        "job-unknown-declared",
        lambda job_id: job_id == "job-unknown-declared",
        declared_model="future-model",
        measured_model="gpt-5.6-sol",
    )

    assert registered.allow is True
    assert registered.warnings == (ReasonCode.MODEL_MISMATCH,)


def _marked_registration(
    tmp_path: Path,
    monkeypatch,
    *,
    runtime: str = "codex",
    model: str = "future-model",
    model_needs_measurement: bool = False,
):
    session_root = tmp_path / "session-root"
    session_root.mkdir()
    monkeypatch.setenv("DISPATCH_MODEL_SESSION_ROOTS", str(session_root))
    policy = _tier_policy_v2(tmp_path, caps={})
    gate = _gate(tmp_path, now=1_000, tier_policy_path=policy)
    contract = _contract(tmp_path, "marked model dispatch")
    checked = gate.check(
        DispatchRequest(
            runtime=runtime,
            model=model,
            contract_path=contract,
            est_input_chars=1_000,
            n_agents=1,
            model_needs_measurement=model_needs_measurement,
        )
    )
    assert checked.allow is True
    registered = gate.register_job(
        "job-marked",
        lambda job_id: job_id == "job-marked",
        declared_model=model,
        measured_model=model,
    )
    assert registered.allow is True
    worktree = tmp_path / "worker"
    worktree.mkdir()
    entries = _ledger_entries(tmp_path)
    entries[-1]["worktree_path"] = str(worktree)
    gate.config.ledger_path.write_text(
        "".join(json.dumps(entry) + "\n" for entry in entries),
        encoding="utf-8",
    )
    assert entries[-1]["model_status"] == "needs measurement"
    return gate


def test_measure_model_requires_the_quoted_line_to_be_in_the_record(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps(
        {
            "cwd": str(tmp_path / "worker"),
            "type": "response_item",
            "payload": {"model": "future-model"},
        }
    )
    record.write_text(present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_INVALID


@pytest.mark.skipif(
    not hasattr(os, "O_NONBLOCK"),
    reason="O_NONBLOCK is unavailable on this platform",
)
def test_measure_model_uses_a_nonblocking_bounded_session_record_read(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")
    opened: list[tuple[Path, int]] = []
    read_sizes: list[int] = []
    real_open = dispatch_gate.os.open
    real_read = dispatch_gate.os.read

    def observed_open(path, flags, *args):
        opened.append((Path(path), flags))
        return real_open(path, flags, *args)

    def observed_read(fd, size):
        read_sizes.append(size)
        return real_read(fd, size)

    monkeypatch.setattr(dispatch_gate.os, "open", observed_open)
    monkeypatch.setattr(dispatch_gate.os, "read", observed_read)

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is True
    assert opened
    assert opened[0][0] == record
    assert opened[0][1] & os.O_NONBLOCK
    assert read_sizes
    assert read_sizes[0] == dispatch_gate.MODEL_SESSION_MAX_BYTES + 1
    assert all(size <= dispatch_gate.MODEL_SESSION_MAX_BYTES + 1 for size in read_sizes)


def test_measure_model_reads_the_session_record_until_eof(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    content = (present + "\n" + json.dumps({"tail": True}) + "\n").encode("utf-8")
    record.write_bytes(content)
    chunks = [content[: len(present) // 2], content[len(present) // 2 :], b""]
    read_sizes: list[int] = []

    def short_read(fd, size):
        read_sizes.append(size)
        return chunks.pop(0)

    monkeypatch.setattr(dispatch_gate.os, "read", short_read)

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is True
    assert chunks == []
    assert len(read_sizes) == 3
    assert all(size <= dispatch_gate.MODEL_SESSION_MAX_BYTES + 1 for size in read_sizes)


def test_measure_model_rejects_a_record_descriptor_identity_mismatch(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")
    real_fstat = dispatch_gate.os.fstat

    def mismatched_fstat(fd):
        values = list(real_fstat(fd))
        values[1] += 1
        return os.stat_result(values)

    monkeypatch.setattr(dispatch_gate.os, "fstat", mismatched_fstat)

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_INVALID


@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="ledger file locking is unavailable on this platform",
)
def test_measure_model_preserves_an_append_waiting_on_the_ledger_lock(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")
    replace_started = threading.Event()
    real_replace = dispatch_gate._replace_ledger_entries

    def delayed_replace(path: Path, entries) -> None:
        replace_started.set()
        threading.Event().wait(0.2)
        real_replace(path, entries)

    monkeypatch.setattr(dispatch_gate, "_replace_ledger_entries", delayed_replace)
    result = []
    measurement = threading.Thread(
        target=lambda: result.append(gate.measure_model("job-marked", record, present))
    )
    measurement.start()
    assert replace_started.wait(2)

    append_script = """
import fcntl, json, sys
from pathlib import Path
ledger = Path(sys.argv[1])
with Path(sys.argv[2]).open('a', encoding='utf-8') as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    with ledger.open('a', encoding='utf-8') as stream:
        stream.write(json.dumps({'job_id': 'job-concurrent', 'decision': 'DENY'}) + '\\n')
"""
    subprocess.run(
        [
            sys.executable,
            "-c",
            append_script,
            str(gate.config.ledger_path),
            str(dispatch_gate.ledger_lock_path(gate.config.ledger_path)),
        ],
        check=True,
    )
    measurement.join(timeout=2)

    assert not measurement.is_alive()
    assert result[0].allow is True
    assert any(entry.get("job_id") == "job-concurrent" for entry in _ledger_entries(tmp_path))


@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="ledger file locking is unavailable on this platform",
)
def test_ledger_lock_does_not_trust_a_marker_without_a_held_fd(
    tmp_path: Path,
    monkeypatch,
) -> None:
    lock_path = dispatch_gate.ledger_lock_path(tmp_path / "ledger.jsonl")
    holder_script = """
import fcntl, sys
from pathlib import Path
lock_path = Path(sys.argv[1])
with lock_path.open('a', encoding='utf-8') as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    print('ready', flush=True)
    sys.stdin.read(1)
"""
    holder = subprocess.Popen(
        [sys.executable, "-c", holder_script, str(lock_path)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == "ready"
        monkeypatch.setenv("DISPATCH_LEDGER_LOCK_HELD", "1")
        monkeypatch.delenv(dispatch_gate.LEDGER_LOCK_FD_ENV, raising=False)
        entered = threading.Event()

        def acquire_lock() -> None:
            with dispatch_gate._ledger_lock(tmp_path / "ledger.jsonl"):
                entered.set()

        worker = threading.Thread(target=acquire_lock)
        worker.start()
        assert not entered.wait(0.1)
        assert holder.stdin is not None
        holder.stdin.write("release")
        holder.stdin.flush()
        worker.join(timeout=2)
        assert not worker.is_alive()
        assert entered.is_set()
    finally:
        _finish_holder(holder)


@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="ledger file locking is unavailable on this platform",
)
def test_ledger_lock_does_not_trust_an_unheld_inherited_fd(
    tmp_path: Path,
    monkeypatch,
) -> None:
    lock_path = dispatch_gate.ledger_lock_path(tmp_path / "ledger.jsonl")
    holder_script = """
import fcntl, sys
from pathlib import Path
lock_path = Path(sys.argv[1])
with lock_path.open('a', encoding='utf-8') as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    print('ready', flush=True)
    sys.stdin.read(1)
"""
    holder = subprocess.Popen(
        [sys.executable, "-c", holder_script, str(lock_path)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    )
    separate_fd = None
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == "ready"
        separate_fd = lock_path.open("a", encoding="utf-8")
        monkeypatch.setenv(
            dispatch_gate.LEDGER_LOCK_FD_ENV,
            str(separate_fd.fileno()),
        )
        entered = threading.Event()

        def acquire_lock() -> None:
            with dispatch_gate._ledger_lock(tmp_path / "ledger.jsonl"):
                entered.set()

        worker = threading.Thread(target=acquire_lock)
        worker.start()
        assert not entered.wait(0.1)
        assert holder.stdin is not None
        holder.stdin.write("release")
        holder.stdin.flush()
        worker.join(timeout=2)
        assert not worker.is_alive()
        assert entered.is_set()
    finally:
        if separate_fd is not None:
            separate_fd.close()
        _finish_holder(holder)


@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="ledger file locking is unavailable on this platform",
)
def test_ledger_lock_times_out_when_an_older_wrapper_holds_it_without_the_fd(
    tmp_path: Path,
    monkeypatch,
) -> None:
    """A holder that never passes DISPATCH_LEDGER_LOCK_FD must not wedge the gate forever.

    Without the timeout this introduces, the worker thread below blocks in
    `flock(LOCK_EX)` for good: this is the deadlock issue #290 reports. The
    thread is started as a daemon so an unpatched build still lets this test
    process exit instead of hanging the suite.
    """

    lock_path = dispatch_gate.ledger_lock_path(tmp_path / "ledger.jsonl")
    holder_script = """
import fcntl, sys
from pathlib import Path
lock_path = Path(sys.argv[1])
with lock_path.open('a', encoding='utf-8') as lock:
    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
    print('ready', flush=True)
    sys.stdin.read(1)
"""
    holder = subprocess.Popen(
        [sys.executable, "-c", holder_script, str(lock_path)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == "ready"
        monkeypatch.delenv(dispatch_gate.LEDGER_LOCK_FD_ENV, raising=False)
        monkeypatch.setenv(dispatch_gate.LEDGER_LOCK_TIMEOUT_ENV, "1")

        outcome: list[BaseException | None] = []

        def acquire_lock() -> None:
            try:
                with dispatch_gate._ledger_lock(tmp_path / "ledger.jsonl"):
                    pass
            except BaseException as exc:  # noqa: BLE001 - captured for the main thread
                outcome.append(exc)
            else:
                outcome.append(None)

        worker = threading.Thread(target=acquire_lock, daemon=True)
        worker.start()
        worker.join(timeout=5)

        assert not worker.is_alive(), "ledger lock wait did not time out"
        assert len(outcome) == 1
        error = outcome[0]
        assert isinstance(error, dispatch_gate.LedgerLockTimeout)
        assert str(lock_path) in str(error)
        assert error.reason is dispatch_gate.ReasonCode.LEDGER_LOCK_TIMEOUT
    finally:
        _finish_holder(holder)


def test_empty_ledger_lock_timeout_override_warns(
    monkeypatch,
    capsys,
) -> None:
    monkeypatch.setenv(dispatch_gate.LEDGER_LOCK_TIMEOUT_ENV, "")

    timeout = dispatch_gate._ledger_lock_timeout_seconds()

    assert timeout == dispatch_gate.DEFAULT_LEDGER_LOCK_TIMEOUT_SECONDS
    assert capsys.readouterr().err == (
        "dispatch-gate: invalid DISPATCH_LEDGER_LOCK_TIMEOUT_SECONDS=''; "
        "using default 60 seconds\n"
    )


def test_ledger_lock_expands_user_before_creating_parent(
    tmp_path: Path,
    monkeypatch,
) -> None:
    fake_home = tmp_path / "home"
    _set_fake_home(monkeypatch, fake_home)
    ledger_path = Path("~/nested/ledger.jsonl")
    lock_path = dispatch_gate.ledger_lock_path(ledger_path)

    with dispatch_gate._ledger_lock(ledger_path):
        assert lock_path == fake_home / "nested" / "dispatch-ledger.lock"
        assert lock_path.is_file()


def test_measure_model_clears_a_stale_mismatch_warning_when_model_matches(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    ledger_path = Path(gate.config.ledger_path)
    entries = _ledger_entries(tmp_path)
    entries[-1]["warnings"] = ["MODEL_MISMATCH"]
    ledger_path.write_text(
        "".join(json.dumps(entry) + "\n" for entry in entries),
        encoding="utf-8",
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is True
    entry = _ledger_entries(tmp_path)[-1]
    assert "warnings" not in entry


def test_append_ledger_entry_rejects_allow_rows(tmp_path: Path) -> None:
    gate = _gate(tmp_path, now=1_000)

    with pytest.raises(ValueError, match="DENY entries only"):
        gate.append_ledger_entry({"decision": "ALLOW"})


def test_measure_model_leaves_mark_when_the_line_is_absent(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    actual = json.dumps(
        {"cwd": str(tmp_path / "worker"), "message": {"model": "future-model"}}
    )
    record.write_text(actual + "\n", encoding="utf-8")

    measured = gate.measure_model(
        "job-marked", record, json.dumps({"message": {"model": "other-model"}})
    )

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_MISSING
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["model_status"] == "needs measurement"
    assert entry["model_measured"] is None


def test_measure_model_records_a_declared_measured_mismatch(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps(
        {"cwd": str(tmp_path / "worker"), "message": {"model": "different-model"}}
    )
    record.write_text(present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is True
    assert measured.warnings == (ReasonCode.MODEL_MISMATCH,)
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["model_measured"] == "different-model"
    assert entry["model_verified"] is False
    assert entry["model_mismatch"] is True
    assert "model_status" not in entry


def test_cli_measure_model_verifies_the_session_record_line(
    tmp_path: Path,
    monkeypatch,
    capsys,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_measure_model_test")
    monkeypatch.setenv("HOME", str(tmp_path / "home"))

    assert script["main"](
        [
            "--ledger",
            str(gate.config.ledger_path),
            "measure-model",
            "--dispatch-id",
            "job-marked",
            "--session-record",
            str(record),
            "--model-line",
            present,
        ]
    ) == 0
    output = capsys.readouterr().out
    assert '"model_status":"measured"' in output
    assert "model_status" not in _ledger_entries(tmp_path)[-1]


def test_measure_model_rejects_a_record_outside_the_session_root(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = tmp_path / "outside.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_OUTSIDE_ROOT
    assert _ledger_entries(tmp_path)[-1]["model_status"] == "needs measurement"


@pytest.mark.skipif(os.name == "nt", reason="symlink creation may require elevation")
def test_measure_model_rejects_a_symlink_resolving_outside_the_session_root(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    session_root = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"])
    outside = tmp_path / "outside.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    outside.write_text(present + "\n", encoding="utf-8")
    record = session_root / "linked.jsonl"
    record.symlink_to(outside)

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_OUTSIDE_ROOT


def test_measure_model_rejects_a_record_older_than_dispatch(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "old.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")
    os.utime(record, (900, 900))

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_STALE


def test_measure_model_rejects_an_oversized_record(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "large.jsonl"
    record.write_bytes(b"x" * (dispatch_gate.MODEL_SESSION_MAX_BYTES + 1))

    measured = gate.measure_model("job-marked", record, "x")

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_TOO_LARGE


def test_measure_model_rejects_a_record_from_another_worktree(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "other.jsonl"
    present = json.dumps(
        {"cwd": str(tmp_path / "other-worker"), "model": "future-model"}
    )
    record.write_text(present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_UNBOUND


def test_measure_model_rejects_a_mismatched_session_identity(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    ledger_path = Path(gate.config.ledger_path)
    entries = _ledger_entries(tmp_path)
    entries[-1]["agent_session_id"] = "sess-A"
    ledger_path.write_text(
        "".join(json.dumps(entry) + "\n" for entry in entries),
        encoding="utf-8",
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    session_meta = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-B", "cwd": str(tmp_path / "worker")},
        }
    )
    present = json.dumps({"model": "future-model"})
    record.write_text(session_meta + "\n" + present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_UNBOUND


def test_measure_model_ignores_nested_worktree_context(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    session_meta = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-B", "cwd": str(tmp_path / "other-worker")},
        }
    )
    nested = json.dumps(
        {"type": "exec_command_begin", "cwd": str(tmp_path / "worker")}
    )
    present = json.dumps({"model": "future-model"})
    record.write_text(
        session_meta + "\n" + nested + "\n" + present + "\n", encoding="utf-8"
    )

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_UNBOUND


def test_measure_model_binds_to_the_first_session_identity(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    ledger_path = Path(gate.config.ledger_path)
    entries = _ledger_entries(tmp_path)
    entries[-1]["agent_session_id"] = "sess-A"
    ledger_path.write_text(
        "".join(json.dumps(entry) + "\n" for entry in entries),
        encoding="utf-8",
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    first = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-B", "cwd": str(tmp_path / "worker")},
        }
    )
    later = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-A", "cwd": str(tmp_path / "worker")},
        }
    )
    present = json.dumps({"model": "future-model"})
    record.write_text("\n".join((first, later, present)) + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_UNBOUND


def test_measure_model_rejects_a_record_with_an_older_session_start(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    session_meta = json.dumps(
        {
            "type": "session_meta",
            "payload": {
                "id": "sess-old",
                "cwd": str(tmp_path / "worker"),
                "timestamp": 900,
            },
        }
    )
    present = json.dumps({"model": "future-model"})
    record.write_text(session_meta + "\n" + present + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, present)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_STALE


def test_measure_model_uses_dispatch_start_before_registration_timestamp(
    tmp_path: Path,
    monkeypatch,
) -> None:
    session_root = tmp_path / "session-root"
    session_root.mkdir()
    monkeypatch.setenv("DISPATCH_MODEL_SESSION_ROOTS", str(session_root))
    policy = _tier_policy_v2(tmp_path, caps={})
    timestamps = iter((1_000, 1_000, 1_100))
    clock = lambda: next(timestamps, 1_100)
    gate = _gate(
        tmp_path,
        clock=clock,
        tier_policy_path=policy,
    )
    contract = _contract(tmp_path, "session started before registration row")
    checked = gate.check(
        DispatchRequest(
            runtime="codex",
            model="future-model",
            contract_path=contract,
            est_input_chars=1_000,
            n_agents=1,
        )
    )
    assert checked.allow is True
    registered = gate.register_job(
        "job-between-timestamps",
        lambda job_id: job_id == "job-between-timestamps",
        declared_model="future-model",
        measured_model="future-model",
    )
    assert registered.allow is True
    worktree = tmp_path / "worker"
    worktree.mkdir()
    entries = _ledger_entries(tmp_path)
    entries[-1]["worktree_path"] = str(worktree)
    gate.config.ledger_path.write_text(
        "".join(json.dumps(entry) + "\n" for entry in entries),
        encoding="utf-8",
    )
    present = json.dumps(
        {
            "type": "session_meta",
            "payload": {
                "id": "sess-between-timestamps",
                "cwd": str(worktree),
                "timestamp": 1_050,
            },
        }
    )
    record = session_root / "session.jsonl"
    evidence = json.dumps({"model": "future-model"})
    record.write_text(present + "\n" + evidence + "\n")

    measured = gate.measure_model("job-between-timestamps", record, evidence)

    assert measured.allow is True
    assert _ledger_entries(tmp_path)[-1]["dispatch_started_ts"] == 1_000


def test_measure_model_marks_any_other_model_in_the_record_as_a_mismatch(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "session.jsonl"
    first = json.dumps(
        {
            "type": "turn_context",
            "payload": {"cwd": str(tmp_path / "worker"), "model": "future-model"},
        }
    )
    second = json.dumps(
        {"type": "turn_context", "payload": {"model": "other-model"}}
    )
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-marked", "cwd": str(tmp_path / "worker")},
        }
    )
    record.write_text(session + "\n" + first + "\n" + second + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, first)

    assert measured.allow is True
    assert measured.warnings == (ReasonCode.MODEL_MISMATCH,)
    entry = _ledger_entries(tmp_path)[-1]
    assert entry["model_measured"] == "future-model"
    assert entry["model_verified"] is False
    assert entry["model_mismatch"] is True


def test_measure_model_reads_claude_main_message_model_only(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "claude-haiku-4-5-20251001"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="claude",
        model=declared,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "claude.jsonl"
    cwd = str(tmp_path / "worker")
    first = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "cwd": cwd,
            "isSidechain": False,
            "message": {
                "id": "msg-turn-1",
                "role": "assistant",
                "model": declared,
                "content": [{"type": "tool_use", "input": {"model": "haiku"}}],
            },
        }
    )
    alias = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "isSidechain": False,
            "message": {
                "id": "msg-turn-1",
                "role": "assistant",
                "model": "claude-haiku-4-5",
            },
        }
    )
    sidechain = json.dumps(
        {
            "type": "assistant",
            "cwd": cwd,
            "isSidechain": True,
            "message": {"role": "assistant", "model": "other-sidechain-model"},
        }
    )
    attachment = json.dumps({"type": "tool_result", "model": "attachment-model"})
    record.write_text("\n".join((first, alias, sidechain, attachment)) + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, first)

    assert measured.allow is True
    assert measured.warnings == ()


def test_measure_model_ignores_sidechain_context_without_session_meta(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "claude-haiku-4-5-20251001"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="claude",
        model=declared,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "claude.jsonl"
    main_line = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "cwd": str(tmp_path / "other-worker"),
            "message": {
                "id": "msg-main",
                "role": "assistant",
                "model": declared,
            },
        }
    )
    sidechain_line = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "isSidechain": True,
            "cwd": str(tmp_path / "worker"),
            "message": {
                "id": "msg-sidechain",
                "role": "assistant",
                "model": "claude-sidechain",
            },
        }
    )
    record.write_text(main_line + "\n" + sidechain_line + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, main_line)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_UNBOUND


def test_measure_model_uses_pre_dispatch_claude_user_event_timestamp(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "claude-haiku-4-5-20251001"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="claude",
        model=declared,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "claude.jsonl"
    cwd = str(tmp_path / "worker")
    user_line = json.dumps(
        {
            "type": "user",
            "timestamp": 900,
            "cwd": cwd,
        }
    )
    assistant_line = json.dumps(
        {
            "type": "assistant",
            "timestamp": 1_100,
            "sessionId": "session-redacted",
            "cwd": cwd,
            "message": {
                "id": "msg-main",
                "role": "assistant",
                "model": declared,
            },
        }
    )
    record.write_text(user_line + "\n" + assistant_line + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, assistant_line)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_STALE


def test_measure_model_requires_a_same_turn_claude_alias(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "claude-haiku-4-5-20251001"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="claude",
        model=declared,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "claude.jsonl"
    cwd = str(tmp_path / "worker")
    first = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "cwd": cwd,
            "message": {
                "id": "msg-turn-1",
                "role": "assistant",
                "model": declared,
            },
        }
    )
    other_turn = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "message": {
                "id": "msg-turn-2",
                "role": "assistant",
                "model": "claude-haiku-4-5",
            },
        }
    )
    record.write_text(first + "\n" + other_turn + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, first)

    assert measured.allow is True
    assert measured.warnings == (ReasonCode.MODEL_MISMATCH,)


def test_measure_model_reads_codex_session_and_turn_context_models(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "gpt-5.6-luna"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="codex",
        model=declared,
        model_needs_measurement=True,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "codex.jsonl"
    cwd = str(tmp_path / "worker")
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-codex", "cwd": cwd, "model": declared},
        }
    )
    turn = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": declared, "turn_id": "turn-redacted"},
        }
    )
    response = json.dumps(
        {
            "type": "response_item",
            "payload": {"type": "message", "role": "assistant", "model": "tool-model"},
        }
    )
    record.write_text("\n".join((session, turn, response)) + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, turn)

    assert measured.allow is True
    assert measured.warnings == ()


def test_measure_model_reads_codex_payload_turn_id_for_same_turn_alias(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "gpt-5.6-luna-20261114"
    alias = "gpt-5.6-luna"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="codex",
        model=declared,
        model_needs_measurement=True,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "codex.jsonl"
    cwd = str(tmp_path / "worker")
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-codex", "cwd": cwd},
        }
    )
    dated = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": declared, "turn_id": "turn-1"},
        }
    )
    undated = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": alias, "turn_id": "turn-1"},
        }
    )
    record.write_text(
        "\n".join((session, dated, undated)) + "\n",
        encoding="utf-8",
    )

    measured = gate.measure_model("job-marked", record, undated)

    assert measured.allow is True
    assert measured.warnings == ()


def test_measure_model_rejects_codex_response_only_model_evidence(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "gpt-5.6-luna"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="codex",
        model=declared,
        model_needs_measurement=True,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "codex.jsonl"
    cwd = str(tmp_path / "worker")
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-codex", "cwd": cwd},
        }
    )
    response = json.dumps(
        {
            "type": "response_item",
            "payload": {"type": "message", "role": "assistant", "model": declared},
        }
    )
    record.write_text(session + "\n" + response + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, response)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_INVALID


def test_measure_model_rejects_two_dated_ids_in_one_claude_turn(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "claude-example-20260101"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="claude",
        model=declared,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "claude.jsonl"
    cwd = str(tmp_path / "worker")
    first = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "cwd": cwd,
            "message": {
                "id": "msg-turn-1",
                "role": "assistant",
                "model": declared,
            },
        }
    )
    other = json.dumps(
        {
            "type": "assistant",
            "sessionId": "session-redacted",
            "message": {
                "id": "msg-turn-1",
                "role": "assistant",
                "model": "claude-example-20260201",
            },
        }
    )
    record.write_text(first + "\n" + other + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, first)

    assert measured.allow is True
    assert measured.warnings == (ReasonCode.MODEL_MISMATCH,)
    assert _ledger_entries(tmp_path)[-1]["model_mismatch"] is True


def test_agy_directory_fallback_rejects_conflicting_session_context(
    tmp_path: Path,
) -> None:
    session_root = tmp_path / "agy"
    record = session_root / "sess-A" / "transcript.jsonl"
    record.parent.mkdir(parents=True)
    record.write_text("{}\n", encoding="utf-8")
    record_text = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-B", "cwd": str(tmp_path / "other")},
        }
    )
    target = {"runtime": "agy"}
    placement = {
        "agent_session_id": "sess-A",
        "worktree_path": str(tmp_path / "worker"),
    }

    assert dispatch_gate._record_belongs_to_dispatch(
        target,
        placement,
        record,
        record_text,
        {"agy": (session_root,)},
    ) is False


def test_measure_model_rejects_a_parent_traversal_record_path(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    session_root = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"])
    record = tmp_path / "outside-dotdot.jsonl"
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    record.write_text(present + "\n", encoding="utf-8")

    measured = gate.measure_model(
        "job-marked", session_root / ".." / record.name, present
    )

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_OUTSIDE_ROOT


@skip_windows_exec_surface
def test_cli_model_probe_separates_no_command_from_a_failed_one(
    tmp_path: Path,
) -> None:
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_test")
    measure = script["_measure_worker_model"]

    assert measure(None) == (None, False)
    assert measure("echo claude-haiku-4-5") == ("claude-haiku-4-5", False)
    assert measure("printf 'noise\nclaude-haiku-4-5\n'") == (
        "claude-haiku-4-5",
        False,
    )
    assert measure("exit 3") == (None, True)
    assert measure("true") == (None, True)


def _gate(
    tmp_path: Path,
    now: float | None = None,
    clock: _MutableClock | None = None,
    known_roots_path: Path | None = None,
    tier_policy_path: Path | None = None,
) -> DispatchGate:
    return DispatchGate(
        DispatchGateConfig(
            ledger_path=tmp_path / "ledger.jsonl",
            ticket_dir=tmp_path / "dispatch-tickets",
            known_roots_path=known_roots_path or tmp_path / "missing-known-roots.json",
            tier_policy_path=tier_policy_path or _tier_policy(tmp_path),
        ),
        clock=clock or (lambda: now if now is not None else 1_000),
    )


def _set_fake_home(monkeypatch, fake_home: Path) -> None:
    monkeypatch.setattr(Path, "home", lambda: fake_home)
    monkeypatch.setenv("HOME", str(fake_home))
    monkeypatch.setenv("USERPROFILE", str(fake_home))


def _tier_policy(tmp_path: Path, unknown_model: str = "deny") -> Path:
    policy = tmp_path / "model-tier-policy.json"
    policy.write_text(
        json.dumps(
            {
                "version": 1,
                "worker_allowed": ["gpt-5.6-luna"],
                "worker_denied_tiers": ["gpt-5.6-sol"],
                "unknown_model": unknown_model,
            },
            sort_keys=True,
        )
        + "\n",
        encoding="utf-8",
    )
    return policy


def _tier_policy_v2(
    tmp_path: Path,
    caps: dict | None = None,
    window_seconds: int = 86_400,
    name: str = "model-tier-policy-v2.json",
    runtimes: list[str] | None = None,
) -> Path:
    policy = tmp_path / name
    payload: dict[str, object] = {
        "version": 2,
        "tiers": {
            "top": ["gpt-5.6-sol", "claude-opus-5"],
            "efficient": ["gpt-5.6-luna", "claude-haiku-4-5"],
        },
        "fanout_caps": caps if caps is not None else {"top": 1, "unknown": 1},
        "window_seconds": window_seconds,
    }
    if runtimes is not None:
        payload["runtimes"] = runtimes
    policy.write_text(
        json.dumps(payload, sort_keys=True)
        + "\n",
        encoding="utf-8",
    )
    return policy


def _contract(tmp_path: Path, content: str) -> Path:
    contract = tmp_path / f"{abs(hash(content))}.md"
    contract.write_text(content, encoding="utf-8")
    return contract


def _dispatch_contract(tmp_path: Path, runtime: str) -> Path:
    payload = {
        "job_id": "u5-ticket-impl-mogui-20260723",
        "runtime": runtime,
        "workspace": "/Users/dev/workspace/example-product",
        "repo": "/Users/dev/projects/mogui-ADE-orchestrator",
        "objective": "Implement U5 dispatch gate ticket issuance",
        "scope": {
            "include": [
                "src/master_runtime/core/dispatch_gate.py",
                "scripts/dispatch-gate",
            ],
            "exclude": [
                "example-ops dispatch-gate-warn.sh consumption",
                "git commit",
                "git push",
            ],
        },
        "acceptance": [
            "ALLOW check writes a dispatch ticket",
            "DENY check does not write a dispatch ticket",
            "ticket directory is created automatically",
        ],
    }
    contract = tmp_path / "u5-ticket-impl-mogui-20260723.contract.json"
    contract.write_text(
        json.dumps(payload, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    return contract


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _ledger_entries(tmp_path: Path) -> list[dict[str, object]]:
    ledger = tmp_path / "ledger.jsonl"
    return [
        json.loads(line)
        for line in ledger.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]


def _script() -> Path:
    return Path(__file__).resolve().parents[1] / "scripts" / "dispatch-gate"


@skip_windows_exec_surface
def test_cli_invalid_state_dir_prints_one_line_without_traceback() -> None:
    env = os.environ.copy()
    env["MOGUI_STATE_DIR"] = "relative/state"
    env.pop("DISPATCH_GATE_LEDGER", None)
    result = subprocess.run(
        [sys.executable, str(_script()), "report"],
        check=False,
        capture_output=True,
        text=True,
        env=env,
    )

    assert result.returncode == 1
    assert "Traceback" not in result.stderr
    assert result.stderr.strip() == (
        "MOGUI_STATE_DIR must be an absolute path to an existing directory: relative/state"
    )


def _finish_holder(holder) -> None:
    if holder.poll() is not None:
        return
    if holder.stdin is not None:
        try:
            holder.stdin.write("release")
            holder.stdin.flush()
        except (BrokenPipeError, OSError):
            pass
    try:
        holder.wait(timeout=2)
    except subprocess.TimeoutExpired:
        holder.kill()
        holder.wait(timeout=2)


def test_probe_contract_exit_code_zero_and_job_id_in_stdout(monkeypatch) -> None:
    """The probe helper enforces both exit status and stdout evidence."""
    script = runpy.run_path(str(_script()), run_name="dispatch_gate_probe_test")
    cases = [
        (0, "", "job-123", False),
        # A filename-only stdout containing the id is accepted by the helper,
        # but does not prove that the artifact contents were read.
        (0, "/artifact/job-456.log", "job-456", True),
        (1, "job-789", "job-789", False),
        (0, "processed job-abc-123", "job-abc-123", True),
    ]

    for returncode, stdout, job_id, expected in cases:
        monkeypatch.setattr(
            subprocess,
            "run",
            lambda *args, _returncode=returncode, _stdout=stdout, **kwargs: subprocess.CompletedProcess(
                args[0], _returncode, stdout=_stdout, stderr=""
            ),
        )
        assert script["_probe_contains_job_id"]("probe", job_id) is expected


def test_public_probe_docs_state_exit_and_stdout_requirements() -> None:
    repo_root = _script().parents[1]
    requirements = {
        "docs/public/delegation-and-review.md": re.compile(
            r"probe must exit with status 0 and print the job id in\s+stdout"
        ),
        "docs/public/reference.md": re.compile(
            r"probe exits 0 and confirms the job id appears in stdout"
        ),
    }
    for relative_path, requirement in requirements.items():
        text = (repo_root / relative_path).read_text(encoding="utf-8")
        assert requirement.search(text)

        # A future edit that removes the requirement must make this regression
        # fail, even if unrelated prose still contains "stdout" or "job id".
        requirement_removed = requirement.sub("", text, count=1)
        assert not requirement.search(requirement_removed)


def test_default_ledger_path_matches_timeline_and_worker_wait_doc(
    tmp_path: Path, monkeypatch
) -> None:
    """Without DISPATCH_GATE_LEDGER, the gate's default must be the same file
    worker-wait.md documents (~/.mogui/dispatch-ledger.jsonl) and the same
    file dispatch_timeline reads, or a direct `dispatch-gate register` run
    silently writes a dispatch that worker-wait never sees."""
    monkeypatch.delenv("DISPATCH_GATE_LEDGER", raising=False)
    monkeypatch.setattr(Path, "home", lambda: tmp_path)
    assert dispatch_gate._default_ledger_path() == dispatch_timeline.default_ledger_path()
    assert dispatch_gate._default_ledger_path() == tmp_path / ".mogui" / "dispatch-ledger.jsonl"


@pytest.mark.skipif(
    not hasattr(os, "mkfifo"),
    reason="FIFO files are unavailable on this platform",
)
def test_measure_model_rejects_a_non_regular_session_record(
    tmp_path: Path,
    monkeypatch,
) -> None:
    gate = _marked_registration(tmp_path, monkeypatch)
    session_root = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"])
    record = session_root / "session.fifo"
    os.mkfifo(record)
    present = json.dumps({"cwd": str(tmp_path / "worker"), "model": "future-model"})
    finished = threading.Event()
    result = []

    def measure() -> None:
        result.append(gate.measure_model("job-marked", record, present))
        finished.set()

    worker = threading.Thread(target=measure, daemon=True)
    worker.start()

    assert finished.wait(1)
    assert result[0].allow is False
    assert result[0].reason == ReasonCode.MODEL_EVIDENCE_INVALID


def test_measure_model_groups_interleaved_codex_turns(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "gpt-5.6-luna-20261114"
    alias = "gpt-5.6-luna"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="codex",
        model=declared,
        model_needs_measurement=True,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "codex.jsonl"
    cwd = str(tmp_path / "worker")
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-codex", "cwd": cwd},
        }
    )
    turn_a_dated = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": declared, "turn_id": "turn-a"},
        }
    )
    turn_b = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": declared, "turn_id": "turn-b"},
        }
    )
    turn_a_alias = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": alias, "turn_id": "turn-a"},
        }
    )
    record.write_text(
        "\n".join((session, turn_a_dated, turn_b, turn_a_alias)) + "\n",
        encoding="utf-8",
    )

    measured = gate.measure_model("job-marked", record, turn_a_alias)

    assert measured.allow is True
    assert measured.warnings == ()


def test_measure_model_scopes_codex_alias_to_the_evidence_turn(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "gpt-5.6-luna-20261114"
    alias = "gpt-5.6-luna"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="codex",
        model=declared,
        model_needs_measurement=True,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "codex.jsonl"
    cwd = str(tmp_path / "worker")
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-codex", "cwd": cwd},
        }
    )
    paired_dated = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": declared, "turn_id": "turn-1"},
        }
    )
    paired_alias = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": alias, "turn_id": "turn-1"},
        }
    )
    alias_only = json.dumps(
        {
            "type": "turn_context",
            "payload": {"model": alias, "turn_id": "turn-2"},
        }
    )
    record.write_text(
        "\n".join((session, paired_dated, paired_alias, alias_only)) + "\n",
        encoding="utf-8",
    )

    measured = gate.measure_model("job-marked", record, alias_only)

    assert measured.allow is True
    assert measured.warnings == (ReasonCode.MODEL_MISMATCH,)
    assert _ledger_entries(tmp_path)[-1]["model_verified"] is False


def test_measure_model_rejects_array_evidence_lines(
    tmp_path: Path,
    monkeypatch,
) -> None:
    declared = "future-model"
    gate = _marked_registration(
        tmp_path,
        monkeypatch,
        runtime="codex",
        model=declared,
    )
    record = Path(os.environ["DISPATCH_MODEL_SESSION_ROOTS"]) / "codex.jsonl"
    cwd = str(tmp_path / "worker")
    session = json.dumps(
        {
            "type": "session_meta",
            "payload": {"id": "sess-codex", "cwd": cwd},
        }
    )
    evidence = json.dumps([{"model": declared}])
    record.write_text(session + "\n" + evidence + "\n", encoding="utf-8")

    measured = gate.measure_model("job-marked", record, evidence)

    assert measured.allow is False
    assert measured.reason == ReasonCode.MODEL_EVIDENCE_INVALID


def _wave1_gate(tmp_path: Path, caps: dict | None = None) -> DispatchGate:
    policy = _tier_policy_v2(
        tmp_path,
        caps=caps or {"top": 5, "efficient": 5},
        runtimes=["claude", "codex"],
    )
    return _gate(tmp_path, tier_policy_path=policy)


def _wave1_request(contract: Path, runtime: str = "codex", model: str = "gpt-5.6-luna", n: int = 1):
    return DispatchRequest(
        runtime=runtime,
        model=model,
        contract_path=contract,
        est_input_chars=100,
        n_agents=n,
    )


@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="the ledger and ticket locks are no-ops without fcntl (win32), so concurrent checks do not serialise",
)
def test_concurrent_checks_cannot_both_pass_a_fanout_cap_of_one(tmp_path: Path) -> None:
    # BUG-01: the cap read and the ledger append must be one critical section.
    policy = _tier_policy_v2(tmp_path, caps={"top": 1, "unknown": 1}, runtimes=["claude"])
    config = _gate(tmp_path, tier_policy_path=policy).config

    class SlowReadGate(DispatchGate):
        def _tier_window_agents(self, tier, policy):
            used = super()._tier_window_agents(tier, policy)
            time.sleep(0.3)  # widen the window between the read and the append
            return used

    for attempt in range(3):
        ledger = Path(config.ledger_path)
        ledger.unlink(missing_ok=True)
        contracts = [_contract(tmp_path, f"race {attempt} {i}") for i in (0, 1)]
        results: list[GateDecision] = []

        def worker(contract: Path) -> None:
            gate = SlowReadGate(config, clock=lambda: 1_000)
            results.append(
                gate.check(_wave1_request(contract, "claude", "claude-opus-5"))
            )

        threads = [threading.Thread(target=worker, args=(c,)) for c in contracts]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=30)

        allows = [r for r in results if r.allow]
        denies = [r for r in results if not r.allow]
        assert len(results) == 2
        assert len(allows) == 1
        assert denies[0].reason == ReasonCode.TIER_FANOUT_CAP
        rows = [json.loads(line) for line in ledger.read_text().splitlines()]
        assert sum(1 for row in rows if row["decision"] == "ALLOW") == 1


def test_check_denies_with_a_structured_reason_when_the_ledger_has_a_torn_row(
    tmp_path: Path,
) -> None:
    # BUG-05: a half-written trailing row must not escape as JSONDecodeError.
    gate = _wave1_gate(tmp_path)
    ledger = Path(gate.config.ledger_path)
    torn = '{"decision":"ALLOW","ts":1}\n{"decision":"ALLOW","trun'
    ledger.write_text(torn, encoding="utf-8")

    decision = gate.check(_wave1_request(_contract(tmp_path, "torn"), "claude", "claude-opus-5"))

    assert decision.allow is False
    assert decision.reason == ReasonCode.LEDGER_CORRUPT
    assert ledger.read_text() == torn  # nothing appended after the torn row


@pytest.mark.skipif(
    dispatch_gate.fcntl is None,
    reason="the ledger lock is a no-op without fcntl (win32), so a dry-run check cannot wait on an append",
)
def test_dry_run_check_waits_for_an_append_in_progress_instead_of_reading_a_torn_row(
    tmp_path: Path,
) -> None:
    # Round 2: a record=False check must read under the ledger lock too.
    gate = _wave1_gate(tmp_path)
    ledger = Path(gate.config.ledger_path)
    request = _wave1_request(_contract(tmp_path, "dry"), "claude", "claude-opus-5")
    half_written = threading.Event()
    release = threading.Event()
    results: list[GateDecision] = []

    def appender() -> None:
        row = json.dumps({"decision": "ALLOW", "ts": 1}) + "\n"
        with dispatch_gate._ledger_lock(ledger):
            with ledger.open("a", encoding="utf-8") as stream:
                stream.write(row[:10])
                stream.flush()
                half_written.set()
                release.wait(5)
                stream.write(row[10:])

    writer = threading.Thread(target=appender)
    writer.start()
    assert half_written.wait(5)
    reader = threading.Thread(
        target=lambda: results.append(gate.check(request, record=False))
    )
    reader.start()
    reader.join(timeout=0.5)
    still_waiting = reader.is_alive()
    release.set()
    writer.join(timeout=5)
    reader.join(timeout=5)

    assert still_waiting
    assert results[0].reason != ReasonCode.LEDGER_CORRUPT
    assert results[0].allow is True


def test_register_for_one_runtime_does_not_consume_another_runtimes_allow(
    tmp_path: Path,
) -> None:
    # BUG-02
    gate = _wave1_gate(tmp_path)
    contract = _contract(tmp_path, "two runtimes")
    codex = gate.check(_wave1_request(contract, "codex"))
    claude = gate.check(_wave1_request(contract, "claude", "claude-opus-5"))
    sha = codex.contract_sha
    assert codex.allow and claude.allow

    first = gate.register_job("j-codex", lambda _: True, contract_sha=sha, runtime="codex")
    second = gate.register_job("j-claude", lambda _: True, contract_sha=sha, runtime="claude")
    third = gate.register_job("j-codex-2", lambda _: True, contract_sha=sha, runtime="codex")

    assert first.allow and second.allow
    assert third.allow is False
    assert third.reason == ReasonCode.NO_MATCHING_TICKET


def test_register_without_contract_sha_removes_the_selected_ticket(tmp_path: Path) -> None:
    # BUG-03
    gate = _wave1_gate(tmp_path)
    assert gate.check(_wave1_request(_contract(tmp_path, "first"))).allow
    assert gate.register_job("j1", lambda _: True).allow
    assert list(Path(gate.config.ticket_dir).glob("*.json")) == []

    assert gate.check(_wave1_request(_contract(tmp_path, "second"))).allow
    second = gate.register_job("j2", lambda _: True)

    assert second.allow is True


def test_check_for_two_agents_allows_two_registrations(tmp_path: Path) -> None:
    # BUG-04
    gate = _wave1_gate(tmp_path)
    decision = gate.check(_wave1_request(_contract(tmp_path, "pair"), n=2))
    sha = decision.contract_sha

    first = gate.register_job("j1", lambda _: True, contract_sha=sha, runtime="codex")
    second = gate.register_job("j2", lambda _: True, contract_sha=sha, runtime="codex")
    third = gate.register_job("j3", lambda _: True, contract_sha=sha, runtime="codex")

    assert first.allow and second.allow
    assert third.allow is False
    assert third.reason == ReasonCode.NO_MATCHING_TICKET
    assert list(Path(gate.config.ticket_dir).glob("*.json")) == []


def test_register_denies_a_duplicate_job_id(tmp_path: Path) -> None:
    # BUG-06
    gate = _wave1_gate(tmp_path)
    contract = _contract(tmp_path, "dup")
    first_check = gate.check(_wave1_request(contract))
    gate.check(_wave1_request(contract))
    sha = first_check.contract_sha

    first = gate.register_job("dup", lambda _: True, contract_sha=sha, runtime="codex")
    second = gate.register_job("dup", lambda _: True, contract_sha=sha, runtime="codex")
    settled = gate.settle_usage("dup", {"source": "test", "total_tokens": 1})

    assert first.allow is True
    assert second.allow is False
    assert second.reason == ReasonCode.DUPLICATE_JOB_ID
    assert settled.allow is True
    rows = [e for e in gate.ledger_entries() if e.get("job_id") == "dup"]
    assert [bool(e.get("token_usage_settled")) for e in rows] == [True]


def test_default_ledger_path_env_override_wins(tmp_path: Path, monkeypatch) -> None:
    override = tmp_path / "custom-ledger.jsonl"
    monkeypatch.setenv("DISPATCH_GATE_LEDGER", str(override))
    assert dispatch_gate._default_ledger_path() == override


def test_watchdog_predicate_with_no_matching_line_never_uses_mtime(tmp_path: Path) -> None:
    log = tmp_path / "worker.log"
    log.write_text("noise\nmore noise\n", encoding="utf-8")
    os.utime(log, (999, 999))

    decision = check_stall(
        log,
        max_idle_seconds=360,
        progress_predicate=lambda line: None,
        now=1_000,
    )

    assert decision.status == StallStatus.MISSING
    assert decision.reason == "NO_PROGRESS_LINE"
    assert decision.last_progress_at is None
