from __future__ import annotations

from windows_exec_surface import skip_windows_exec_surface
import json
import os
import re
import runpy
import shlex
import subprocess
import tempfile
import time
import unittest
from datetime import datetime
from pathlib import Path
from typing import Optional, Sequence, Tuple
from unittest.mock import patch

import pytest

from master_runtime.core.acceptance.process import DEFAULT_PROCESS_TIMEOUT_SECONDS, ProcessResult
from master_runtime.core.bootstrap import RoleState
from master_runtime.core.recovery import RecoveryReport, RecoveryStep
from master_runtime.core.succession_boot import EXIT_DUPLICATES
from master_runtime.core.succession import (
    SPAWN_CLOSE_ERROR,
    SPAWN_KICKOFF_MISSING_BOOT_CARD,
    SPAWN_PLACEMENT_MISMATCH,
    PROBE_ABSENT,
    PROBE_FAILED,
    PROBE_PRESENT,
    SessionInfo,
    SuccessionError,
    _default_orca_runner,
    _default_process_probe,
    _default_kickoff_path,
    _default_tty_probe,
    _measured_spawn_time,
    _next_kickoff_path,
    _reissued_terminal_candidates,
    _spawn_startup_command,
    _worktrees_match,
    build_handoff,
    detect_duplicate_instances,
    detect_trigger,
    find_sessions,
    freeze_roles,
    retire_predecessor,
    spawn_successor,
    verify_successor,
)


_CHECKOUT_ROOT = Path.cwd()


ORCA_LIST_JSON = json.dumps(
    {
        "id": "local",
        "ok": True,
        "result": {
            "terminals": [
                {
                    "handle": "term-self",
                    "ptyId": "pty-self",
                    "worktreeId": "repo:u9",
                    "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
                    "branch": "feat/u9-succession",
                    "connected": True,
                    "title": "u9-succession master",
                },
                {
                    "handle": "term-u8",
                    "ptyId": "pty-u8",
                    "worktreeId": "repo:u8",
                    "worktreePath": "/repo/mogui-ADE-orchestrator/u8-recovery",
                    "branch": "feat/u8-recovery",
                    "connected": True,
                    "title": "u8-recovery predecessor",
                },
                {
                    "handle": "term-u8-shadow",
                    "ptyId": "pty-u8-shadow",
                    "worktreeId": "repo:u8",
                    "worktreePath": "/repo/mogui-ADE-orchestrator/u8-recovery",
                    "branch": "feat/u8-recovery",
                    "connected": True,
                    "title": "u8-recovery duplicate",
                    "agentIdentity": "claude",
                },
            ]
        },
    }
)
_CLOSE_OK = '{"ok":true,"result":{"close":{"handle":"term-u8","ptyKilled":true}}}'
_LIST_COMMAND = ("orca", "terminal", "list", "--json")
_GLOBAL_SNAPSHOT_FIXTURE = object()


def test_detect_trigger_has_immediate_advisory_and_none_branches() -> None:
    assert detect_trigger("succession now", {}).status == "IMMEDIATE"
    assert detect_trigger("handoff to successor", {}).status == "IMMEDIATE"
    assert detect_trigger("다음 마스터로 넘기자", {}).status == "IMMEDIATE"
    assert detect_trigger("승계해줘", {}).status == "IMMEDIATE"
    assert detect_trigger("승계 진행해", {}).status == "IMMEDIATE"
    advisory = detect_trigger("", {"context_ratio": 0.72})
    assert advisory.status == "ADVISORY"
    assert "Auto-succession is not permitted" in advisory.message
    assert detect_trigger("keep going", {}).status == "NONE"


def test_freeze_roles_keeps_current_role_only() -> None:
    frozen = freeze_roles(
        RoleState(
            role="Reference Implementation",
            lock_enabled=False,
            frozen="none",
            unlock="manual",
        )
    )

    assert frozen.current_role == "Reference Implementation"
    assert frozen.lock_enabled is True
    assert frozen.frozen == "all other roles"


def test_build_handoff_contains_required_sections() -> None:
    handoff = build_handoff(
        {
            "role_state": RoleState(
                role="Reference Implementation",
                lock_enabled=True,
                frozen="all other roles",
                unlock="explicit user instruction only",
            ),
            "current_objective": "Land U9 Succession Manager.",
            "active_tracks": ["U9 implementation"],
            "open_tracks": ["U10 follow-up"],
            "accepted_artifacts": ["U8 recovery"],
            "deferred_work": ["headless fallback"],
            "open_questions": ["none"],
            "recommended_next_role": "Reference Implementation",
            "observed_baseline": "repo clean",
        }
    )

    for section in (
        "## Role State",
        "## Current Objective",
        "## Active/Open Tracks",
        "## Accepted Artifacts",
        "## Deferred Work",
        "## Open Questions",
        "## Recommended Next Role",
        "## Observed Baseline",
    ):
        assert section in handoff


def test_verify_successor_pass_partial_and_failed() -> None:
    pass_report = RecoveryReport(
        steps=(
            RecoveryStep("0", "OK", "Role State restored"),
            RecoveryStep("2-3", "OK", "git state observed"),
            RecoveryStep("5", "OK", "no monitor patterns configured"),
            RecoveryStep("6", "OK", "successor verification checklist generated"),
        ),
        active_tracks=({"track_id": "U9", "title": "Succession"},),
    )
    assert verify_successor(pass_report).status == "PASS"

    partial_report = RecoveryReport(
        steps=(
            RecoveryStep("0", "OK", "Role State restored"),
            RecoveryStep("5", "WARN", "running monitor matches=1"),
            RecoveryStep("6", "OK", "successor verification checklist generated"),
        ),
        active_tracks=({"track_id": "U9", "title": "Succession"},),
    )
    assert verify_successor(partial_report).status == "PARTIAL"

    failed_report = RecoveryReport(
        steps=(RecoveryStep("0", "MISS", "Charter missing"),),
    )
    assert verify_successor(failed_report).status == "FAILED"


def test_find_sessions_parses_real_orca_json_shape() -> None:
    sessions = find_sessions(_runner({_LIST_COMMAND: (0, ORCA_LIST_JSON, "")}))

    assert sessions[0].handle == "term-self"
    assert sessions[0].pty_id == "pty-self"
    assert sessions[0].worktree_path.endswith("u9-succession")
    assert sessions[0].connected is True


def test_detect_duplicate_instances_excludes_self_handle() -> None:
    result = detect_duplicate_instances(
        "u8-recovery",
        "term-u8",
        _runner({_LIST_COMMAND: (0, ORCA_LIST_JSON, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-u8-shadow"]
    assert result.duplicates[0].reason == "same_seat"


def test_detect_duplicate_instances_reports_same_seat_even_without_marker_match() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
        },
        {
            "handle": "term-predecessor",
            "ptyId": "pty-predecessor",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "conversation summary rewrote this pane title",
            "sessionId": "session-does-not-match-marker",
            "agentIdentity": "claude",
        },
    )

    result = detect_duplicate_instances(
        "self-session-id-unrelated-to-predecessor",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-predecessor"]
    assert result.duplicates[0].reason == "same_seat"


def test_detect_duplicate_instances_excludes_other_workspace() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
        },
        {
            "handle": "term-other",
            "ptyId": "pty-other",
            "worktreeId": "repo:other-seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/other-seat",
            "branch": "feat/other-seat",
            "connected": True,
            "title": "unrelated workspace",
        },
    )

    result = detect_duplicate_instances(
        "no-match-marker",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert result.duplicates == ()


def test_detect_duplicate_instances_marker_fallback_for_terminal_outside_orca() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
        },
        {
            "handle": "term-untracked",
            "ptyId": "pty-untracked",
            "worktreeId": "",
            "worktreePath": "",
            "branch": "",
            "connected": True,
            "title": "started outside orca",
            "sessionId": "shared-session-marker",
        },
    )

    result = detect_duplicate_instances(
        "shared-session-marker",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-untracked"]
    assert result.duplicates[0].reason == "marker"


def test_detect_duplicate_instances_raises_when_self_handle_missing() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-other",
            "ptyId": "pty-other",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "other pane",
            "agentIdentity": "claude",
        }
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "self handle not in the terminal list"
    ):
        detect_duplicate_instances(
            "no-match",
            "term-self-rotated",
            _runner({_LIST_COMMAND: (0, fixture, "")}),
        )


def test_detect_duplicate_instances_excludes_shell_terminal_in_same_seat() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
            "agentIdentity": "claude",
        },
        {
            "handle": "term-shell",
            "ptyId": "pty-shell",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "zsh",
        },
    )

    result = detect_duplicate_instances(
        "no-match",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert result.duplicates == ()


def test_detect_duplicate_instances_expect_predecessor_excludes_and_is_reported() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
            "agentIdentity": "claude",
        },
        {
            "handle": "term-predecessor",
            "ptyId": "pty-predecessor",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "predecessor, expected until handshake",
            "agentIdentity": "claude",
        },
    )

    result = detect_duplicate_instances(
        "no-match",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
        expect_predecessor="term-predecessor",
    )

    assert result.duplicates == ()
    assert result.expected_predecessor.handle == "term-predecessor"


def test_detect_duplicate_instances_marker_match_with_worktree_id_is_reported() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
            "agentIdentity": "claude",
        },
        {
            "handle": "term-other-seat",
            "ptyId": "pty-other-seat",
            "worktreeId": "repo:other-seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/other-seat",
            "branch": "feat/other-seat",
            "connected": True,
            "title": "unrelated seat, but shares the marker",
            "sessionId": "shared-session-marker",
        },
    )

    result = detect_duplicate_instances(
        "shared-session-marker",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-other-seat"]
    assert result.duplicates[0].reason == "marker"


def test_detect_duplicate_instances_marker_fallback_when_self_seat_is_empty() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "",
            "worktreePath": "",
            "branch": "",
            "connected": True,
            "title": "self, seat unknown to orca",
        },
        {
            "handle": "term-other",
            "ptyId": "pty-other",
            "worktreeId": "repo:seated",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seated",
            "branch": "feat/seated",
            "connected": True,
            "title": "a seated predecessor",
            "sessionId": "shared-session-marker",
            "agentIdentity": "claude",
        },
    )

    result = detect_duplicate_instances(
        "shared-session-marker",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-other"]
    assert result.duplicates[0].reason == "marker"


def test_detect_duplicate_instances_same_seat_requires_connected() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
            "agentIdentity": "claude",
        },
        {
            "handle": "term-stale",
            "ptyId": "pty-stale",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": False,
            "title": "stale orca row",
            "sessionId": "shared-session-marker",
            "agentIdentity": "claude",
        },
    )

    result = detect_duplicate_instances(
        "shared-session-marker",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-stale"]
    assert result.duplicates[0].reason == "marker"


def test_detect_duplicate_instances_rejects_expect_predecessor_equal_to_self_handle() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
            "agentIdentity": "claude",
        }
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "expect_predecessor must differ from self_handle"
    ) as raised:
        detect_duplicate_instances(
            "no-match",
            "term-self",
            _runner({_LIST_COMMAND: (0, fixture, "")}),
            expect_predecessor="term-self",
        )
    assert raised.exception.exit_code == 2


