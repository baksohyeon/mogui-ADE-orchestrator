from __future__ import annotations

from windows_exec_surface import skip_windows_exec_surface
import json
import os
import subprocess
from pathlib import Path

import pytest

from master_runtime.core.acceptance.process import (
    NOT_FOUND_RETURNCODE,
    PERMISSION_DENIED_RETURNCODE,
    ProbeFailed,
    ProcessResult,
)
from master_runtime.core.bootstrap import (
    BootstrapConfig,
    BootstrapError,
    _default_ancestor_probe,
    _default_cwd_probe,
    _default_process_probe,
    _detect_dual_instances,
    bootstrap,
)
from master_runtime.core.paths import repository_root


ROLE_STATE_BLOCK = """```
Current Role: Reference Implementation
Role Lock: ENABLED
Frozen: all other roles
Unlock: explicit user instruction only
```"""


def test_relative_bootstrap_files_use_explicit_repository_root(tmp_path: Path) -> None:
    checkout = tmp_path / "checkout"
    (checkout / "docs").mkdir(parents=True)
    (checkout / "docs" / "charter.md").write_text("# Checkout\n", encoding="utf-8")
    (checkout / "docs" / "handoff.md").write_text(
        "## Role State\n\n" + ROLE_STATE_BLOCK + "\n",
        encoding="utf-8",
    )

    result = bootstrap(
        BootstrapConfig(
            charter_path="docs/charter.md",
            handoff_path="docs/handoff.md",
            repo_root=checkout,
        ),
        process_probe=lambda: "",
        ancestor_probe=lambda: None,
    )

    assert result.role_state is not None
    assert result.l0_text == "# Checkout\n"


def test_relative_bootstrap_files_use_current_directory_without_root(
    tmp_path: Path, monkeypatch
) -> None:
    seat = tmp_path / "seat"
    checkout = tmp_path / "checkout"
    (seat / "docs").mkdir(parents=True)
    (checkout / "docs").mkdir(parents=True)
    (seat / "docs" / "charter.md").write_text("# Seat\n", encoding="utf-8")
    (seat / "docs" / "handoff.md").write_text(
        "## Role State\n\n" + ROLE_STATE_BLOCK + "\n",
        encoding="utf-8",
    )
    (checkout / "docs" / "charter.md").write_text("# Checkout\n", encoding="utf-8")
    (checkout / "docs" / "handoff.md").write_text("wrong checkout copy\n", encoding="utf-8")
    monkeypatch.chdir(seat)

    result = bootstrap(
        BootstrapConfig(
            charter_path="docs/charter.md",
            handoff_path="docs/handoff.md",
        ),
        process_probe=lambda: "",
        ancestor_probe=lambda: None,
    )

    assert result.role_state is not None
    assert result.l0_text == "# Seat\n"


@pytest.mark.skipif(os.name == "nt", reason="symlink creation may require elevation")
def test_explicit_repo_root_expands_and_resolves_symlink(
    tmp_path: Path, monkeypatch
) -> None:
    target = tmp_path / "checkout"
    target.mkdir()
    link = tmp_path / "checkout-link"
    link.symlink_to(target, target_is_directory=True)
    monkeypatch.setenv("HOME", str(tmp_path))

    assert repository_root("~/checkout-link") == target.resolve()


def _normalized_user_path(path: str) -> Path:
    candidate = Path(path)
    try:
        return candidate.expanduser()
    except RuntimeError:
        return candidate


def test_unresolvable_user_charter_path_raises_named_error() -> None:
    charter = "~user-that-does-not-exist/charter.md"
    with pytest.raises(
        BootstrapError,
        match=r"Charter missing: .*user-that-does-not-exist",
    ) as error:
        bootstrap(BootstrapConfig(charter_path=charter))
    prefix = "Charter missing: "
    assert str(error.value).startswith(prefix)
    assert Path(str(error.value)[len(prefix) :]) == _normalized_user_path(charter)


