"""Property tests for inbox-monitor (BUG-16, fix #539).

Each test name carries its finding id, so `-k bug16` selects one finding.

BUG-16: `inbox-monitor --once` exited 0 after a failed read.

The script is extensionless, so it loads through `SourceFileLoader`. Each
property drives a public entry point with fakes (no real Orca).
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import subprocess
import sys
import tempfile
from collections.abc import Sequence
from pathlib import Path
from types import ModuleType

import pytest

from property_support import check_property

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "master-ops" / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))


def _load_script(name: str) -> ModuleType:
    """Load an extensionless script under master-ops/scripts as a fresh module."""

    path = SCRIPTS_DIR / name
    loader = importlib.machinery.SourceFileLoader(f"property_{name.replace('-', '_')}", str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


# ---------------------------------------------------------------------------
# BUG-16: inbox-monitor --once exits 0 only for a successful read.
# ---------------------------------------------------------------------------

OK_EMPTY = '{"ok":true,"result":{"messages":[]}}'
OK_MESSAGE = '{"ok":true,"result":{"messages":[{"id":"msg_1","type":"worker_done","from":"w1","subject":"s"}]}}'
KEEPALIVE = '{"_keepalive":true,"elapsedMs":15002}'


class _Timeout:
    """Marks an answer where the orca call itself times out."""


class _Missing:
    """Marks an answer where the orca binary cannot be started."""


# (label, orca exit code, stdout or an exception marker, is a successful read)
ORCA_ANSWERS = (
    ("ok-empty", 0, OK_EMPTY, True),
    ("ok-message", 0, OK_MESSAGE, True),
    ("ok-after-keepalive", 0, KEEPALIVE + "\n" + OK_EMPTY, True),
    ("runtime-unavailable-exit1", 1, '{"ok":false,"error":"runtime_unavailable"}', False),
    ("runtime-unavailable-exit0", 0, '{"ok":false,"error":"runtime_unavailable"}', False),
    ("error-object", 0, '{"ok":false,"error":{"code":"run_not_found","message":"no such run"}}', False),
    ("ok-envelope-exit1", 1, OK_EMPTY, False),
    ("ok-envelope-exit2", 2, OK_MESSAGE, False),
    ("keepalive-only", 0, KEEPALIVE, False),
    ("messages-without-ok", 0, '{"result":{"messages":[]}}', False),
    ("empty-output", 0, "", False),
    ("not-json", 0, "orca printed a plain line", False),
    ("json-array", 0, "[1,2]", False),
    ("ok-without-messages", 0, '{"ok":true}', False),
    ("messages-not-a-list", 0, '{"ok":true,"result":{"messages":"x"}}', False),
    ("truncated", 0, OK_EMPTY[:-6], False),
    ("timeout", 0, _Timeout, False),
    ("orca-missing", 0, _Missing, False),
)


def _monitor_once(mod: ModuleType, monkeypatch: pytest.MonkeyPatch, answer: tuple, seen: Path) -> int:
    _label, code, output, _success = answer

    def fake_run(argv: list[str], **_kw: object) -> subprocess.CompletedProcess[str]:
        if output is _Timeout:
            raise subprocess.TimeoutExpired(argv, 1)
        if output is _Missing:
            raise FileNotFoundError("orca")
        return subprocess.CompletedProcess(argv, code, stdout=output, stderr="")

    monkeypatch.setattr(subprocess, "run", fake_run)
    return mod.main(["--run", "run_1", "--seen-file", str(seen), "--once"])


def test_inbox_monitor_bug16_once_exits_zero_only_for_a_successful_read(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # Arrange
    mod = _load_script("inbox-monitor")

    def prop(steps: Sequence[tuple]) -> str | None:
        for answer in steps:
            with tempfile.TemporaryDirectory() as tmp:
                code = _monitor_once(mod, monkeypatch, answer, Path(tmp) / "seen")
            if (code == 0) is not answer[3]:
                return f"EXIT_CODE: answer={answer[0]} exit={code} success={answer[3]}"
        return None

    # Act
    # Each answer is an independent read, so a longer sequence adds no case: run each answer once.
    ran = check_property(prop, ((answer[0], (answer,)) for answer in ORCA_ANSWERS))

    # Assert
    assert ran == len(ORCA_ANSWERS)
    capsys.readouterr()


def test_inbox_monitor_bug16_runtime_unavailable_is_not_a_quiet_inbox(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # Arrange: the audit's repro, orca answering runtime_unavailable with exit 1.
    mod = _load_script("inbox-monitor")
    answer = ORCA_ANSWERS[3]

    # Act
    with tempfile.TemporaryDirectory() as tmp:
        code = _monitor_once(mod, monkeypatch, answer, Path(tmp) / "seen")

    # Assert
    assert code != 0, "--once exited 0 after runtime_unavailable"
    assert "runtime_unavailable" in capsys.readouterr().out