def test_detect_duplicate_instances_same_seat_shell_still_gets_marker_check() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "seat master",
            "agentIdentity": "claude",
        },
        {
            "handle": "term-shell",
            "ptyId": "pty-shell",
            "worktreeId": "repo:seat",
            "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
            "branch": "feat/seat",
            "connected": True,
            "title": "zsh",
            "sessionId": "shared-session-marker",
        },
    )

    result = detect_duplicate_instances(
        "shared-session-marker",
        "term-self",
        _runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert [match.session.handle for match in result.duplicates] == ["term-shell"]
    assert result.duplicates[0].reason == "marker"


def test_succession_all_exports_duplicate_check_result() -> None:
    from master_runtime.core import succession as succession_module

    assert "DuplicateCheckResult" in succession_module.__all__


def test_retire_predecessor_rejects_self_handle() -> None:
    with unittest.TestCase().assertRaisesRegex(SuccessionError, "self_handle"):
        retire_predecessor(
            predecessor_selector="u9-succession",
            self_handle="term-self",
            expected_substr="u9-succession",
            orca_runner=_runner({_LIST_COMMAND: (0, ORCA_LIST_JSON, "")}),
        )


def test_retire_predecessor_refusal_explains_title_drift_and_empty_worktree() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
            "branch": "feat/u9-succession",
            "connected": True,
            "title": "u9 successor",
        },
        {
            "handle": "term-u8",
            "ptyId": "pty-u8",
            "worktreePath": "",
            "branch": "",
            "connected": True,
            "title": "conversation summary rewrote this pane title",
        },
    )

    report = retire_predecessor(
        predecessor_selector="u8-recovery",
        self_handle="term-self",
        expected_substr="u8-recovery",
        orca_runner=_runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert report.status == "REFUSED"
    assert report.target_handle is None
    assert report.candidates == ()
    assert "candidates=none" in report.reason
    assert "term-u8: selector=u8-recovery -> no-match" in report.match_attempts


def test_retire_predecessor_rejects_ambiguous_candidates() -> None:
    report = retire_predecessor(
        predecessor_selector="u8-recovery",
        self_handle="term-self",
        expected_substr="u8-recovery",
        orca_runner=_runner({_LIST_COMMAND: (0, ORCA_LIST_JSON, "")}),
    )

    assert report.status == "REFUSED"
    assert "ambiguous" in report.reason
    assert "term-u8" in report.reason
    assert "term-u8-shadow" in report.reason


def test_retire_predecessor_dry_run_does_not_close() -> None:
    calls = []
    runner = _recording_runner(
        {
            _LIST_COMMAND: (
                0,
                _orca_json_with_handles(("term-self", "u9-succession"), ("term-u8", "u8-recovery")),
                "",
            ),
        },
        calls,
    )

    report = retire_predecessor(
        predecessor_selector="u8-recovery",
        self_handle="term-self",
        expected_substr="u8-recovery",
        orca_runner=runner,
    )

    assert report.status == "DRY_RUN"
    assert report.target_handle == "term-u8"
    assert ("orca", "terminal", "close", "--terminal", "term-u8", "--json") not in calls


def test_retire_predecessor_execute_closes_and_rechecks() -> None:
    calls = []
    runner = _recording_runner(
        {
            _LIST_COMMAND: [
                (0, _orca_json_with_handles(("term-self", "u9-succession"), ("term-u8", "u8-recovery")), ""),
                (0, _orca_json_with_handles(("term-self", "u9-succession")), ""),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        },
        calls,
    )

    report = retire_predecessor(
        predecessor_selector="u8-recovery",
        self_handle="term-self",
        expected_substr="u8-recovery",
        orca_runner=runner,
        execute=True,
    )

    # No pid/tty supplied and terminal record has none → partial, not full CLOSED.
    assert report.status == "CLOSED_PARTIAL"
    assert report.target_handle == "term-u8"
    assert report.closed is True
    assert report.disappearances["pane"] == "measured"
    assert report.disappearances["process"].startswith("skipped:")
    assert report.disappearances["tty"].startswith("skipped:")
    assert ("orca", "terminal", "close", "--terminal", "term-u8", "--json") in calls


def test_retire_predecessor_exact_handle_ignores_title_and_worktree_collisions() -> None:
    """exact handle target must not match sessions whose title/worktree_id equal the handle string."""
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreeId": "repo:self",
            "worktreePath": "/repo/mogui-ADE-orchestrator/self",
            "branch": "feat/self",
            "connected": True,
            "title": "self pane",
        },
        {
            "handle": "term-decoy-title",
            "ptyId": "pty-decoy-title",
            "worktreeId": "repo:decoy-title",
            "worktreePath": "/repo/mogui-ADE-orchestrator/decoy-title",
            "branch": "feat/decoy-title",
            "connected": True,
            "title": "term-u8",
        },
        {
            "handle": "term-decoy-wt",
            "ptyId": "pty-decoy-wt",
            "worktreeId": "term-u8",
            "worktreePath": "/repo/mogui-ADE-orchestrator/decoy-wt",
            "branch": "feat/decoy-wt",
            "connected": True,
            "title": "decoy worktree",
        },
        {
            "handle": "term-u8",
            "ptyId": "pty-u8",
            "worktreeId": "repo:u8",
            "worktreePath": "/repo/mogui-ADE-orchestrator/u8-recovery",
            "branch": "feat/u8-recovery",
            "connected": True,
            "title": "real predecessor",
        },
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=_runner({_LIST_COMMAND: (0, fixture, "")}),
    )

    assert report.status == "DRY_RUN"
    assert report.target_handle == "term-u8"
    assert len(report.candidates) == 1
    assert report.candidates[0].handle == "term-u8"
    assert "term-decoy-title: handle=term-u8 -> no-match" in report.match_attempts
    assert "term-decoy-wt: handle=term-u8 -> no-match" in report.match_attempts
    assert "term-u8: handle=term-u8 -> handle" in report.match_attempts


def test_retire_predecessor_explicit_handle_closes_title_drift_folder_context() -> None:
    calls = []
    first_list = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
            "branch": "feat/u9-succession",
            "connected": True,
            "title": "u9 successor",
        },
        {
            "handle": "term-u8",
            "ptyId": "pty-u8",
            "processId": 4242,
            "worktreePath": "",
            "branch": "",
            "connected": True,
            "title": "conversation summary rewrote this pane title",
        },
    )
    second_list = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
            "branch": "feat/u9-succession",
            "connected": True,
            "title": "u9 successor",
        },
    )
    runner = _recording_runner(
        {
            _LIST_COMMAND: [
                (0, first_list, ""),
                (0, second_list, ""),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        },
        calls,
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        process_probe=lambda pid: False,
    )

    # Process measured from terminal record; tty still skipped → CLOSED_PARTIAL.
    assert report.status == "CLOSED_PARTIAL"
    assert report.target_handle == "term-u8"
    assert report.closed is True
    assert report.disappearances["pane"] == "measured"
    assert report.disappearances["process"] == "measured"
    assert report.disappearances["tty"].startswith("skipped:")
    assert "term-u8: handle=term-u8 -> handle" in report.match_attempts
    assert ("orca", "terminal", "close", "--terminal", "term-u8", "--json") in calls


def test_retire_predecessor_refuses_when_pid_survives_close() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
                            "connected": True,
                            "title": "u9 successor",
                        },
                        {
                            "handle": "term-u8",
                            "processId": 4242,
                            "worktreePath": "",
                            "connected": True,
                            "title": "conversation summary",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
                            "connected": True,
                            "title": "u9 successor",
                        },
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        process_probe=lambda pid: True,
    )

    assert report.status == "REFUSED"
    assert report.closed is False
    assert report.disappearances["pane"] == "measured"
    assert report.disappearances["process"] == "still_present"
    assert "target process still present after close: pid=4242" in report.reason


def test_retire_target_pid_supplied_and_gone_with_tty_is_closed() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
                            "connected": True,
                            "title": "u9 successor",
                        },
                        {
                            "handle": "term-u8",
                            "processId": None,
                            "worktreePath": "",
                            "connected": True,
                            "title": "folder workspace predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
                            "connected": True,
                            "title": "u9 successor",
                        },
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )
    probed = []

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_pid=88616,
        target_tty="/dev/ttys147",
        process_probe=lambda pid: probed.append(pid) or False,
        tty_probe=lambda tty: probed.append(tty) or False,
    )

    assert report.status == "CLOSED"
    assert report.closed is True
    assert report.disappearances == {
        "pane": "measured",
        "process": "measured",
        "tty": "measured",
    }
    assert probed == [88616, "/dev/ttys147"]
    assert "three disappearances measured" in report.reason


def test_retire_target_pid_supplied_and_still_present_is_refused() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "connected": True,
                            "title": "successor",
                        },
                        {
                            "handle": "term-u8",
                            "processId": None,
                            "connected": True,
                            "title": "predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_pid=88616,
        process_probe=lambda pid: True,
        tty_probe=lambda tty: False,
    )

    assert report.status == "REFUSED"
    assert report.closed is False
    assert report.disappearances["process"] == "still_present"
    assert "pid=88616" in report.reason
    # A skip on tty must not be readable as a process pass.
    assert report.disappearances["tty"].startswith("skipped:")
    assert report.status != "CLOSED"
    assert report.status != "CLOSED_PARTIAL"


def test_retire_pid_omitted_with_null_terminal_pid_is_skipped_not_pass() -> None:
    """Gen-2 teardown shape: process_id null, no --target-pid → never full CLOSED."""
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "connected": True,
                            "title": "successor",
                        },
                        {
                            "handle": "term-u8",
                            "processId": None,
                            "connected": True,
                            "title": "folder workspace master",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )
    process_probe_calls = []

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        process_probe=lambda pid: process_probe_calls.append(pid) or False,
    )

    assert report.status == "CLOSED_PARTIAL"
    assert report.closed is True
    assert report.disappearances["pane"] == "measured"
    assert report.disappearances["process"] == (
        "skipped:no target-pid and no pid reported by terminal list"
    )
    assert report.disappearances["tty"] == "skipped:no target-tty supplied"
    assert process_probe_calls == []
    assert report.status != "CLOSED"


def test_retire_null_process_id_with_external_target_pid_pins_gen2_shape() -> None:
    """Terminal record process_id null AND --target-pid supplied (Gen-2 real shape)."""
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {
                            "handle": "term-self",
                            "connected": True,
                            "title": "gen3 successor",
                        },
                        {
                            "handle": "term-u8",
                            "processId": None,
                            "connected": True,
                            "title": "gen2 predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "gen3 successor"},
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )
    probed_pids = []

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_pid=88616,
        target_tty="ttys147",
        process_probe=lambda pid: probed_pids.append(pid) or False,
        tty_probe=lambda tty: False,
    )

    assert probed_pids == [88616]
    assert report.status == "CLOSED"
    assert report.disappearances == {
        "pane": "measured",
        "process": "measured",
        "tty": "measured",
    }


def test_retire_target_tty_supplied_and_gone() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                        {
                            "handle": "term-u8",
                            "processId": 99,
                            "connected": True,
                            "title": "predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_tty="/dev/ttys147",
        process_probe=lambda pid: False,
        tty_probe=lambda tty: False,
    )

    assert report.status == "CLOSED"
    assert report.disappearances["tty"] == "measured"


def test_retire_blank_target_tty_is_skipped_not_measured() -> None:
    """Whitespace-only or /dev/-only target_tty must not count as measured."""
    base_lists = {
        _LIST_COMMAND: [
            (
                0,
                _orca_json_from_terminals(
                    {"handle": "term-self", "connected": True, "title": "successor"},
                    {
                        "handle": "term-u8",
                        "processId": 99,
                        "connected": True,
                        "title": "predecessor",
                    },
                ),
                "",
            ),
            (
                0,
                _orca_json_from_terminals(
                    {"handle": "term-self", "connected": True, "title": "successor"},
                ),
                "",
            ),
        ],
        ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
    }

    for blank_tty in ("   ", "/dev/", " /dev/ "):
        runner = _runner(
            {
                _LIST_COMMAND: list(base_lists[_LIST_COMMAND]),
                ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (
                    0,
                    _CLOSE_OK,
                    "",
                ),
            }
        )
        probe_calls = []
        report = retire_predecessor(
            predecessor_selector="",
            self_handle="term-self",
            target_handle="term-u8",
            orca_runner=runner,
            execute=True,
            target_tty=blank_tty,
            process_probe=lambda pid: False,
            tty_probe=lambda tty: probe_calls.append(tty) or False,
        )

        assert report.status == "CLOSED_PARTIAL", blank_tty
        assert report.disappearances["pane"] == "measured", blank_tty
        assert report.disappearances["process"] == "measured", blank_tty
        assert report.disappearances["tty"].startswith("skipped:"), blank_tty
        assert report.status != "CLOSED", blank_tty
        assert probe_calls == [], blank_tty


def test_default_process_probe_timeout_is_probe_failed() -> None:
    """A timeout-shaped kill failure is an unmeasured probe failure."""

    def raise_timeout(*_args, **_kwargs):
        raise TimeoutError("process probe timed out")

    with patch("master_runtime.core.succession.os.kill", side_effect=raise_timeout):
        assert _default_process_probe(4242) == PROBE_FAILED


