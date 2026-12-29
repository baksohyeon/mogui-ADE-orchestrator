"""Property tests for inbox-drain and inbox-monitor (BUG-15, BUG-16, fix #539).

Each test name carries its finding id, so `-k bug15` selects one finding.

BUG-15: `inbox-drain._dispatch_id` let a null or empty top-level `dispatchId`
        hide the payload's id, so the worker_done never reached the ledger.
BUG-16: `inbox-monitor --once` exited 0 after a failed read.

The scripts are extensionless, so they load through `SourceFileLoader`. Each
property drives a public entry point with fakes (no real Orca, no real pane, no
real `dispatch`).
"""

from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import json
import signal
import subprocess
import sys
import tempfile
from collections.abc import Iterator, Sequence
from pathlib import Path
from types import ModuleType

import pytest

from property_support import check_property, seeded_sequences
from windows_exec_surface import skip_windows_exec_surface

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "master-ops" / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

RANDOM_CASES = 100
BUG15_BASE_SEED = 20261301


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
# BUG-15: inbox-drain takes the first non-empty dispatch id.
# ---------------------------------------------------------------------------

class _Absent:
    def __repr__(self) -> str:
        return "ABSENT"


ABSENT = _Absent()
ID_FIELDS = ("top_camel", "top_snake", "payload_camel", "payload_snake")
ID_KEYS = ("dispatchId", "dispatch_id", "dispatchId", "dispatch_id")
MESSAGE_TYPES = ("worker_done", "status")
# One step is a message: its type, then one value for each of the four id fields. 123 is a
# non-string id, which is not an id. The extra steps carry a null or absent payload.
DRAIN_DOMAIN = tuple(
    (kind, *values)
    for kind in MESSAGE_TYPES
    for values in (
        (a, b, c, d)
        for a in (ABSENT, None, "", "ctx_top_camel", 123)
        for b in (ABSENT, None, "", "ctx_top_snake")
        for c in (ABSENT, None, "", "ctx_payload_camel")
        for d in (ABSENT, None, "", "ctx_payload_snake")
    )
)


DRAIN_EXTRA = tuple(
    ("worker_done", top, ABSENT, ABSENT, ABSENT, shape)
    for top in (ABSENT, None, "ctx_top_camel")
    for shape in ("null", "absent")
)


def _drain_message(index: int, step: tuple) -> dict[str, object]:
    kind, *values = step[:5]
    shape = step[5] if len(step) > 5 else "dict"
    message: dict[str, object] = {"id": f"msg_{index}", "type": kind, "from": "w1", "subject": "done"}
    payload: dict[str, object] = {}
    for position, (key, value) in enumerate(zip(ID_KEYS, values, strict=True)):
        if value is ABSENT:
            continue
        (message if position < 2 else payload)[key] = value
    if shape == "dict":
        message["payload"] = payload
    elif shape == "null":
        message["payload"] = None
    return message


def _expected_drain_id(step: tuple) -> str:
    return next((v for v in step[1:5] if isinstance(v, str) and v), "")


class _FakeProcess:
    def __init__(self, argv: list[str], stdout: bytes) -> None:
        self.args, self.pid, self.returncode, self._stdout = argv, 0, 0, stdout

    def communicate(self, timeout: float | None = None) -> tuple[bytes, bytes]:
        return self._stdout, b""

    def wait(self, timeout: float | None = None) -> int:
        return 0


def _drain_once(mod: ModuleType, monkeypatch: pytest.MonkeyPatch, steps: Sequence[tuple]) -> tuple[int, list[str]]:
    """Run `inbox-drain main` against one fake orca batch; return (exit code, ledger dispatch ids)."""

    batch = json.dumps(
        {"ok": True, "result": {"messages": [_drain_message(i, step) for i, step in enumerate(steps)]}}
    ).encode()
    ledger_ids: list[str] = []

    @contextlib.contextmanager
    def fake_spawn(argv: list[str], **_kw: object) -> Iterator[_FakeProcess]:
        if argv[0] == "orca":
            yield _FakeProcess(argv, batch)
            return
        assert argv[1:3] == ["--ledger-event", "worker_done"], argv
        ledger_ids.append(argv[argv.index("--dispatch-id") + 1])
        yield _FakeProcess(argv, b"")

    monkeypatch.setattr(mod, "_spawn_reaped", fake_spawn)
    saved = {signum: signal.getsignal(signum) for signum in mod.STOP_SIGNALS}
    try:
        with tempfile.TemporaryDirectory() as tmp:
            code = mod.main(["--run", "run_1", "--dir", str(Path(tmp) / "raw")])
    finally:
        for signum, handler in saved.items():
            signal.signal(signum, handler)
    return code, ledger_ids


@skip_windows_exec_surface
def test_inbox_drain_bug15_first_non_empty_dispatch_id_reaches_the_ledger(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # Arrange
    mod = _load_script("inbox-drain")
    sample = DRAIN_DOMAIN + DRAIN_EXTRA

    def prop(steps: Sequence[tuple]) -> str | None:
        code, ledger_ids = _drain_once(mod, monkeypatch, steps)
        expected = [_expected_drain_id(s) for s in steps if s[0] == "worker_done"]
        if ledger_ids != [e for e in expected if e]:
            return f"LEDGER_IDS: ledger got {ledger_ids}, expected {[e for e in expected if e]}"
        want_code = 0 if all(expected) else 2
        if code != want_code:
            return f"EXIT_CODE: exit {code}, expected {want_code}"
        return None

    # Act
    ran = check_property(
        prop,
        seeded_sequences(sample, base_seed=BUG15_BASE_SEED, count=RANDOM_CASES, min_len=2, max_len=3),
    )
    ran += check_property(prop, ((f"single{i}", (step,)) for i, step in enumerate(sample)))

    # Assert
    assert ran == RANDOM_CASES + len(sample)
    capsys.readouterr()


@skip_windows_exec_surface
def test_inbox_drain_bug15_null_top_level_id_does_not_hide_the_payload_id(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    # Arrange: the audit's repro, a null top-level dispatchId beside a real payload id.
    mod = _load_script("inbox-drain")
    step = ("worker_done", None, ABSENT, "ctx_real123", ABSENT)

    # Act
    code, ledger_ids = _drain_once(mod, monkeypatch, (step,))

    # Assert
    assert ledger_ids == ["ctx_real123"], f"ledger got {ledger_ids}"
    assert code == 0
    capsys.readouterr()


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
