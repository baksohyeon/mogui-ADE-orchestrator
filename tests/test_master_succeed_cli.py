"""`master-succeed check-duplicates` exit code: non-zero exactly when `duplicates` is non-empty."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

from windows_exec_surface import skip_windows_exec_surface

from master_runtime.core.succession_boot import EXIT_DUPLICATES

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "master-succeed"
SELF = {"handle": "term-self", "ptyId": "pty-self", "worktreeId": "repo:seat", "connected": True,
        "title": "seat master", "agentIdentity": "claude"}
SECOND = {"handle": "term-second", "ptyId": "pty-second", "worktreeId": "repo:seat", "connected": True,
          "title": "second agent", "agentIdentity": "claude"}


def _run_check(tmp_path: Path, *terminals: dict) -> subprocess.CompletedProcess[str]:
    listing = json.dumps({"ok": True, "result": {"terminals": list(terminals)}})
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    orca = bin_dir / "orca"
    orca.write_text("#!/usr/bin/env bash\nprintf '%s\\n' '" + listing + "'\n", encoding="utf-8")
    orca.chmod(0o755)
    env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"]}
    return subprocess.run(
        [str(SCRIPT), "check-duplicates", "--self-handle", "term-self", "--marker", "no-match", "--json"],
        cwd=tmp_path, env=env, check=False, capture_output=True, text=True,
    )


@skip_windows_exec_surface
def test_check_duplicates_exits_with_the_duplicates_code_and_keeps_the_json(tmp_path: Path) -> None:
    result = _run_check(tmp_path, SELF, SECOND)

    assert result.returncode == EXIT_DUPLICATES
    duplicates = json.loads(result.stdout)["duplicates"]
    assert [d["handle"] for d in duplicates] == ["term-second"]
    assert duplicates[0]["reason"] == "same_seat"


@skip_windows_exec_surface
def test_check_duplicates_exits_zero_when_no_duplicate(tmp_path: Path) -> None:
    result = _run_check(tmp_path, SELF)

    assert result.returncode == 0
    assert json.loads(result.stdout)["duplicates"] == []