def test_default_tty_probe_timeout_is_fail_closed() -> None:
    """TimeoutExpired → still present is pure control flow, not host /dev behaviour."""

    def raise_timeout(*_args, **_kwargs):
        raise subprocess.TimeoutExpired(cmd=("ps",), timeout=5)

    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run", side_effect=raise_timeout
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_PRESENT


def test_default_process_probe_reports_present_when_kill_is_allowed() -> None:
    with patch("master_runtime.core.succession.os.kill", return_value=None):
        assert _default_process_probe(4242) == PROBE_PRESENT


def test_default_process_probe_reports_absent_on_process_lookup_error() -> None:
    with patch(
        "master_runtime.core.succession.os.kill",
        side_effect=ProcessLookupError("no such process"),
    ):
        assert _default_process_probe(4242) == PROBE_ABSENT


def test_default_process_probe_reports_probe_failed_on_other_os_error() -> None:
    with patch(
        "master_runtime.core.succession.os.kill",
        side_effect=OSError("process probe failed"),
    ):
        assert _default_process_probe(4242) == PROBE_FAILED


def test_default_process_probe_reports_present_on_permission_error() -> None:
    with patch(
        "master_runtime.core.succession.os.kill",
        side_effect=PermissionError("permission denied"),
    ):
        assert _default_process_probe(4242) == PROBE_PRESENT


def test_default_process_probe_reports_invalid_pid_as_probe_failed() -> None:
    with patch(
        "master_runtime.core.succession.os.kill",
        side_effect=ValueError("invalid process id"),
    ):
        assert _default_process_probe(4242) == PROBE_FAILED


def test_default_process_probe_reports_probe_failed_on_invalid_pid() -> None:
    assert _default_process_probe(0) == PROBE_FAILED


def test_default_tty_probe_reports_present_only_with_output() -> None:
    completed = subprocess.CompletedProcess(("ps",), 0, " 4242\n", "")

    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run", return_value=completed
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_PRESENT


def test_default_tty_probe_reports_exit_one_as_absent() -> None:
    completed = subprocess.CompletedProcess(("ps",), 1, "", "")

    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run", return_value=completed
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_ABSENT


def test_default_tty_probe_reports_exit_two_as_probe_failed() -> None:
    completed = subprocess.CompletedProcess(("ps",), 2, "", "usage: ps ...")

    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run", return_value=completed
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_FAILED


def test_default_tty_probe_reports_exit_127_as_probe_failed() -> None:
    completed = subprocess.CompletedProcess(("ps",), 127, "", "ps: command not found")

    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run", return_value=completed
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_FAILED


def test_default_tty_probe_reports_missing_binary_as_probe_failed() -> None:
    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run",
        side_effect=FileNotFoundError("ps"),
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_FAILED


def test_default_tty_probe_reports_missing_device_as_absent() -> None:
    with patch(
        "master_runtime.core.succession.os.stat",
        side_effect=FileNotFoundError("/dev/ttys147"),
    ):
        assert _default_tty_probe("/dev/ttys147") == PROBE_ABSENT


def test_default_tty_probe_reports_exit_one_with_stderr_as_probe_failed() -> None:
    completed = subprocess.CompletedProcess(
        ("ps",), 1, "", "ps: process id too large: 999999"
    )

    with patch("master_runtime.core.succession.os.stat", return_value=object()), patch(
        "master_runtime.core.succession.subprocess.run", return_value=completed
    ):
        assert _default_tty_probe("/dev/ttys006") == PROBE_FAILED


def test_retire_probe_failure_is_reported_and_refuses_closure() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                        {
                            "handle": "term-u8",
                            "processId": 4242,
                            "connected": True,
                            "title": "predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (
                0,
                _CLOSE_OK,
                "",
            ),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_tty="/dev/ttys147",
        process_probe=lambda pid: PROBE_FAILED,
        tty_probe=lambda tty: PROBE_ABSENT,
    )

    assert report.status == "REFUSED"
    assert report.closed is False
    assert report.disappearances["process"] == "probe_failed"
    assert "retirement probe failed" in report.reason
    assert "process=probe_failed" in report.reason


def test_retire_target_tty_supplied_and_still_present_is_refused() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                        {
                            "handle": "term-u8",
                            "processId": 99,
                            "connected": True,
                            "title": "predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_tty="/dev/ttys147",
        process_probe=lambda pid: False,
        tty_probe=lambda tty: True,
    )

    assert report.status == "REFUSED"
    assert report.closed is False
    assert report.disappearances["tty"] == "still_present"
    assert "target tty still present after close: /dev/ttys147" in report.reason


def test_retire_pane_surviving_close_is_refused() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                        {
                            "handle": "term-u8",
                            "processId": 99,
                            "connected": True,
                            "title": "predecessor",
                        },
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        {"handle": "term-self", "connected": True, "title": "successor"},
                        {
                            "handle": "term-u8",
                            "processId": 99,
                            "connected": True,
                            "title": "predecessor",
                        },
                    ),
                    "",
                ),
            ],
            ("orca", "terminal", "close", "--terminal", "term-u8", "--json"): (0, _CLOSE_OK, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        orca_runner=runner,
        execute=True,
        target_pid=99,
        target_tty="ttys1",
        process_probe=lambda pid: False,
        tty_probe=lambda tty: False,
    )

    assert report.status == "REFUSED"
    assert report.closed is False
    assert report.disappearances["pane"] == "still_present"
    assert "target still present after close" in report.reason


def test_spawn_successor_creates_and_verifies_worktree(tmp_path: Path) -> None:
    calls = []
    predecessor = _list_terminal("term-predecessor", "folder:unit-a", "predecessor")
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_path.write_text(
        "start here docs/runbooks/succession-boot-card.md\n", encoding="utf-8"
    )
    kickoff_text = kickoff_path.read_text(encoding="utf-8")
    create_command = _spawn_create_command(
        "folder:unit-a",
        kickoff_text,
        str(tmp_path),
        "successor",
        kickoff_path=kickoff_path,
    )
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(predecessor), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(predecessor), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        predecessor,
                        _list_terminal("term-new", "folder:unit-a", "successor"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        calls,
    )

    measured = "2026-12-04T20:10:01+09:00"
    with patch(
        "master_runtime.core.succession._measured_spawn_time",
        return_value=measured,
    ):
        report = spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text=kickoff_text,
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
            kickoff_path=kickoff_path,
        )

    assert report.status == "CREATED"
    assert report.handle == "term-new"
    assert report.worktree_id == "folder:unit-a"
    assert report.verified is True
    assert report.spawned_at == measured
    assert report.to_dict()["spawned_at"] == measured
    assert "kickoff_append_error" not in report.to_dict()
    assert datetime.fromisoformat(report.spawned_at).utcoffset() is not None
    kickoff = kickoff_path.read_text(encoding="utf-8")
    assert kickoff.count("Spawned at " + measured + " by master-succeed.\n") == 1
    assert create_command in calls
    assert "expected_placement" not in report.verification


def test_measured_spawn_time_has_local_offset() -> None:
    measured = _measured_spawn_time()
    assert datetime.fromisoformat(measured).utcoffset() is not None


def _spawn_append_error_report(kickoff_path: Path, root: Path):
    kickoff_text = kickoff_path.read_text(encoding="utf-8")
    create_command = _spawn_create_command(
        "folder:unit-a",
        kickoff_text,
        str(root),
        "successor",
        kickoff_path=kickoff_path,
    )
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (
                0,
                _orca_json_from_terminals(
                    _list_terminal("term-predecessor", "folder:unit-a", "predecessor")
                ),
                "",
            ),
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-predecessor", "folder:unit-a", "predecessor")
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-predecessor", "folder:unit-a", "predecessor"),
                        _list_terminal("term-new", "folder:unit-a", "successor")
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        [],
    )
    with patch(
        "master_runtime.core.succession._measured_spawn_time",
        return_value="2026-12-04T20:10:01+09:00",
    ):
        return spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text=kickoff_text,
            root=str(root),
            title="successor",
            orca_runner=runner,
            kickoff_path=kickoff_path,
        )


def _assert_cli_spawn_kickoff_append_error(
    kickoff_path, capsys, root: Path
) -> None:
    kickoff_text = (
        kickoff_path.read_text(encoding="utf-8")
        if kickoff_path is not None
        else "start here docs/runbooks/succession-boot-card.md"
    )
    create_command = _spawn_create_command(
        "folder:unit-a",
        kickoff_text,
        str(root),
        "successor",
        kickoff_path=kickoff_path,
    )
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (
                0,
                _orca_json_from_terminals(
                    _list_terminal("term-predecessor", "folder:unit-a", "predecessor")
                ),
                "",
            ),
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-predecessor", "folder:unit-a", "predecessor")
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-predecessor", "folder:unit-a", "predecessor"),
                        _list_terminal("term-new", "folder:unit-a", "successor")
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        [],
    )
    script = runpy.run_path(
        str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
        run_name="master_succeed_test",
    )
    script["main"].__globals__["_fixture_runner"] = lambda _fixture_json: runner
    measured = "2026-12-04T20:10:01+09:00"
    kickoff_args = (
        ["--kickoff-file", str(kickoff_path)]
        if kickoff_path is not None
        else ["--kickoff-text", kickoff_text]
    )
    with patch(
        "master_runtime.core.succession._measured_spawn_time",
        return_value=measured,
    ):
        exit_code = script["main"](
            [
                "spawn",
                "--workspace-selector",
                "folder:unit-a",
                *kickoff_args,
                "--root",
                str(root),
                "--title",
                "successor",
                "--json",
                "--fixture-json",
                "{}",
            ]
        )

    captured = capsys.readouterr()
    payload = json.loads(captured.out)
    assert exit_code == 0
    assert payload["status"] == "CREATED"
    assert payload["spawned_at"] == measured
    if kickoff_path is None:
        assert "kickoff_append_error" not in payload
        assert captured.err == ""
    else:
        assert payload["kickoff_append_error"]
        assert "warning: could not append spawned_at to kickoff:" in captured.err


@skip_windows_exec_surface
def test_cli_spawn_read_only_kickoff_reports_append_error(tmp_path: Path, capsys) -> None:
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_path.write_text(
        "start here docs/runbooks/succession-boot-card.md\n", encoding="utf-8"
    )
    kickoff_path.chmod(0o444)
    try:
        report = _spawn_append_error_report(kickoff_path, tmp_path)
        assert report.status == "CREATED"
        assert report.kickoff_append_error
        _assert_cli_spawn_kickoff_append_error(kickoff_path, capsys, tmp_path)
    finally:
        kickoff_path.chmod(0o644)


@skip_windows_exec_surface
def test_cli_spawn_text_kickoff_has_no_append_error(
    capsys, tmp_path: Path
) -> None:
    _assert_cli_spawn_kickoff_append_error(None, capsys, tmp_path)


def test_spawn_missing_kickoff_directory_is_rejected_before_create(tmp_path: Path) -> None:
    kickoff_path = tmp_path / "missing" / "kickoff.md"
    calls = []
    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "not a readable regular file"
    ):
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=lambda command: calls.append(tuple(command))
            or (1, "", "unexpected call"),
            kickoff_path=kickoff_path,
        )
    assert calls == []


def test_spawn_kickoff_symlink_is_rejected_before_create(tmp_path: Path) -> None:
    kickoff_text = "start here docs/runbooks/succession-boot-card.md"
    kickoff_path = tmp_path / "kickoff-link.md"
    target_path = tmp_path / "outside.md"
    target_path.write_text(kickoff_text, encoding="utf-8")
    kickoff_path.symlink_to(target_path)
    calls = []
    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "kickoff path is a symlink"
    ):
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text=kickoff_text,
            root=str(tmp_path),
            title="successor",
            orca_runner=lambda command: calls.append(tuple(command))
            or (1, "", "unexpected call"),
            kickoff_path=kickoff_path,
        )
    assert calls == []
    assert kickoff_path.is_symlink()
    assert target_path.read_text(encoding="utf-8") == kickoff_text