def test_unresolvable_user_handoff_path_reports_missing_warning(tmp_path: Path) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n")
    result = bootstrap(
        BootstrapConfig(
            charter_path=charter,
            handoff_path="~user-that-does-not-exist/handoff.md",
        ),
        process_probe=lambda: "",
        ancestor_probe=lambda: None,
    )

    assert result.warnings == ["HANDOFF_MISSING"]


def test_parses_role_state_from_handoff(tmp_path: Path, monkeypatch) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n\n- Architecture\n")
    handoff = _file(tmp_path, "handoff.md", "## Role State\n\n" + ROLE_STATE_BLOCK + "\n")
    isolated_seat = tmp_path / "isolated-seat"
    isolated_seat.mkdir()
    monkeypatch.setenv("MOGUI_SEAT_ROOT", str(isolated_seat))

    # Injected so this test exercises role-state parsing, not the ambient
    # system `ps`, whose exact dialect this test has no reason to depend on.
    result = bootstrap(
        BootstrapConfig(charter_path=charter, handoff_path=handoff),
        process_probe=lambda: "",
        ancestor_probe=lambda: None,
    )

    assert result.role_state is not None
    assert result.role_state.role == "Reference Implementation"
    assert result.role_state.lock_enabled is True
    assert result.role_state.frozen == "all other roles"
    assert result.role_state.unlock == "explicit user instruction only"
    assert result.l0_text == charter.read_text(encoding="utf-8")
    assert result.l1_text == handoff.read_text(encoding="utf-8")
    assert result.warnings == []


def test_rejects_unknown_role_from_handoff(tmp_path: Path) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n\n- Architecture\n")
    handoff = _file(
        tmp_path,
        "handoff.md",
        """```
Current Role: Wizard
Role Lock: ENABLED
Frozen: all other roles
Unlock: explicit user instruction only
```""",
    )

    with pytest.raises(BootstrapError, match="Unknown role"):
        bootstrap(BootstrapConfig(charter_path=charter, handoff_path=handoff))


def test_truncates_charter_to_budget_with_marker(tmp_path: Path) -> None:
    charter = _file(tmp_path, "charter.md", "0123456789" * 10)

    result = bootstrap(BootstrapConfig(charter_path=charter, budget_chars=40))

    assert len(result.l0_text) == 40
    assert result.l0_text.endswith("BOOTSTRAP_BUDGET_EXCEEDED]")
    assert result.l1_text == ""
    assert result.budget_used == 40
    assert "BUDGET_TRUNCATED:L0" in result.warnings


def test_missing_handoff_warns_and_returns_l0_only(tmp_path: Path, monkeypatch) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n")
    isolated_seat = tmp_path / "isolated-seat"
    isolated_seat.mkdir()
    monkeypatch.setenv("MOGUI_SEAT_ROOT", str(isolated_seat))

    # Injected for the same reason as test_parses_role_state_from_handoff above.
    result = bootstrap(
        BootstrapConfig(charter_path=charter, handoff_path=tmp_path / "missing.md"),
        process_probe=lambda: "",
        ancestor_probe=lambda: None,
    )

    assert result.role_state is None
    assert result.l0_text == "# Charter\n"
    assert result.l1_text == ""
    assert result.warnings == ["HANDOFF_MISSING"]


def test_detects_dual_instance_from_injected_ps_output(tmp_path: Path) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n")
    ps_output = """USER         PID  %CPU %MEM      VSZ    RSS   TT  STAT STARTED      TIME COMMAND
devuser    33196   0.0  0.0 410724800   2240 s003  S+    2:01PM   0:00.03 /bin/zsh /private/tmp/claude-501/0464cb11-aaaa-bbbb-cccc-dddddddddddd/scratchpad/drift-monitor.sh
devuser    48015   0.0  0.0 410724800   2240 s004  S+    2:02PM   0:00.01 /bin/zsh -lc printf 0464cb11-aaaa-bbbb-cccc-dddddddddddd
devuser    40309   0.0  0.1 410000000  12000 s001  S+    1:23PM   0:01.23 claude --dangerously-skip-permissions --resume 0464cb11-aaaa-bbbb-cccc-dddddddddddd
"""

    result = bootstrap(
        BootstrapConfig(
            charter_path=charter,
            session_id="0464cb11-aaaa-bbbb-cccc-dddddddddddd",
        ),
        process_probe=lambda: ps_output,
    )

    assert result.warnings == ["DUAL_INSTANCE:40309"]


