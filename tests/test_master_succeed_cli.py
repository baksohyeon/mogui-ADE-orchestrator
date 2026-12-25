"""`master-succeed check-duplicates` exit code: non-zero exactly when `duplicates` is non-empty."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

from windows_exec_surface import skip_windows_exec_surface

from master_runtime.core.succession_boot import EXIT_DUPLICATES

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"
SELF_HANDLE = "term-self"
SECOND_HANDLE = "term-second"
THIRD_HANDLE = "term-third"
SEAT = "repo:seat"
AGENT = "claude"
SELF = {"handle": SELF_HANDLE, "ptyId": "pty-self", "worktreeId": SEAT, "connected": True,
        "title": "seat master", "agentIdentity": AGENT}
SECOND = {"handle": SECOND_HANDLE, "ptyId": "pty-second", "worktreeId": SEAT, "connected": True,
          "title": "second agent", "agentIdentity": AGENT}
THIRD = {"handle": THIRD_HANDLE, "ptyId": "pty-third", "worktreeId": SEAT, "connected": True,
         "title": "third agent", "agentIdentity": AGENT}


def _run_check(
    tmp_path: Path, *terminals: dict, extra_args: tuple[str, ...] = (),
) -> subprocess.CompletedProcess[str]:
    listing = json.dumps({"ok": True, "result": {"terminals": list(terminals)}})
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    orca = bin_dir / "orca"
    orca.write_text("#!/usr/bin/env bash\nprintf '%s\\n' '" + listing + "'\n", encoding="utf-8")
    orca.chmod(0o755)
    env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"]}
    return subprocess.run(
        [str(SCRIPT), "check-duplicates", "--self-handle", SELF_HANDLE, "--marker", "no-match", "--json",
         *extra_args],
        cwd=tmp_path, env=env, check=False, capture_output=True, text=True,
    )


def test_the_published_duplicates_exit_code_is_42() -> None:
    assert EXIT_DUPLICATES == 42  # the literal is documented in the defense inventory


@skip_windows_exec_surface
def test_check_duplicates_exits_with_the_duplicates_code_and_keeps_the_json(tmp_path: Path) -> None:
    result = _run_check(tmp_path, SELF, SECOND)

    assert result.returncode == EXIT_DUPLICATES
    duplicates = json.loads(result.stdout)["duplicates"]
    assert [d["handle"] for d in duplicates] == [SECOND_HANDLE]
    assert duplicates[0]["reason"] == "same_seat"


@skip_windows_exec_surface
def test_expect_predecessor_is_reported_apart_and_a_third_agent_still_exits_with_the_duplicates_code(
    tmp_path: Path,
) -> None:
    result = _run_check(tmp_path, SELF, SECOND, THIRD, extra_args=("--expect-predecessor", SECOND_HANDLE))

    assert result.returncode == EXIT_DUPLICATES
    payload = json.loads(result.stdout)
    assert [d["handle"] for d in payload["duplicates"]] == [THIRD_HANDLE]
    assert payload["expected_predecessor"]["handle"] == SECOND_HANDLE


@skip_windows_exec_surface
def test_expect_predecessor_alone_exits_zero_with_an_empty_duplicates_list(tmp_path: Path) -> None:
    result = _run_check(tmp_path, SELF, SECOND, extra_args=("--expect-predecessor", SECOND_HANDLE))

    assert result.returncode == 0
    payload = json.loads(result.stdout)
    assert payload["duplicates"] == [] and payload["expected_predecessor"]["handle"] == SECOND_HANDLE


@skip_windows_exec_surface
def test_check_duplicates_exits_zero_when_no_duplicate(tmp_path: Path) -> None:
    result = _run_check(tmp_path, SELF)

    assert result.returncode == 0
    assert json.loads(result.stdout)["duplicates"] == []