def test_text_kickoff_symlink_candidate_is_rejected(tmp_path: Path) -> None:
    kickoff_text = "start here docs/runbooks/succession-boot-card.md"
    candidate = _default_kickoff_path(str(tmp_path), "successor", kickoff_text)
    candidate.parent.mkdir(parents=True)
    target_path = tmp_path / "outside.md"
    target_path.write_text(kickoff_text, encoding="utf-8")
    candidate.symlink_to(target_path)

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "kickoff path is a symlink"
    ):
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text=kickoff_text,
            root=str(tmp_path),
            title="successor",
            dry_run=True,
        )

    assert target_path.read_text(encoding="utf-8") == kickoff_text


def test_supplied_kickoff_crlf_bytes_are_accepted(tmp_path: Path) -> None:
    kickoff_text = "start here docs/runbooks/succession-boot-card.md\r\n"
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_path.write_bytes(kickoff_text.encode("utf-8"))

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=kickoff_text,
        root=str(tmp_path),
        title="successor",
        dry_run=True,
        kickoff_path=kickoff_path,
    )

    assert report.status == "DRY_RUN"
    assert kickoff_path.read_bytes() == kickoff_text.encode("utf-8")


def test_supplied_kickoff_crlf_file_matches_lf_text(tmp_path: Path) -> None:
    kickoff_text = "start here docs/runbooks/succession-boot-card.md\n"
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_bytes = kickoff_text.replace("\n", "\r\n").encode("utf-8")
    kickoff_path.write_bytes(kickoff_bytes)
    before = kickoff_path.read_bytes()

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=kickoff_text,
        root=str(tmp_path),
        title="successor",
        dry_run=True,
        kickoff_path=kickoff_path,
    )

    assert report.status == "DRY_RUN"
    assert kickoff_path.read_bytes() == before


def test_supplied_kickoff_lf_file_matches_crlf_text(tmp_path: Path) -> None:
    kickoff_text = "start here docs/runbooks/succession-boot-card.md\r\n"
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_bytes = kickoff_text.replace("\r\n", "\n").encode("utf-8")
    kickoff_path.write_bytes(kickoff_bytes)
    before = kickoff_path.read_bytes()

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=kickoff_text,
        root=str(tmp_path),
        title="successor",
        dry_run=True,
        kickoff_path=kickoff_path,
    )

    assert report.status == "DRY_RUN"
    assert kickoff_path.read_bytes() == before


def _startup_command_kickoff_path(startup_command: str) -> str:
    instruction = shlex.split(startup_command)[-1]
    prefix = "Read and follow the kickoff at "
    assert instruction.startswith(prefix)
    assert instruction.endswith(".")
    return json.loads(instruction[len(prefix) : -1])


def test_cli_spawn_dry_run_accepts_bare_cr_kickoff(tmp_path: Path, capsys) -> None:
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_bytes = b"start docs/runbooks/succession-boot-card.md\rnext\r"
    kickoff_path.write_bytes(kickoff_bytes)
    script = runpy.run_path(
        str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
        run_name="master_succeed_bare_cr_test",
    )

    exit_code = script["main"](
        [
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-file",
            str(kickoff_path),
            "--root",
            str(tmp_path),
            "--title",
            "successor",
            "--dry-run",
            "--json",
        ]
    )

    captured = capsys.readouterr()
    assert exit_code == 0, captured.err
    assert json.loads(captured.out)["status"] == "DRY_RUN"
    assert kickoff_path.read_bytes() == kickoff_bytes


def test_default_kickoff_path_requires_existing_root(tmp_path: Path) -> None:
    missing_root = tmp_path / "missing-root"
    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "is not a directory; cannot persist kickoff"
    ):
        _default_kickoff_path(
            str(missing_root),
            "successor",
            "start here docs/runbooks/succession-boot-card.md",
        )


def test_text_kickoff_uses_unique_path_after_prior_record(tmp_path: Path) -> None:
    kickoff = "start here docs/runbooks/succession-boot-card.md"
    prior_path = _default_kickoff_path(str(tmp_path), "successor", kickoff)
    prior_path.parent.mkdir(parents=True)
    prior_path.write_text(kickoff + "\nSpawned at an earlier time.\n", encoding="utf-8")

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=kickoff,
        root=str(tmp_path),
        title="successor",
        dry_run=True,
    )

    next_path = _next_kickoff_path(prior_path, kickoff)
    assert next_path != prior_path
    assert _startup_command_kickoff_path(report.startup_command) == str(next_path)
    assert "Spawned at an earlier time." in prior_path.read_text(encoding="utf-8")


def test_text_kickoff_storage_file_reports_succession_error(tmp_path: Path) -> None:
    storage_root = tmp_path / ".orca" / "successor-kickoffs"
    storage_root.parent.mkdir()
    storage_root.write_text("storage path is a file", encoding="utf-8")

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "successor-kickoffs"
    ):
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
        )

    assert storage_root.read_text(encoding="utf-8") == "storage path is a file"


def test_founding_spawn_keeps_kickoff_byte_identical(tmp_path: Path) -> None:
    kickoff_path = tmp_path / "kickoff.md"
    initial_kickoff = "start here docs/runbooks/succession-boot-card.md\n"
    kickoff_path.write_text(initial_kickoff, encoding="utf-8")
    create_command = _spawn_create_command(
        "folder:unit-a",
        initial_kickoff,
        str(tmp_path),
        "successor",
        kickoff_path=kickoff_path,
    )
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-new", "folder:unit-a", "successor")
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        [],
    )
    with patch(
        "master_runtime.core.succession._measured_spawn_time",
        return_value="2026-12-04T20:10:01+09:00",
    ):
        report = spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text=initial_kickoff,
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
            kickoff_path=kickoff_path,
        )

    assert report.status == "CREATED"
    assert report.kickoff_append_error is None
    assert kickoff_path.read_text(encoding="utf-8") == initial_kickoff


def test_spawn_successor_refuses_kickoff_without_boot_card_path(tmp_path: Path) -> None:
    calls = []
    runner = _recording_runner({}, calls)

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "docs/runbooks/succession-boot-card.md"
    ) as ctx:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here, then ask the owner to close the predecessor",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert ctx.exception.exit_code == SPAWN_KICKOFF_MISSING_BOOT_CARD
    assert calls == []


def test_spawn_successor_dry_run_refuses_kickoff_without_boot_card_path(tmp_path: Path) -> None:
    with unittest.TestCase().assertRaisesRegex(
        SuccessionError, "docs/runbooks/succession-boot-card.md"
    ):
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here",
            root=str(tmp_path),
            title="successor",
            dry_run=True,
        )


def test_spawn_successor_resolves_recorded_seat_path_with_one_live_match(tmp_path: Path) -> None:
    seat_path = tmp_path / "workspace"
    seat_path.mkdir()
    config = tmp_path / "instance-runtime.json"
    config.write_text(
        json.dumps({"master_seat_path": str(seat_path)}), encoding="utf-8"
    )
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-current",
            "worktreeId": "repo:current::{0}".format(seat_path),
            "worktreePath": str(seat_path),
            "connected": True,
            "title": "current master",
        }
    )

    with patch.dict(
        os.environ,
        {"INSTANCE_RUNTIME_CONFIG": str(config), "MOGUI_MASTER_SEAT_PATH": ""},
        clear=False,
    ):
        report = spawn_successor(
            workspace_selector=None,
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=_runner({_LIST_COMMAND: (0, fixture, "")}),
            dry_run=True,
        )

    assert report.status == "DRY_RUN"
    assert report.requested_worktree == "id:repo:current::{0}".format(seat_path)


def test_spawn_successor_uses_scoped_path_listing_for_legacy_folder_id(
    tmp_path: Path,
) -> None:
    seat_path = tmp_path / "workspace"
    seat_path.mkdir()
    config = tmp_path / "instance-runtime.json"
    config.write_text(
        json.dumps({"master_seat_path": str(seat_path)}), encoding="utf-8"
    )
    global_fixture = _orca_json_from_terminals(
        {
            "handle": "term-current",
            "worktreeId": "folder:legacy",
            "worktreePath": "",
            "connected": True,
            "title": "current master",
        }
    )
    scoped_fixture = _orca_json_from_terminals(
        {
            "handle": "term-current",
            "worktreeId": "id:folder:legacy",
            "worktreePath": "",
            "connected": True,
            "title": "current master",
        }
    )
    scoped_command = _scoped_list_command("path:" + str(seat_path))

    with patch.dict(
        os.environ,
        {"INSTANCE_RUNTIME_CONFIG": str(config), "MOGUI_MASTER_SEAT_PATH": ""},
        clear=False,
    ):
        report = spawn_successor(
            workspace_selector=None,
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=_runner(
                {
                    _LIST_COMMAND: (0, global_fixture, ""),
                    scoped_command: (0, scoped_fixture, ""),
                }
            ),
            dry_run=True,
        )

    assert report.status == "DRY_RUN"
    assert report.requested_worktree == "id:folder:legacy"


def test_spawn_successor_refuses_recorded_seat_path_without_live_match(tmp_path: Path) -> None:
    seat_path = tmp_path / "workspace"
    config = tmp_path / "instance-runtime.json"
    config.write_text(
        json.dumps({"master_seat_path": str(seat_path)}), encoding="utf-8"
    )
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-other",
            "worktreeId": "repo:other::/repo/other",
            "worktreePath": "/repo/other",
            "connected": True,
            "title": "other workspace",
        }
    )

    with patch.dict(
        os.environ,
        {"INSTANCE_RUNTIME_CONFIG": str(config), "MOGUI_MASTER_SEAT_PATH": ""},
        clear=False,
    ):
        with unittest.TestCase().assertRaisesRegex(
            SuccessionError, "recorded seat path .* has no live workspace match"
        ):
            spawn_successor(
                workspace_selector=None,
                kickoff_text="start here docs/runbooks/succession-boot-card.md",
                root=str(tmp_path),
                title="successor",
                orca_runner=_runner({_LIST_COMMAND: (0, fixture, "")}),
                dry_run=True,
            )


def test_spawn_successor_refuses_recorded_seat_path_with_multiple_live_matches(
    tmp_path: Path,
) -> None:
    seat_path = tmp_path / "workspace"
    config = tmp_path / "instance-runtime.json"
    config.write_text(
        json.dumps({"master_seat_path": str(seat_path)}), encoding="utf-8"
    )
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-one",
            "worktreeId": "repo:one::{0}".format(seat_path),
            "worktreePath": str(seat_path),
            "connected": True,
            "title": "one",
        },
        {
            "handle": "term-two",
            "worktreeId": "repo:two::{0}".format(seat_path),
            "worktreePath": str(seat_path),
            "connected": True,
            "title": "two",
        },
    )

    with patch.dict(
        os.environ,
        {"INSTANCE_RUNTIME_CONFIG": str(config), "MOGUI_MASTER_SEAT_PATH": ""},
        clear=False,
    ):
        with unittest.TestCase().assertRaisesRegex(
            SuccessionError, "recorded seat path .* has multiple live workspace matches"
        ):
            spawn_successor(
                workspace_selector=None,
                kickoff_text="start here docs/runbooks/succession-boot-card.md",
                root=str(tmp_path),
                title="successor",
                orca_runner=_runner({_LIST_COMMAND: (0, fixture, "")}),
                dry_run=True,
            )


def test_spawn_successor_explicit_selector_overrides_recorded_seat_path(tmp_path: Path) -> None:
    config = tmp_path / "instance-runtime.json"
    config.write_text(
        json.dumps({"master_seat_path": str(tmp_path / "recorded")}), encoding="utf-8"
    )

    def unexpected_runner(_command: Sequence[str]) -> Tuple[int, str, str]:
        raise AssertionError("explicit selector should not resolve the recorded seat")

    with patch.dict(
        os.environ,
        {"INSTANCE_RUNTIME_CONFIG": str(config), "MOGUI_MASTER_SEAT_PATH": ""},
        clear=False,
    ):
        report = spawn_successor(
            workspace_selector="folder:explicit",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=unexpected_runner,
            dry_run=True,
        )

    assert report.requested_worktree == "folder:explicit"