def test_strict_lease_rejects_dual_instance(tmp_path: Path) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n")
    ps_output = "40309 claude --session-id session-abc\n"

    with pytest.raises(BootstrapError, match="DUAL_INSTANCE:40309"):
        bootstrap(
            BootstrapConfig(
                charter_path=charter,
                session_id="session-abc",
                strict_lease=True,
            ),
            process_probe=lambda: ps_output,
        )


def test_seat_peer_detected_by_cwd_match(tmp_path: Path) -> None:
    ps_output = "40400 claude --dangerously-skip-permissions\n"

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=lambda pid: str(tmp_path),
    )

    assert warnings == ["SEAT_PEER:40400"]


def test_seat_peer_not_flagged_for_other_cwd(tmp_path: Path) -> None:
    ps_output = "40400 claude --dangerously-skip-permissions\n"
    other = tmp_path / "elsewhere"
    other.mkdir()

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=lambda pid: str(other),
    )

    assert warnings == []


def test_seat_peer_excludes_claude_ancestor(tmp_path: Path) -> None:
    ps_output = "40400 claude --dangerously-skip-permissions\n"

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=lambda pid: str(tmp_path),
        ancestor_probe=lambda: 40400,
    )

    assert warnings == []


def test_seat_peer_detected_without_session_id(tmp_path: Path) -> None:
    ps_output = "40400 claude --dangerously-skip-permissions\n"

    warnings = _detect_dual_instances(
        None,
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=lambda pid: str(tmp_path),
    )

    assert warnings == ["SEAT_PEER:40400"]


def test_ancestor_with_session_id_in_argv_is_excluded(tmp_path: Path) -> None:
    ps_output = "40400 claude --resume session-abc\n"

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=lambda pid: str(tmp_path),
        ancestor_probe=lambda: 40400,
    )

    assert warnings == []

    bootstrap(
        BootstrapConfig(
            charter_path=_file(tmp_path, "charter.md", "# Charter\n"),
            session_id="session-abc",
            strict_lease=True,
            seat_root=tmp_path,
        ),
        process_probe=lambda: ps_output,
        cwd_probe=lambda pid: str(tmp_path),
        ancestor_probe=lambda: 40400,
    )


def test_dual_instance_unchanged_at_different_cwd(tmp_path: Path) -> None:
    ps_output = "40309 claude --session-id session-abc\n"
    other = tmp_path / "elsewhere"
    other.mkdir()

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=lambda pid: str(other),
    )

    assert warnings == ["DUAL_INSTANCE:40309"]


def test_strict_lease_rejects_seat_peer(tmp_path: Path) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n")
    ps_output = "40400 claude --dangerously-skip-permissions\n"

    with pytest.raises(BootstrapError, match="SEAT_PEER:40400"):
        bootstrap(
            BootstrapConfig(
                charter_path=charter,
                session_id="session-abc",
                strict_lease=True,
                seat_root=tmp_path,
            ),
            process_probe=lambda: ps_output,
            cwd_probe=lambda pid: str(tmp_path),
        )


def test_seat_peer_skips_pid_when_cwd_probe_raises(tmp_path: Path) -> None:
    ps_output = "40400 claude --dangerously-skip-permissions\n"

    def raising_cwd_probe(pid: int):
        raise OSError("cwd probe unavailable")

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        seat_root=tmp_path,
        cwd_probe=raising_cwd_probe,
    )

    assert warnings == []


