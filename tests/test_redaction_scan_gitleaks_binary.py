"""The scanner calls a real gitleaks binary, never a mise shim (card mgm-2fzl).

A mise shim resolves the global mise config and can spawn rustup before it
execs, which stalled one scan for about 25 minutes on a loaded host. These
tests build every executable under a temporary directory: a shim that records
that it ran and a fake gitleaks that records its calls. The fake always exits
non-zero, so the scan itself fails; what is pinned is which binary it chose.
"""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path

import pytest

from test_redaction_scan_commit_messages import _repo_with_commits

from windows_exec_surface import skip_windows_exec_surface

SYSTEM_PATH = "/usr/bin:/bin"

# These tests need PATH to hold no other gitleaks or mise; a host that ships
# one in the system directories would be picked first and hide the case.
pytestmark = [
    skip_windows_exec_surface,
    pytest.mark.skipif(
        shutil.which("gitleaks", path=SYSTEM_PATH) is not None
        or shutil.which("mise", path=SYSTEM_PATH) is not None,
        reason="the system directories already provide gitleaks or mise",
    ),
]


def _executable(path: Path, body: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return path


def _scan(repo: Path, path_dirs: list[Path]) -> subprocess.CompletedProcess:
    env = {
        "PATH": ":".join([*map(str, path_dirs), SYSTEM_PATH]),
        "HOME": str(repo.parent / "test-home"),
        "REDACTION_PYTHON": sys.executable,
    }
    return subprocess.run(
        ["bash", str(repo / "scripts" / "redaction-scan.sh")],
        cwd=repo,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def _shim(root: Path, marker: Path) -> Path:
    shims = root / "home" / ".local" / "share" / "mise" / "shims"
    _executable(shims / "gitleaks", f'#!/bin/sh\necho shim >> "{marker}"\nsleep 30\nexit 99\n')
    return shims


def _fake(directory: Path, log: Path) -> Path:
    return _executable(directory / "gitleaks", f'#!/bin/sh\necho "$1" >> "{log}"\nexit 3\n')


def test_real_gitleaks_wins_over_an_earlier_mise_shim(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["plain change"])
    marker, log = tmp_path / "shim.log", tmp_path / "real.log"
    shims = _shim(tmp_path, marker)
    _fake(tmp_path / "real-bin", log)

    _scan(repo, [shims, tmp_path / "real-bin"])

    assert not marker.exists(), "the mise shim ran"
    assert log.exists() and log.read_text(encoding="utf-8").strip(), "the real binary never ran"


def test_relative_path_entry_is_resolved_against_the_repository(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["plain change"])
    log = tmp_path / "real.log"
    _fake(tmp_path / "real-bin", log)

    _scan(repo, [Path("../real-bin")])

    assert log.exists() and log.read_text(encoding="utf-8").strip(), "the relative PATH entry was skipped"


def test_mise_which_is_used_when_only_a_shim_is_on_path(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["plain change"])
    marker, log = tmp_path / "shim.log", tmp_path / "real.log"
    shims = _shim(tmp_path, marker)
    real = _fake(tmp_path / "mise-install", log)
    mise_bin = tmp_path / "mise-bin"
    _executable(mise_bin / "mise", f'#!/bin/sh\n[ "$1" = which ] && echo "{real}"\n')

    _scan(repo, [shims, mise_bin])

    assert not marker.exists(), "the mise shim ran"
    assert log.exists() and log.read_text(encoding="utf-8").strip(), "mise which result never ran"


def test_only_a_shim_and_no_mise_fails_closed(tmp_path: Path) -> None:
    repo = _repo_with_commits(tmp_path, ["plain change"])
    marker = tmp_path / "shim.log"
    shims = _shim(tmp_path, marker)

    result = _scan(repo, [shims])

    assert result.returncode == 2, result.stdout + result.stderr
    assert "gitleaks is not on PATH" in result.stderr
    assert not marker.exists(), "the mise shim ran"