def test_spawn_successor_missing_record_keeps_selector_requirement(tmp_path: Path) -> None:
    missing = tmp_path / "missing-instance-runtime.json"
    with patch.dict(
        os.environ,
        {"INSTANCE_RUNTIME_CONFIG": str(missing), "MOGUI_MASTER_SEAT_PATH": ""},
        clear=False,
    ):
        with unittest.TestCase().assertRaisesRegex(
            SuccessionError, "workspace selector is required"
        ):
            spawn_successor(
                workspace_selector=None,
                kickoff_text="start here docs/runbooks/succession-boot-card.md",
                root=str(tmp_path),
                title="successor",
                dry_run=True,
            )


def test_spawn_successor_bare_folder_selector_uses_id_for_list_only(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    bare_list_command = _scoped_list_command("folder:unit-a")
    id_list_command = _scoped_list_command("id:folder:unit-a")
    runner = _recording_runner(
        {
            bare_list_command: (1, "", "selector_not_found"),
            id_list_command: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "successor")), ""),
            ],
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        calls,
    )

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.status == "CREATED"
    assert report.handle == "term-new"
    assert report.worktree_id == "folder:unit-a"
    assert id_list_command in calls
    assert bare_list_command not in calls
    assert create_command in calls


def test_spawn_successor_id_folder_selector_keeps_working(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("id:folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    id_list_command = _scoped_list_command("id:folder:unit-a")
    runner = _recording_runner(
        {
            id_list_command: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "successor")), ""),
            ],
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        calls,
    )

    report = spawn_successor(
        workspace_selector="id:folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.status == "CREATED"
    assert report.handle == "term-new"
    assert report.worktree_id == "folder:unit-a"
    assert id_list_command in calls
    assert create_command in calls


def test_worktrees_match_accepts_path_selector_resolved_repo_path() -> None:
    with tempfile.TemporaryDirectory() as tmpdir:
        root = Path(tmpdir)
        checkout = root / "checkout"
        checkout.mkdir()
        alias = root / "checkout_alias"
        alias.symlink_to(checkout, target_is_directory=True)

        assert _worktrees_match(
            "repoid::{0}/".format(checkout),
            "path:{0}/".format(alias),
        )
        assert _worktrees_match(
            "id:repoid::{0}".format(checkout),
            "path:{0}".format(alias),
        )


def test_worktrees_match_path_resolution_failure_falls_back_to_literal() -> None:
    from master_runtime.core.succession import _worktrees_match

    embedded_null = "/tmp/spawn\0dir"
    assert _worktrees_match("repo::" + embedded_null, "path:" + embedded_null)
    assert not _worktrees_match("repo::" + embedded_null, "path:/tmp/spawn\0other")


def test_worktrees_match_path_resolution_failure_fails_closed() -> None:
    assert not _worktrees_match("repoid::/repo/example", "path:\0")
    assert not _worktrees_match("repoid::", "path:")


def test_spawn_successor_expected_placement_passes(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "successor")), ""),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        }
    )

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        expected_placement="id:folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.status == "CREATED"
    assert report.worktree_id == "folder:unit-a"
    assert report.verification["expected_placement"] == "id:folder:unit-a"


def test_spawn_successor_expected_placement_mismatch_closes_terminal(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "successor")), ""),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
            close_command: (0, _CLOSE_OK, ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "placement mismatch") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            expected_placement="folder:other",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == SPAWN_PLACEMENT_MISMATCH
    assert "expected folder:other, got folder:unit-a" in str(raised.exception)
    assert "Accepted selector forms" in str(raised.exception)
    assert close_command in calls


def test_spawn_successor_mismatch_closes_terminal_and_fails_closed(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    scoped_list_command = (
        "orca",
        "terminal",
        "list",
        "--worktree",
        "folder:unit-a",
        "--json",
    )
    runner = _recording_runner(
        {
            scoped_list_command: (0, _orca_json_from_terminals(), ""),
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:wrong", "✳ successor")), ""),
            create_command: (0, _orca_create_json("term-new", "folder:wrong"), ""),
            close_command: (0, _CLOSE_OK, ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "worktree mismatch") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 22
    assert "Accepted selector forms" in str(raised.exception)
    assert close_command in calls


def test_spawn_successor_mismatch_does_not_close_preexisting_cross_worktree_handle(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-recycled", "--json")
    scoped_list_command = (
        "orca",
        "terminal",
        "list",
        "--worktree",
        "folder:unit-a",
        "--json",
    )
    preexisting = _list_terminal("term-recycled", "folder:wrong", "✳ successor")
    runner = _recording_runner(
        {
            scoped_list_command: (0, _orca_json_from_terminals(), ""),
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(preexisting), ""),
            _LIST_COMMAND: (0, _orca_json_from_terminals(preexisting), ""),
            create_command: (0, _orca_create_json("term-recycled", "folder:wrong"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError,
        "terminal not closed; ownership unconfirmed",
    ):
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert close_command not in calls


def test_spawn_startup_command_covers_agent_variants_and_shell_quoting() -> None:
    root = "/repo/with space"
    kickoff_path = '/repo/kickoff "file".md'
    instruction = "Read and follow the kickoff at {0}.".format(
        json.dumps(kickoff_path, ensure_ascii=False)
    )

    assert _spawn_startup_command(root, "grok-4.5", kickoff_path, "grok") == (
        "cd '/repo/with space' && exec grok --model grok-4.5 --always-approve "
        "--cwd '/repo/with space' " + shlex.quote(instruction)
    )
    assert _spawn_startup_command(root, "gpt-5.6-sol", kickoff_path, "codex") == (
        "cd '/repo/with space' && exec codex --model gpt-5.6-sol "
        + shlex.quote(instruction)
    )
    # Flags below are measured from each CLI's own --help, never guessed.
    # cursor-agent is the executable; plain `cursor` is the updater, so both
    # spellings must resolve to cursor-agent or a successor lands in the wrong
    # binary. --force allows commands unless denied, --trust skips the
    # workspace prompt; without them the session comes up prompt-blocked, which
    # is how Generation 1 stalled on a bare claude.
    for spelling in ("cursor", "cursor-agent"):
        assert _spawn_startup_command(root, "gpt-5", kickoff_path, spelling) == (
            "cd '/repo/with space' && exec cursor-agent --model gpt-5 --force --trust "
            + shlex.quote(instruction)
        )
    assert _spawn_startup_command(root, "agy-model", kickoff_path, "agy") == (
        "cd '/repo/with space' && exec agy --model agy-model "
        "--dangerously-skip-permissions " + shlex.quote(instruction)
    )
    assert _spawn_startup_command(root, "custom-model", kickoff_path, "custom agent; touch") == (
        "cd '/repo/with space' && exec 'custom agent; touch' --model custom-model "
        + shlex.quote(instruction)
    )


def test_successor_startup_command_omits_worker_only_flags() -> None:
    for agent in ("claude", "codex", "grok", "cursor", "agy", "custom-agent"):
        command = _spawn_startup_command(
            "/repo", "successor-model", "/repo/kickoff.md", agent
        )

        assert "--approve-for-me" not in command, agent
        assert "network_access=true" not in command, agent


def test_spawn_startup_command_decodes_windows_style_kickoff_path() -> None:
    kickoff_path = r"C:\workspace\kickoff.md"

    command = _spawn_startup_command(
        "C:\\repo",
        "test-model",
        kickoff_path,
    )

    assert _startup_command_kickoff_path(command) == kickoff_path


@skip_windows_exec_surface
def test_successor_kickoff_body_is_absent_from_agent_argv(tmp_path: Path) -> None:
    """The old inline prompt is visible to pgrep; the file reference is not."""

    unique_word = "kickoff-argv-{0}-{1}".format(os.getpid(), time.monotonic_ns())
    kickoff = (
        "Read the operating card and continue the measured handoff. "
        + unique_word
        + "\n"
        + "docs/runbooks/succession-boot-card.md\n"
    )
    dummy_agent = tmp_path / "dummy-agent.py"
    dummy_agent.write_text(
        "#!/usr/bin/env python3\nimport time\ntime.sleep(60)\n",
        encoding="utf-8",
    )
    dummy_agent.chmod(0o755)

    def pgrep_matches() -> tuple[int, ...]:
        pattern = "[{0}]{1}".format(unique_word[0], unique_word[1:])
        result = subprocess.run(
            ["pgrep", "-f", pattern],
            check=False,
            capture_output=True,
            text=True,
        )
        return tuple(
            int(line)
            for line in result.stdout.splitlines()
            if line.strip().isdigit()
        )

    def dummy_agent_pids() -> tuple[int, ...]:
        result = subprocess.run(
            ["pgrep", "-f", re.escape(str(dummy_agent))],
            check=False,
            capture_output=True,
            text=True,
        )
        return tuple(
            int(line)
            for line in result.stdout.splitlines()
            if line.strip().isdigit()
        )

    def wait_for_matches(expected: bool) -> tuple[int, ...]:
        deadline = time.monotonic() + 3
        matches = pgrep_matches()
        while bool(matches) != expected and time.monotonic() < deadline:
            time.sleep(0.05)
            matches = pgrep_matches()
        return matches

    def wait_for_pid(pid: int) -> tuple[int, ...]:
        deadline = time.monotonic() + 3
        pids = dummy_agent_pids()
        while pid not in pids and time.monotonic() < deadline:
            time.sleep(0.05)
            pids = dummy_agent_pids()
        return pids

    old_command = (
        "cd {0} && exec {1} --model test-model {2}".format(
            shlex.quote(str(tmp_path)),
            shlex.quote(str(dummy_agent)),
            shlex.quote(kickoff),
        )
    )
    new_report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=kickoff,
        root=str(tmp_path),
        title="successor",
        model="test-model",
        agent=str(dummy_agent),
        dry_run=True,
    )
    planned_kickoff = _next_kickoff_path(
        _default_kickoff_path(str(tmp_path), "successor", kickoff), kickoff
    )
    assert str(planned_kickoff) in new_report.startup_command
    assert not planned_kickoff.exists()

    old_process = subprocess.Popen(["/bin/sh", "-lc", old_command])
    try:
        assert wait_for_matches(True), "pgrep -f did not find the old inline kickoff"
    finally:
        old_process.terminate()
        old_process.wait(timeout=3)

    new_process = subprocess.Popen(["/bin/sh", "-lc", new_report.startup_command])
    try:
        assert new_process.poll() is None, "new successor command exited before argv check"
        assert new_process.pid in wait_for_pid(new_process.pid), (
            "pgrep -f did not find the new successor dummy process"
        )
        matches = wait_for_matches(False)
        assert not matches, "pgrep -f found the kickoff body in the new argv"
    finally:
        new_process.terminate()
        new_process.wait(timeout=3)


def test_spawn_successor_close_failure_is_reported(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    scoped_list_command = (
        "orca",
        "terminal",
        "list",
        "--worktree",
        "folder:unit-a",
        "--json",
    )
    runner = _runner(
        {
            scoped_list_command: (0, _orca_json_from_terminals(), ""),
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:wrong", "✳ successor")), ""),
            create_command: (0, _orca_create_json("term-new", "folder:wrong"), ""),
            close_command: (1, "", "close denied"),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "close failed") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 23


@pytest.mark.parametrize(
    "close_answer",
    [
        '{"ok":false,"error":{"message":"no such terminal"}}',
        '{"ok":true,"result":{"close":{"ptyKilled":false}}}',
        '{"ok":true}',
        "not json",
    ],
)
def test_spawn_successor_cleanup_close_not_confirmed_is_spawn_close_error(
    tmp_path: Path, close_answer: str
) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    scoped_list_command = ("orca", "terminal", "list", "--worktree", "folder:unit-a", "--json")
    runner = _runner(
        {
            scoped_list_command: (0, _orca_json_from_terminals(), ""),
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:wrong", "✳ successor")), ""),
            create_command: (0, _orca_create_json("term-new", "folder:wrong"), ""),
            close_command: (0, close_answer, ""),
        }
    )

    with pytest.raises(SuccessionError, match="close not confirmed") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.value.exit_code == SPAWN_CLOSE_ERROR


def test_spawn_successor_parse_error_after_handle_closes_terminal(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "✳ successor")),
                    "",
                ),
            ],
            create_command: (0, '{"ok":true,"result":{"terminal":{"handle":"term-new",', ""),
            close_command: (0, _CLOSE_OK, ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "invalid spawn JSON") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 21
    assert close_command in calls


def test_spawn_successor_parse_error_close_failure_is_reported(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "✳ successor")),
                    "",
                ),
            ],
            create_command: (0, '{"ok":true,"result":{"terminal":{"handle":"term-new",', ""),
            close_command: (1, "", "close denied"),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "invalid spawn JSON.*close failed") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 23