def test_default_process_probe_raises_probe_failed_on_nonzero_exit(monkeypatch) -> None:
    def fake_run_process(argv, cwd):
        return ProcessResult(argv=tuple(argv), returncode=1, stderr="boom")

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    with pytest.raises(ProbeFailed) as excinfo:
        _default_process_probe()

    assert excinfo.value.probe_name == "ps"
    assert excinfo.value.returncode == 1
    assert excinfo.value.alert_line() == "[AUDIT-ALERT] ps: rc=1"


def test_detect_dual_instances_surfaces_ps_probe_failure_as_exact_alert() -> None:
    def failing_probe():
        raise ProbeFailed("ps", 127)

    warnings = _detect_dual_instances(None, failing_probe)

    assert warnings == ["[AUDIT-ALERT] ps: rc=127"]


def test_default_cwd_probe_raises_on_missing_binary(monkeypatch) -> None:
    def fake_run_process(argv, cwd):
        return ProcessResult(
            argv=tuple(argv), returncode=NOT_FOUND_RETURNCODE, stderr="no lsof"
        )

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    with pytest.raises(ProbeFailed) as excinfo:
        _default_cwd_probe(123)

    assert excinfo.value.alert_line() == "[AUDIT-ALERT] lsof: rc=127"


def test_default_cwd_probe_tolerates_a_routine_no_match(monkeypatch) -> None:
    # rc=1 with no output here means "nothing found for this pid", the
    # ordinary case for a candidate that already exited, not an infra
    # failure worth alerting on.
    def fake_run_process(argv, cwd):
        return ProcessResult(argv=tuple(argv), returncode=1, stdout="")

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    assert _default_cwd_probe(123) is None


def test_default_cwd_probe_raises_on_an_unexpected_nonzero_exit(monkeypatch) -> None:
    # Neither a match (0) nor lsof's routine no-match (1): a real lsof error,
    # not one of the two codes the old file-level denylist happened to name.
    def fake_run_process(argv, cwd):
        return ProcessResult(argv=tuple(argv), returncode=2, stderr="lsof: bad option")

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    with pytest.raises(ProbeFailed) as excinfo:
        _default_cwd_probe(123)

    assert excinfo.value.alert_line() == "[AUDIT-ALERT] lsof: rc=2"


def test_default_ancestor_probe_raises_on_missing_binary(monkeypatch) -> None:
    def fake_run_process(argv, cwd):
        return ProcessResult(
            argv=tuple(argv), returncode=NOT_FOUND_RETURNCODE, stderr="no ps", launched=False
        )

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    with pytest.raises(ProbeFailed) as excinfo:
        _default_ancestor_probe()

    assert excinfo.value.alert_line() == "[AUDIT-ALERT] ps: rc=127"


def test_default_ancestor_probe_raises_when_ps_is_not_executable(monkeypatch) -> None:
    def fake_run_process(argv, cwd):
        return ProcessResult(
            argv=tuple(argv),
            returncode=PERMISSION_DENIED_RETURNCODE,
            stderr="not executable",
            launched=False,
        )

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    with pytest.raises(ProbeFailed) as excinfo:
        _default_ancestor_probe()

    assert excinfo.value.alert_line() == "[AUDIT-ALERT] ps: rc=126"


def test_default_ancestor_probe_tolerates_an_ordinary_no_such_pid_exit(monkeypatch) -> None:
    def fake_run_process(argv, cwd):
        return ProcessResult(argv=tuple(argv), returncode=1, stderr="no such pid")

    monkeypatch.setattr("master_runtime.core.bootstrap.run_process", fake_run_process)

    assert _default_ancestor_probe() is None


def test_detect_dual_instances_surfaces_ancestor_probe_failure_as_exact_alert() -> None:
    def failing_ancestor_probe():
        raise ProbeFailed("ps", 124)

    warnings = _detect_dual_instances(
        None,
        lambda: "",
        ancestor_probe=failing_ancestor_probe,
    )

    assert warnings == ["[AUDIT-ALERT] ps: rc=124"]