def test_spawn_successor_missing_worktree_after_handle_closes_terminal(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "✳ successor")),
                    "",
                ),
            ],
            create_command: (
                0,
                json.dumps({"ok": True, "result": {"terminal": {"handle": "term-new"}}}),
                "",
            ),
            close_command: (0, _CLOSE_OK, ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "missing worktreeId") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 21
    assert close_command in calls


def test_spawn_successor_rejects_invalid_create_json(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _LIST_COMMAND: (0, _orca_json_from_terminals(), ""),
            create_command: (0, "not json", ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "invalid spawn JSON") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 21


def test_spawn_successor_dry_run_only_builds_plan(tmp_path: Path) -> None:
    calls = []
    kickoff_path = tmp_path / "kickoff.md"
    initial_kickoff = "start here docs/runbooks/succession-boot-card.md\n"
    kickoff_path.write_text(initial_kickoff, encoding="utf-8")

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=initial_kickoff,
        root=str(tmp_path),
        title="successor",
        orca_runner=lambda command: calls.append(tuple(command)) or (1, "", "unexpected call"),
        dry_run=True,
        kickoff_path=kickoff_path,
    )

    assert report.status == "DRY_RUN"
    assert report.handle is None
    assert report.verified is False
    assert report.spawned_at is None
    assert "spawned_at" not in report.to_dict()
    assert kickoff_path.read_text(encoding="utf-8") == initial_kickoff
    assert report.command == _spawn_create_command(
        "folder:unit-a",
        initial_kickoff,
        str(tmp_path),
        "successor",
        kickoff_path=kickoff_path,
    )
    assert "expected_placement" not in report.verification
    assert calls == []


def test_spawn_successor_dry_run_text_kickoff_does_not_persist(tmp_path: Path) -> None:
    kickoff = "start here docs/runbooks/succession-boot-card.md"
    planned_path = _default_kickoff_path(str(tmp_path), "successor", kickoff)

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text=kickoff,
        root=str(tmp_path),
        title="successor",
        dry_run=True,
    )

    assert report.status == "DRY_RUN"
    assert _startup_command_kickoff_path(report.startup_command) == str(planned_path)
    assert not planned_path.exists()
    assert not planned_path.parent.exists()


def test_successor_dry_runs_leave_checkout_kickoff_count_unchanged(
    tmp_path: Path,
) -> None:
    kickoff_dir = _CHECKOUT_ROOT / ".orca" / "successor-kickoffs"
    before = (
        len(tuple(kickoff_dir.glob("successor-*.md")))
        if kickoff_dir.is_dir()
        else 0
    )

    for _ in range(2):
        report = spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            dry_run=True,
        )
        assert report.status == "DRY_RUN"

    after = (
        len(tuple(kickoff_dir.glob("successor-*.md")))
        if kickoff_dir.is_dir()
        else 0
    )
    assert after == before


def test_spawn_successor_reissued_handle_resolves_via_list(tmp_path: Path) -> None:
    kickoff_path = tmp_path / "kickoff.md"
    kickoff_path.write_text(
        "start here docs/runbooks/succession-boot-card.md\n", encoding="utf-8"
    )
    kickoff_text = kickoff_path.read_text(encoding="utf-8")
    create_command = _spawn_create_command(
        "folder:unit-a",
        kickoff_text,
        str(tmp_path),
        "successor",
        kickoff_path=kickoff_path,
    )
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (
                0,
                _orca_json_from_terminals(
                    _list_terminal("term-user", "folder:other", "shell"),
                    _list_terminal("term-predecessor", "folder:unit-a", "predecessor"),
                ),
                "",
            ),
            _LIST_COMMAND: [
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-user", "folder:other", "shell"),
                        _list_terminal("term-predecessor", "folder:unit-a", "predecessor"),
                    ),
                    "",
                ),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-user", "folder:other", "shell"),
                        _list_terminal("term-predecessor", "folder:unit-a", "predecessor"),
                        _list_terminal("term-reissued", "folder:unit-a", "⠂ successor"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    measured = "2026-12-04T20:10:01+09:00"
    with patch(
        "master_runtime.core.succession._measured_spawn_time",
        return_value=measured,
    ):
        report = spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text=kickoff_text,
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
            kickoff_path=kickoff_path,
        )

    assert report.status == "CREATED"
    assert report.handle == "term-reissued"
    assert report.handle_reissued is True
    assert report.verified is True
    assert report.verification["result"] == "MATCH_REISSUED"
    assert report.verification["reported_handle"] == "term-old"
    assert report.verification["liveness_check"] == "reissued handle is live+new+connected in requested worktree"
    assert report.verification["title_matched"] is True
    assert report.spawned_at == measured
    assert kickoff_path.read_text(encoding="utf-8").count(
        "Spawned at " + measured + " by master-succeed.\n"
    ) == 1


def test_spawn_successor_reissued_expected_placement_passes(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (
                0,
                _orca_json_from_terminals(_list_terminal("term-user", "folder:other", "shell")),
                "",
            ),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(_list_terminal("term-user", "folder:other", "shell")), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-user", "folder:other", "shell"),
                        _list_terminal("term-reissued", "folder:unit-a", "⠂ successor"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        expected_placement="id:folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.status == "CREATED"
    assert report.handle == "term-reissued"
    assert report.handle_reissued is True
    assert report.verification["result"] == "MATCH_REISSUED"
    assert report.verification["expected_placement"] == "id:folder:unit-a"


def test_spawn_successor_reissued_expected_placement_mismatch_closes_terminal(tmp_path: Path) -> None:
    calls = []
    with tempfile.TemporaryDirectory() as tmpdir:
        checkout = Path(tmpdir) / "checkout"
        checkout.mkdir()
        selector = "path:{0}".format(checkout)
        expected = "repoa::{0}".format(checkout)
        create_command = _spawn_create_command(selector, "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
        scoped_list_command = _scoped_list_command(selector)
        close_command = ("orca", "terminal", "close", "--terminal", "term-reissued", "--json")
        runner = _recording_runner(
            {
                scoped_list_command: [
                    (0, _orca_json_from_terminals(), ""),
                    (
                        0,
                        _orca_json_from_terminals(
                            _list_terminal("term-reissued", "repob::{0}".format(checkout), "⠂ successor")
                        ),
                        "",
                    ),
                    (
                        0,
                        _orca_json_from_terminals(
                            _list_terminal("term-reissued", "repob::{0}".format(checkout), "⠂ successor")
                        ),
                        "",
                    ),
                ],
                _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
                create_command: (0, _orca_create_json("term-old", "repoa::{0}".format(checkout)), ""),
                close_command: (0, _CLOSE_OK, ""),
            },
            calls,
        )

        with unittest.TestCase().assertRaisesRegex(SuccessionError, "placement mismatch") as raised:
            spawn_successor(
                workspace_selector=selector,
                expected_placement=expected,
                kickoff_text="start here docs/runbooks/succession-boot-card.md",
                root=str(tmp_path),
                title="successor",
                orca_runner=runner,
            )

    assert raised.exception.exit_code == SPAWN_PLACEMENT_MISMATCH
    assert "expected {0}, got repob::{1}".format(expected, checkout) in str(raised.exception)
    assert close_command in calls


def test_spawn_successor_live_handle_is_not_reissued(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "successor")), ""),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        }
    )

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.status == "CREATED"
    assert report.handle == "term-new"
    assert report.handle_reissued is False
    assert report.verification["result"] == "MATCH"
    assert report.verification["title_matched"] is True


def test_spawn_successor_stale_handle_zero_candidates_fails_closed(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(), ""),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24
    assert not any(command[:3] == ("orca", "terminal", "close") for command in calls)


def test_spawn_successor_stale_handle_ambiguous_candidates_fails_closed_without_close(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-a", "folder:unit-a", "successor"),
                        _list_terminal("term-b", "folder:unit-a", "successor"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24
    assert not any(command[:3] == ("orca", "terminal", "close") for command in calls)


def test_spawn_successor_stale_handle_title_narrows_candidates(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-shell", "folder:unit-a", "plain shell"),
                        _list_terminal("term-master", "folder:unit-a", "✳ successor"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.handle == "term-master"
    assert report.handle_reissued is True


def test_spawn_successor_snapshot_handle_is_not_trusted_as_live(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    preexisting = _list_terminal("term-recycled", "folder:unit-a", "user shell")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(preexisting), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(preexisting), ""),
                (0, _orca_json_from_terminals(preexisting), ""),
            ],
            create_command: (0, _orca_create_json("term-recycled", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24


def test_spawn_successor_single_candidate_without_title_match_fails_closed(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-other", "folder:unit-a", "plain shell")), ""),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24


def test_spawn_successor_new_terminal_in_other_worktree_is_not_adopted(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-elsewhere", "folder:other", "successor")), ""),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24


def test_spawn_successor_title_containment_collision_fails_closed(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "master-gen2")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-a", "folder:unit-a", "master-gen2-copy"),
                        _list_terminal("term-b", "folder:unit-a", "grandmaster-gen2"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="master-gen2",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24
    assert "2 new connected terminal(s) exist in worktree folder:unit-a (['term-a', 'term-b'])" in str(
        raised.exception
    )
    assert "0 of them carry pane title 'master-gen2' ([])" in str(raised.exception)


def test_spawn_successor_lone_substring_title_is_not_adopted(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "master-gen2")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(_list_terminal("term-copy", "folder:unit-a", "master-gen2-copy")), ""),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="master-gen2",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24


def test_reissued_title_matching_empty_pane_title_has_no_narrowed_candidates(tmp_path: Path) -> None:
    candidate = SessionInfo(
        handle="term-new",
        worktree_path=str(tmp_path),
        branch="",
        title="✳ successor",
        connected=True,
        worktree_id="folder:unit-a",
    )

    candidates, narrowed = _reissued_terminal_candidates(
        (candidate,), frozenset(), "folder:unit-a", ""
    )

    assert candidates == (candidate,)
    assert narrowed == ()


def test_spawn_successor_disconnected_reported_handle_is_not_live(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    dead = dict(_list_terminal("term-new", "folder:unit-a", "successor"), connected=False)
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(dead), ""),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24


def test_spawn_successor_disconnected_candidate_is_not_adopted(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    dead = dict(_list_terminal("term-dead", "folder:unit-a", "✳ successor"), connected=False)
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (0, _orca_json_from_terminals(dead), ""),
            ],
            create_command: (0, _orca_create_json("term-old", "folder:unit-a"), ""),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "stale") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 24


def test_spawn_successor_live_reported_handle_beats_ambient_candidates(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-new", "folder:unit-a", "successor"),
                        _list_terminal("term-bystander", "folder:unit-a", "successor"),
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        }
    )

    report = spawn_successor(
        workspace_selector="folder:unit-a",
        kickoff_text="start here docs/runbooks/succession-boot-card.md",
        root=str(tmp_path),
        title="successor",
        orca_runner=runner,
    )

    assert report.status == "CREATED"
    assert report.handle == "term-new"
    assert report.handle_reissued is False
    assert report.verification["result"] == "MATCH"


def test_spawn_successor_liveness_list_failure_close_failure_is_reported(tmp_path: Path) -> None:
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    runner = _runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (1, "", "orca offline"),
                (
                    0,
                    _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "✳ successor")),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
            close_command: (1, "", "close denied"),
        }
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "spawn liveness list failed.*close failed") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 23


def test_find_sessions_skips_entries_without_handle() -> None:
    runner = _runner(
        {
            _LIST_COMMAND: (
                0,
                _orca_json_from_terminals(
                    {"worktreePath": "/repo/broken", "connected": True, "title": "no handle"},
                    _list_terminal("term-ok", "folder:unit-a", "fine"),
                ),
                "",
            ),
        }
    )

    sessions = find_sessions(runner)

    assert [session.handle for session in sessions] == ["term-ok"]


def test_spawn_successor_precheck_list_failure_blocks_create(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    runner = _recording_runner(
        {
            _LIST_COMMAND: (1, "", "orca offline"),
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "spawn precheck list failed") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 25
    assert create_command not in calls


def test_spawn_successor_liveness_list_failure_closes_terminal(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-new", "--json")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (1, "", "orca offline"),
                (
                    0,
                    _orca_json_from_terminals(_list_terminal("term-new", "folder:unit-a", "✳ successor")),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-new", "folder:unit-a"), ""),
            close_command: (0, _CLOSE_OK, ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(SuccessionError, "spawn liveness list failed.*closed terminal") as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 25
    assert close_command in calls


def test_spawn_successor_cleanup_does_not_close_recycled_handle_without_title_ownership(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-recycled", "--json")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (1, "", "orca offline"),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-recycled", "folder:unit-a", "unrelated terminal")
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-recycled", "folder:unit-a"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError,
        "spawn liveness list failed.*not closed",
    ) as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 25
    assert close_command not in calls


def test_spawn_successor_cleanup_closes_recycled_handle_with_confirmed_title_ownership(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-recycled", "--json")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (1, "", "orca offline"),
                (
                    0,
                    _orca_json_from_terminals(
                        _list_terminal("term-recycled", "folder:unit-a", "● successor")
                    ),
                    "",
                ),
            ],
            create_command: (0, _orca_create_json("term-recycled", "folder:unit-a"), ""),
            close_command: (0, _CLOSE_OK, ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError,
        "spawn liveness list failed.*closed terminal",
    ) as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 25
    assert close_command in calls


def test_spawn_successor_cleanup_does_not_close_disconnected_confirmed_handle(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-recycled", "--json")
    disconnected_confirmed = {
        "handle": "term-recycled",
        "worktreeId": "folder:unit-a",
        "worktreePath": str(tmp_path),
        "connected": False,
        "title": "✳ successor",
    }
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(), ""),
                (1, "", "orca offline"),
                (0, _orca_json_from_terminals(disconnected_confirmed), ""),
            ],
            create_command: (0, _orca_create_json("term-recycled", "folder:unit-a"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError,
        "spawn liveness list failed.*not closed",
    ) as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 25
    assert close_command not in calls


def test_spawn_successor_liveness_list_failure_does_not_close_preexisting_handle(tmp_path: Path) -> None:
    calls = []
    create_command = _spawn_create_command("folder:unit-a", "start here docs/runbooks/succession-boot-card.md", str(tmp_path), "successor")
    close_command = ("orca", "terminal", "close", "--terminal", "term-recycled", "--json")
    preexisting = _list_terminal("term-recycled", "folder:unit-a", "user shell")
    runner = _recording_runner(
        {
            _GLOBAL_SNAPSHOT_FIXTURE: (0, _orca_json_from_terminals(preexisting), ""),
            _LIST_COMMAND: [
                (0, _orca_json_from_terminals(preexisting), ""),
                (1, "", "orca offline"),
            ],
            create_command: (0, _orca_create_json("term-recycled", "folder:unit-a"), ""),
        },
        calls,
    )

    with unittest.TestCase().assertRaisesRegex(
        SuccessionError,
        "spawn liveness list failed.*pre-existing",
    ) as raised:
        spawn_successor(
            workspace_selector="folder:unit-a",
            kickoff_text="start here docs/runbooks/succession-boot-card.md",
            root=str(tmp_path),
            title="successor",
            orca_runner=runner,
        )

    assert raised.exception.exit_code == 25
    assert close_command not in calls


@skip_windows_exec_surface
def test_cli_check_duplicates_outputs_json() -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "check-duplicates",
            "--self-handle",
            "term-u8",
            "--marker",
            "u8-recovery",
            "--json",
            "--fixture-json",
            ORCA_LIST_JSON,
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == EXIT_DUPLICATES
    payload = json.loads(result.stdout)
    assert [item["handle"] for item in payload["duplicates"]] == ["term-u8-shadow"]
    assert payload["duplicates"][0]["worktree_id"] == "repo:u8"
    assert payload["duplicates"][0]["reason"] == "same_seat"


def _fake_orca_listing(path: Path, terminals_json: str) -> None:
    path.write_text(
        '#!/usr/bin/env bash\n'
        'case "$*" in\n'
        '  "terminal list --json") printf \'%s\\n\' \'{0}\' ;;\n'
        '  *) exit 1 ;;\n'
        'esac\n'.format(terminals_json.replace("'", "'\\''")),
        encoding="utf-8",
    )
    path.chmod(0o755)


def _run_check_duplicates_via_path(
    tmp_path: Path,
    bin_dir: Path,
    self_handle: str,
    marker: str,
    expect_predecessor: Optional[str] = None,
) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ)
    env["PATH"] = "{0}:{1}".format(bin_dir, env["PATH"])
    argv = [
        str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
        "check-duplicates",
        "--self-handle",
        self_handle,
        "--marker",
        marker,
        "--json",
    ]
    if expect_predecessor:
        argv.extend(["--expect-predecessor", expect_predecessor])
    return subprocess.run(
        argv,
        cwd=tmp_path,
        env=env,
        check=False,
        capture_output=True,
        text=True,
    )


@skip_windows_exec_surface
def test_check_duplicates_seat_axis_rows_against_stub_orca(tmp_path: Path) -> None:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    orca_path = bin_dir / "orca"

    # Row: the caller alone gives an empty list.
    _fake_orca_listing(
        orca_path,
        _orca_json_from_terminals(
            {
                "handle": "term-self",
                "ptyId": "pty-self",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "seat master",
            }
        ),
    )
    result = _run_check_duplicates_via_path(tmp_path, bin_dir, "term-self", "no-match")
    assert result.returncode == 0
    assert json.loads(result.stdout)["duplicates"] == []

    # Row: a second agent terminal in the same seat is reported, and the
    # caller is never reported.
    _fake_orca_listing(
        orca_path,
        _orca_json_from_terminals(
            {
                "handle": "term-self",
                "ptyId": "pty-self",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "seat master",
            },
            {
                "handle": "term-predecessor",
                "ptyId": "pty-predecessor",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "predecessor in the same seat",
                "agentIdentity": "claude",
            },
        ),
    )
    result = _run_check_duplicates_via_path(tmp_path, bin_dir, "term-self", "no-match")
    assert result.returncode == EXIT_DUPLICATES
    handles = [item["handle"] for item in json.loads(result.stdout)["duplicates"]]
    assert handles == ["term-predecessor"]
    assert "term-self" not in handles

    # Row: a terminal in another workspace is not reported.
    _fake_orca_listing(
        orca_path,
        _orca_json_from_terminals(
            {
                "handle": "term-self",
                "ptyId": "pty-self",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "seat master",
            },
            {
                "handle": "term-other",
                "ptyId": "pty-other",
                "worktreeId": "repo:other-seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/other-seat",
                "branch": "feat/other-seat",
                "connected": True,
                "title": "unrelated workspace",
            },
        ),
    )
    result = _run_check_duplicates_via_path(tmp_path, bin_dir, "term-self", "no-match")
    assert result.returncode == 0
    assert json.loads(result.stdout)["duplicates"] == []


@skip_windows_exec_surface
def test_cli_check_duplicates_exits_2_when_self_handle_missing(tmp_path: Path) -> None:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _fake_orca_listing(
        bin_dir / "orca",
        _orca_json_from_terminals(
            {
                "handle": "term-other",
                "ptyId": "pty-other",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "other pane",
                "agentIdentity": "claude",
            }
        ),
    )

    result = _run_check_duplicates_via_path(tmp_path, bin_dir, "term-self-rotated", "no-match")

    assert result.returncode == 2
    assert result.stderr.strip() == "self handle not in the terminal list"


@skip_windows_exec_surface
def test_cli_check_duplicates_excludes_shell_terminal_in_same_seat(tmp_path: Path) -> None:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _fake_orca_listing(
        bin_dir / "orca",
        _orca_json_from_terminals(
            {
                "handle": "term-self",
                "ptyId": "pty-self",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "seat master",
                "agentIdentity": "claude",
            },
            {
                "handle": "term-shell",
                "ptyId": "pty-shell",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "zsh",
            },
        ),
    )

    result = _run_check_duplicates_via_path(tmp_path, bin_dir, "term-self", "no-match")

    assert result.returncode == 0
    assert json.loads(result.stdout)["duplicates"] == []


@skip_windows_exec_surface
def test_cli_check_duplicates_expect_predecessor_excludes_and_reports_expected(
    tmp_path: Path,
) -> None:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _fake_orca_listing(
        bin_dir / "orca",
        _orca_json_from_terminals(
            {
                "handle": "term-self",
                "ptyId": "pty-self",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "seat master",
                "agentIdentity": "claude",
            },
            {
                "handle": "term-predecessor",
                "ptyId": "pty-predecessor",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "predecessor, expected until handshake",
                "agentIdentity": "claude",
            },
        ),
    )

    result = _run_check_duplicates_via_path(
        tmp_path, bin_dir, "term-self", "no-match", expect_predecessor="term-predecessor"
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert payload["duplicates"] == []
    assert payload["expected_predecessor"]["handle"] == "term-predecessor"


@skip_windows_exec_surface
def test_cli_check_duplicates_marker_match_with_worktree_id_is_reported(tmp_path: Path) -> None:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _fake_orca_listing(
        bin_dir / "orca",
        _orca_json_from_terminals(
            {
                "handle": "term-self",
                "ptyId": "pty-self",
                "worktreeId": "repo:seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/seat",
                "branch": "feat/seat",
                "connected": True,
                "title": "seat master",
                "agentIdentity": "claude",
            },
            {
                "handle": "term-other-seat",
                "ptyId": "pty-other-seat",
                "worktreeId": "repo:other-seat",
                "worktreePath": "/repo/mogui-ADE-orchestrator/other-seat",
                "branch": "feat/other-seat",
                "connected": True,
                "title": "unrelated seat, but shares the marker",
                "sessionId": "shared-session-marker",
            },
        ),
    )

    result = _run_check_duplicates_via_path(
        tmp_path, bin_dir, "term-self", "shared-session-marker"
    )

    assert result.returncode == EXIT_DUPLICATES
    payload = json.loads(result.stdout)
    assert [item["handle"] for item in payload["duplicates"]] == ["term-other-seat"]
    assert payload["duplicates"][0]["reason"] == "marker"


@skip_windows_exec_surface
def test_cli_spawn_dry_run_outputs_json(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--title",
            "successor",
            "--dry-run",
            "--json",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert payload["status"] == "DRY_RUN"
    assert payload["verification"]["fail_closed_action"] == "terminal close on mismatch"
    assert "expected_placement" not in payload["verification"]


@skip_windows_exec_surface
def test_cli_spawn_dry_run_resolves_recorded_seat_path(tmp_path: Path) -> None:
    seat_path = tmp_path / "workspace"
    seat_path.mkdir()
    config = tmp_path / "instance-runtime.json"
    config.write_text(
        json.dumps({"master_seat_path": str(seat_path)}), encoding="utf-8"
    )
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-current",
            "worktreeId": "repo:current::{0}".format(seat_path),
            "worktreePath": str(seat_path),
            "connected": True,
            "title": "current master",
        }
    )
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--title",
            "successor",
            "--dry-run",
            "--json",
            "--fixture-json",
            fixture,
        ],
        check=False,
        capture_output=True,
        text=True,
        env={
            **os.environ,
            "INSTANCE_RUNTIME_CONFIG": str(config),
            "MOGUI_MASTER_SEAT_PATH": "",
        },
    )

    assert result.returncode == 0, result.stderr
    payload = json.loads(result.stdout)
    assert payload["status"] == "DRY_RUN"
    assert payload["requested_worktree"] == "id:repo:current::{0}".format(seat_path)


@skip_windows_exec_surface
def test_cli_spawn_dry_run_outputs_expected_placement(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--expected-placement",
            "id:folder:unit-a",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--title",
            "successor",
            "--dry-run",
            "--json",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert payload["status"] == "DRY_RUN"
    assert payload["verification"]["expected_placement"] == "id:folder:unit-a"


@skip_windows_exec_surface
def test_cli_spawn_uses_agent_specific_default_model(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--agent",
            "codex",
            "--title",
            "successor",
            "--dry-run",
            "--json",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert "codex --model gpt-5.6-sol" in payload["startup_command"]


@skip_windows_exec_surface
def test_cli_spawn_uses_claude_fable_5_2_default_model(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--agent",
            "claude",
            "--title",
            "successor",
            "--dry-run",
            "--json",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert "claude --model claude-fable-5-2" in payload["startup_command"]


@skip_windows_exec_surface
def test_cli_spawn_explicit_model_overrides_claude_default(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--agent",
            "claude",
            "--model",
            "claude-opus-5-5",
            "--title",
            "successor",
            "--dry-run",
            "--json",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert "claude --model claude-opus-5-5" in payload["startup_command"]


@skip_windows_exec_surface
def test_cli_spawn_requires_model_for_unknown_agent(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-text",
            "start here docs/runbooks/succession-boot-card.md",
            "--root",
            str(tmp_path),
            "--agent",
            "custom-agent",
            "--title",
            "successor",
            "--dry-run",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 2
    assert "--model is required for agent custom-agent" in result.stderr


@skip_windows_exec_surface
def test_cli_spawn_refuses_kickoff_without_boot_card_path(tmp_path: Path) -> None:
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "spawn",
            "--workspace-selector",
            "folder:unit-a",
            "--kickoff-text",
            "start here",
            "--root",
            str(tmp_path),
            "--title",
            "successor",
            "--dry-run",
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == SPAWN_KICKOFF_MISSING_BOOT_CARD
    assert "docs/runbooks/succession-boot-card.md" in result.stderr


@skip_windows_exec_surface
def test_cli_retire_accepts_explicit_target_handle() -> None:
    fixture = _orca_json_from_terminals(
        {
            "handle": "term-self",
            "ptyId": "pty-self",
            "worktreePath": "/repo/mogui-ADE-orchestrator/u9-succession",
            "branch": "feat/u9-succession",
            "connected": True,
            "title": "u9 successor",
        },
        {
            "handle": "term-u8",
            "ptyId": "pty-u8",
            "worktreePath": "",
            "branch": "",
            "connected": True,
            "title": "conversation summary rewrote this pane title",
        },
    )
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "retire",
            "--self-handle",
            "term-self",
            "--target-handle",
            "term-u8",
            "--json",
            "--fixture-json",
            fixture,
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert payload["status"] == "DRY_RUN"
    assert payload["target_handle"] == "term-u8"


def _runner(responses):
    last_scoped_response = None
    global_snapshot_reused = False

    def run(command: Sequence[str]) -> Tuple[int, str, str]:
        nonlocal global_snapshot_reused, last_scoped_response
        key = tuple(command)
        if (
            key == _LIST_COMMAND
            and _GLOBAL_SNAPSHOT_FIXTURE in responses
            and last_scoped_response is not None
            and not global_snapshot_reused
        ):
            # Tests that exercise spawn_successor's global pre-create snapshot
            # opt in explicitly, without consuming the bare-list sequence.
            global_snapshot_reused = True
            return responses[_GLOBAL_SNAPSHOT_FIXTURE]
        if key not in responses and _is_scoped_terminal_list(command) and _LIST_COMMAND in responses:
            # Reuse bare-list fixtures only after applying the requested
            # worktree selector, so tests cannot hide a wrong selector.
            response = responses[_LIST_COMMAND]
            if isinstance(response, list):
                response = response.pop(0)
            last_scoped_response = response
            return _filter_scoped_response(response, command[4])
        response = responses[key]
        if isinstance(response, list):
            response = response.pop(0)
        if _is_scoped_terminal_list(command):
            last_scoped_response = response
        return response

    return run


def test_runner_does_not_shadow_explicit_global_list_fixture() -> None:
    scoped_list_command = (
        "orca",
        "terminal",
        "list",
        "--worktree",
        "folder:unit-a",
        "--json",
    )
    scoped_response = (0, _orca_json_from_terminals(), "")
    first_global_response = (
        0,
        _orca_json_from_terminals(_list_terminal("term-global", "folder:other", "shell")),
        "",
    )
    runner = _runner(
        {
            scoped_list_command: scoped_response,
            _LIST_COMMAND: [first_global_response],
        }
    )

    assert runner(scoped_list_command) == scoped_response
    assert runner(_LIST_COMMAND) == first_global_response


def _is_scoped_terminal_list(command: Sequence[str]) -> bool:
    return (
        len(command) >= 5
        and tuple(command[:3]) == ("orca", "terminal", "list")
        and command[3] == "--worktree"
        and command[-1] == "--json"
    )


def _scoped_list_command(selector: str) -> Tuple[str, ...]:
    return (
        "orca",
        "terminal",
        "list",
        "--worktree",
        selector,
        "--json",
    )


def _filter_scoped_response(response, selector: str):
    code, stdout, stderr = response
    if code != 0:
        return response
    payload = json.loads(stdout)
    result = payload.get("result")
    terminals = result.get("terminals") if isinstance(result, dict) else None
    if not isinstance(terminals, list):
        return response
    payload["result"]["terminals"] = [
        terminal
        for terminal in terminals
        if _fixture_worktree_matches(terminal, selector)
    ]
    return code, json.dumps(payload), stderr


def _fixture_worktree_matches(terminal: dict, selector: str) -> bool:
    requested = selector.removeprefix("id:")
    for key in ("worktreeId", "worktree_id", "worktreePath", "worktree_path"):
        value = terminal.get(key)
        if value and str(value).removeprefix("id:") == requested:
            return True
    return False


def _recording_runner(responses, calls):
    base = _runner(responses)

    def run(command: Sequence[str]) -> Tuple[int, str, str]:
        calls.append(tuple(command))
        return base(command)

    return run


def _orca_json_with_handles(*items) -> str:
    return _orca_json_from_terminals(
        *(
            {
                "handle": handle,
                "ptyId": handle + "-pty",
                "worktreeId": "repo:" + marker,
                "worktreePath": "/repo/mogui-ADE-orchestrator/" + marker,
                "branch": "feat/" + marker,
                "connected": True,
                "title": marker + " master",
            }
            for handle, marker in items
        )
    )


def _orca_json_from_terminals(*terminals) -> str:
    return json.dumps({"ok": True, "result": {"terminals": list(terminals)}})


def _list_terminal(handle: str, worktree_id: str, title: str) -> dict:
    return {
        "handle": handle,
        "worktreeId": worktree_id,
        "worktreePath": str(Path.cwd()),
        "connected": True,
        "title": title,
    }


def _orca_create_json(handle: str, worktree_id: str) -> str:
    return json.dumps(
        {
            "ok": True,
            "result": {
                "terminal": {
                    "handle": handle,
                    "worktreeId": worktree_id,
                    "title": "successor",
                }
            },
        }
    )


def test_default_orca_runner_uses_the_long_timeout_not_the_probe_default() -> None:
    # `orca terminal create`/`close` mutate state and ran with no timeout at
    # all before this runner existed; they must not inherit the 30s bound
    # sized for a read-only boot probe.
    seen = {}

    def fake_run_process(command, cwd, timeout_seconds=None, **kwargs):
        seen["timeout_seconds"] = timeout_seconds
        return ProcessResult(argv=tuple(command), returncode=0, stdout="", stderr="")

    with patch("master_runtime.core.succession.run_process", fake_run_process):
        _default_orca_runner(("orca", "terminal", "create"))

    assert seen["timeout_seconds"] == DEFAULT_PROCESS_TIMEOUT_SECONDS
    assert seen["timeout_seconds"] > 30


def _spawn_create_command(
    selector: str,
    kickoff: str,
    root: str,
    title: str,
    model: str = "claude-fable-5-2",
    kickoff_path: str | Path | None = None,
):
    effective_kickoff_path = (
        Path(kickoff_path).expanduser().resolve(strict=False)
        if kickoff_path is not None
        else _next_kickoff_path(_default_kickoff_path(root, title, kickoff), kickoff)
    )
    return (
        "orca",
        "terminal",
        "create",
        "--worktree",
        selector,
        "--title",
        title,
        "--command",
        _spawn_startup_command(root, model, effective_kickoff_path, "claude"),
        "--json",
    )


def load_tests(loader, tests, pattern):
    suite = unittest.TestSuite()
    for name, value in sorted(globals().items()):
        if name.startswith("test_") and callable(value):
            suite.addTest(unittest.FunctionTestCase(value))
    return suite


def test_retire_requires_all_exact_criteria_to_match() -> None:
    # BUG-07: a recycled handle must not select a session with another pty id.
    runner = _runner(
        {
            _LIST_COMMAND: (
                0,
                _orca_json_from_terminals(
                    {"handle": "term-self", "ptyId": "pty-self", "title": "me"},
                    {"handle": "term-u8", "ptyId": "pty-recycled", "title": "other"},
                ),
                "",
            ),
        }
    )

    report = retire_predecessor(
        predecessor_selector="",
        self_handle="term-self",
        target_handle="term-u8",
        target_pty_id="pty-original",
        orca_runner=runner,
        execute=False,
    )

    assert report.status == "REFUSED"
    assert report.candidates == ()


_UNCONFIRMED_CLOSE_OUTPUTS = (
    '{"ok":false}',
    '{"ok":true,"result":{"close":{"handle":"term-u8","ptyKilled":false}}}',
    '{"ok":true,"result":{"ptyKilled":true}}',
    '{"ok":true,"result":{"close":{}}}',
    '{"ok":true}',
    "not json",
)


def test_retire_refuses_unconfirmed_close_output() -> None:
    # BUG-08: exit 0 from close is not enough; ok and ptyKilled must be true.
    # Zero-argument on purpose: load_tests wraps it in FunctionTestCase, which passes no arguments.
    for close_stdout in _UNCONFIRMED_CLOSE_OUTPUTS:
        _assert_close_output_refused(close_stdout)


def _assert_close_output_refused(close_stdout: str) -> None:
    close =("orca", "terminal", "close", "--terminal", "term-u8", "--json")
    runner = _runner(
        {
            _LIST_COMMAND: [
                (0, _orca_json_with_handles(("term-self", "me"), ("term-u8", "u8-recovery")), ""),
                (0, _orca_json_with_handles(("term-self", "me")), ""),
            ],
            close: (0, close_stdout, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="u8-recovery",
        self_handle="term-self",
        expected_substr="u8-recovery",
        orca_runner=runner,
        execute=True,
    )

    assert report.status == "REFUSED", close_stdout
    assert report.closed is False, close_stdout


# Measured `orca terminal close --terminal <h> --json` response.
_MEASURED_CLOSE_JSON = (
    '{"id":"req-1","ok":true,"result":{"close":{"handle":"term_1","tabId":"tab-1",'
    '"ptyKilled":true}},"_meta":{"runtimeId":"rt-1"}}'
)


def test_retire_confirms_the_measured_orca_close_payload() -> None:
    close = ("orca", "terminal", "close", "--terminal", "term-u8", "--json")
    runner = _runner(
        {
            _LIST_COMMAND: [
                (0, _orca_json_with_handles(("term-self", "me"), ("term-u8", "u8-recovery")), ""),
                (0, _orca_json_with_handles(("term-self", "me")), ""),
            ],
            close: (0, _MEASURED_CLOSE_JSON, ""),
        }
    )

    report = retire_predecessor(
        predecessor_selector="u8-recovery",
        self_handle="term-self",
        expected_substr="u8-recovery",
        orca_runner=runner,
        execute=True,
    )

    assert report.status != "REFUSED"
    assert report.closed is True


@skip_windows_exec_surface
def test_cli_retire_exits_nonzero_on_refusal() -> None:
    # BUG-08: a REFUSED retire must not exit 0.
    fixture = _orca_json_from_terminals(
        {"handle": "term-self", "ptyId": "pty-self", "title": "me"},
    )
    result = subprocess.run(
        [
            str(Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"),
            "retire",
            "--self-handle",
            "term-self",
            "--target-handle",
            "term-missing",
            "--execute",
            "--json",
            "--fixture-json",
            fixture,
        ],
        check=False,
        capture_output=True,
        text=True,
    )

    assert json.loads(result.stdout)["status"] == "REFUSED"
    assert result.returncode == 3