def test_detect_dual_instances_surfaces_lsof_probe_failure_as_exact_alert() -> None:
    ps_output = "40400 claude --dangerously-skip-permissions\n"

    def failing_cwd_probe(pid: int):
        raise ProbeFailed("lsof", 124)

    warnings = _detect_dual_instances(
        "session-abc",
        lambda: ps_output,
        cwd_probe=failing_cwd_probe,
    )

    assert warnings == ["[AUDIT-ALERT] lsof: rc=124"]


@skip_windows_exec_surface
def test_mogui_seat_root_overrides_cwd_against_a_real_peer(
    tmp_path: Path, monkeypatch
) -> None:
    """The original hypothesis was a directory walk-up leaking an enclosing
    checkout's own files. Reproducing with a real decoy `claude` process
    showed the actual leak instead: with no explicit `seat_root`,
    `_detect_dual_instances` seats on `os.getcwd()`, so any other real
    `claude` process parked at that same cwd -- routine under Orca, where a
    worktree such as `<outer>/.orca/worktrees/<inner>` often holds more than
    one agent -- reports a false SEAT_PEER. Callers that cannot pass
    `seat_root` directly, such as the `master-bootstrap`/`master-recover`
    CLIs, have no seam for that until now: `MOGUI_SEAT_ROOT` (bootstrap.py's
    `_resolve_seat_root`, the same env var `mogui_log.py` already reads for
    the same "which directory is the seat" question) lets them opt out
    without changing the unset-var default.
    """
    outer = tmp_path / "outer"
    inner = outer / ".orca" / "worktrees" / "inner"
    inner.mkdir(parents=True)
    isolated_seat = tmp_path / "isolated-seat"
    charter = _file(tmp_path, "charter.md", "# Charter\n")

    # A real process, not a mock: argv[0] "claude" so `_is_claude_command`
    # matches, cwd `inner` so it collides with the worktree root exactly as
    # a sibling agent would. Sleeps 60s so the two process-discovery passes
    # below cannot outlast it and turn a real peer into a vanished one.
    decoy = subprocess.Popen(["claude", "60"], executable="/bin/sleep", cwd=str(inner))
    try:
        monkeypatch.chdir(inner)
        monkeypatch.delenv("MOGUI_SEAT_ROOT", raising=False)

        # Sanity: with no override, the live peer is flagged. This is the
        # measured production leak, not a mock standing in for it.
        result = bootstrap(BootstrapConfig(charter_path=charter))
        assert any(w.startswith("SEAT_PEER:") for w in result.warnings)

        # The fix: an explicit seat elsewhere is honored over the live cwd,
        # so the same real peer no longer matches.
        isolated_seat.mkdir()
        monkeypatch.setenv("MOGUI_SEAT_ROOT", str(isolated_seat))
        result = bootstrap(BootstrapConfig(charter_path=charter))
        assert result.warnings == []
    finally:
        decoy.terminate()
        decoy.wait(timeout=5)


@skip_windows_exec_surface
def test_cli_json_outputs_role_state(tmp_path: Path, monkeypatch) -> None:
    charter = _file(tmp_path, "charter.md", "# Charter\n")
    handoff = _file(tmp_path, "handoff.md", "## Role State\n\n" + ROLE_STATE_BLOCK + "\n")
    isolated_seat = tmp_path / "isolated-seat"
    isolated_seat.mkdir()
    monkeypatch.setenv("MOGUI_SEAT_ROOT", str(isolated_seat))

    result = subprocess.run(
        [
            str(_script()),
            "--charter",
            str(charter),
            "--handoff",
            str(handoff),
            "--json",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert payload["role_state"]["role"] == "Reference Implementation"
    assert payload["warnings"] == []


def _file(tmp_path: Path, name: str, text: str) -> Path:
    path = tmp_path / name
    path.write_text(text, encoding="utf-8")
    return path


def _script() -> Path:
    return Path(__file__).resolve().parent.parent / "scripts" / "master-bootstrap"
