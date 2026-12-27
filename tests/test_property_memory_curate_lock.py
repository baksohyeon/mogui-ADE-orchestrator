"""Property tests for the memory-curate lock (BUG-20, fix #539).

Each test name carries its finding id, so `-k bug20` selects the finding, `-k "bug20 and unlock"`
the release-order half and `-k "bug20 and apply"` the apply_proposal half.

BUG-20 (fix #539): (a) `curate_lock` released the flock before it truncated the pid file, so a
second holder that took the lock in between had its pid wiped; (b) `apply_proposal` released the
lock between the body write and `apply()`, so a contender could act in the gap and leave the body
mutated with its views (index, host copies, Beads values) out of step. The fix clears the pid
while the lock is still held and keeps one acquisition across the body write and `apply()`.

Both halves are deterministic: no threads and no sleeps. A second holder (the contender) is
started inside the first caller's call stack at one named point, on a second open file
description of the same lock file, so the real `flock` decides who wins. Every step runs under a
`signal.alarm` bound, and each case asserts that its chosen point fired. POSIX `fcntl` only.

After a successful `apply_proposal`, every view (index, host copies, Beads values) is compared with
what the script's own renderers give for the reloaded bodies, and every view write is checked to
happen under the lock. Of the failures, only a lock refusal is covered: it comes before any write,
so nothing may have changed. A failure inside `apply()` is not part of BUG-20 and is not tested here.
"""

from __future__ import annotations

import contextlib
import importlib.util
import json
import os
import signal
import sys
import tempfile
import types
from collections.abc import Callable, Iterator, Sequence
from importlib.machinery import SourceFileLoader
from pathlib import Path

import pytest

from property_support import check_property

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "master-ops/scripts/memory-curate"

requires_posix = pytest.mark.skipif(os.name == "nt", reason="the flock lock is POSIX only")

STEP_TIMEOUT_S = 5
FIRST_PID = "1111"
SECOND_PID = "2222"
PROPOSAL_ID = "promote-rule-a"
ANSWER_NOTE = "Owner answer (2026-12-27): approve"
NEW_DESCRIPTION = "Promoted rule"  # the index line carries the description, so the patch moves the index too


def _load_curate() -> types.ModuleType:
    loader = SourceFileLoader("memory_curate_lock_property", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    loader.exec_module(module)
    return module


@contextlib.contextmanager
def _hang_guard(seconds: int) -> Iterator[None]:
    """Fail instead of hang when a step blocks on a lock nobody will release."""

    def on_alarm(signum, frame):  # noqa: ANN001, ANN202
        raise AssertionError(f"a race step ran longer than {seconds}s")

    previous = signal.signal(signal.SIGALRM, on_alarm)
    signal.alarm(seconds)
    try:
        yield
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous)


def _cases(domain: Sequence) -> list[tuple[object, tuple]]:
    """One case per (point, mode) step. Every step builds a fresh directory, so longer sequences add nothing."""

    return [(f"{point}/{mode}", ((point, mode),)) for point, mode in domain]


class _PidOs:
    """The module's `os` with `getpid` answering for whichever actor is running."""

    def __init__(self, actor: Callable[[], str]) -> None:
        self._actor = actor

    def getpid(self) -> int:
        return int(self._actor())

    def __getattr__(self, name: str):  # noqa: ANN204
        return getattr(os, name)


# ---------------------------------------------------------------------------
# BUG-20 (a): a second holder arrives at a point of the release path.
# ---------------------------------------------------------------------------

UNLOCK_POINTS = ("before_unlock", "after_unlock", "before_truncate", "after_truncate", "before_close")
SECOND_MODES = ("hold", "exit")
UNLOCK_STEPS = tuple((point, mode) for point in UNLOCK_POINTS for mode in SECOND_MODES)


class _ReleaseProbe:
    """Wraps the first holder's lock-file handle so truncate and close become race points."""

    def __init__(self, handle, harness: _UnlockHarness) -> None:  # noqa: ANN001
        self._handle = handle
        self._harness = harness

    def truncate(self, *args):  # noqa: ANN002, ANN202
        self._harness.fire("before_truncate")
        result = self._handle.truncate(*args)
        self._harness.truncated = self._harness.releasing
        self._harness.fire("after_truncate")
        return result

    def close(self) -> None:
        self._harness.fire("before_close")
        self._handle.close()

    def __getattr__(self, name: str):  # noqa: ANN204
        return getattr(self._handle, name)


class _UnlockHarness:
    """Runs the first holder through acquire and release and a second holder at one point of it."""

    def __init__(self, module: types.ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        self.module = module
        self.actor = FIRST_PID
        self.point = "none"
        self.mode = "hold"
        self.releasing = False
        self.truncated = False
        self.fired = False
        self.second_stack: contextlib.ExitStack | None = None
        self.second_refusal: str | None = None
        self.second_saw: str | None = None
        self._install(monkeypatch)

    def _install(self, monkeypatch: pytest.MonkeyPatch) -> None:
        real_flock = self.module.fcntl.flock
        real_open = Path.open
        harness = self

        def flock(fd, operation):  # noqa: ANN001, ANN202
            if operation & self.module.fcntl.LOCK_UN and harness.releasing and harness.actor == FIRST_PID:
                harness.fire("before_unlock")
                real_flock(fd, operation)
                harness.fire("after_unlock")
                return None
            return real_flock(fd, operation)

        def path_open(path, *args, **kwargs):  # noqa: ANN001, ANN002, ANN003, ANN202
            handle = real_open(path, *args, **kwargs)
            is_lock = path.name == "lock" and path.parent.name == ".curate"
            if is_lock and harness.actor == FIRST_PID and (args[:1] or (kwargs.get("mode"),)) == ("a+",):
                return _ReleaseProbe(handle, harness)
            return handle

        monkeypatch.setattr(self.module.fcntl, "flock", flock)
        monkeypatch.setattr(Path, "open", path_open)
        monkeypatch.setattr(self.module, "os", _PidOs(lambda: self.actor))

    def fire(self, point: str) -> None:
        if not self.releasing or self.fired or point != self.point:
            return
        self.fired = True
        self.actor = SECOND_PID
        try:
            self._second_arrives()
        finally:
            self.actor = FIRST_PID

    def _second_arrives(self) -> None:
        stack = contextlib.ExitStack()
        try:
            stack.enter_context(self.module.curate_lock(self.memory_dir))
        except self.module.MeasureError as exc:
            self.second_refusal = str(exc)
            return
        if self.mode == "exit":
            stack.close()
            return
        self.second_stack = stack

    @property
    def lock_text(self) -> str:
        return (self.memory_dir / ".curate" / "lock").read_text(encoding="utf-8")

    def run(self, point: str, mode: str) -> None:
        """First holder acquires and releases; the second holder arrives at `point` of the release."""

        with tempfile.TemporaryDirectory() as tmp:
            self.memory_dir = Path(tmp) / "memory"
            self.memory_dir.mkdir()
            self.point, self.mode = point, mode
            self.releasing = self.truncated = self.fired = False
            self.second_stack = None
            self.second_refusal = self.second_saw = None
            self.actor = FIRST_PID
            with _hang_guard(STEP_TIMEOUT_S):
                with self.module.curate_lock(self.memory_dir):
                    self.inside_text = self.lock_text
                    self.releasing = True
                self.releasing = False
                self.after_release_text = self.lock_text
                if self.second_stack is not None:
                    self.actor = SECOND_PID
                    self.second_saw = self.lock_text
                    self.second_stack.close()
                    self.actor = FIRST_PID
            self.final_text = self.lock_text


def _unlock_property(monkeypatch: pytest.MonkeyPatch) -> Callable[[Sequence], str | None]:
    module = _load_curate()
    harness = _UnlockHarness(module, monkeypatch)

    def prop(steps: Sequence[tuple[str, str]]) -> str | None:
        for index, (point, mode) in enumerate(steps):
            harness.run(point, mode)
            where = f"step {index} ({point}, {mode})"
            if not harness.fired:
                return f"POINT_NOT_REACHED: {point} never fired at {where}"
            if harness.inside_text != FIRST_PID:
                return f"OWN_PID_MISSING: first holder saw {harness.inside_text!r} inside its lock at {where}"
            if harness.second_refusal is not None:
                # Refused: the first holder still holds the lock, and the file names it or is already cleared.
                holder = harness.second_refusal.rsplit("pid ", 1)[-1]
                allowed = {FIRST_PID} | ({"unknown"} if harness.truncated else set())
                if holder not in allowed:
                    return f"FOREIGN_PID: second holder was refused naming pid {holder!r} at {where}"
            elif mode == "hold":
                if harness.after_release_text != SECOND_PID:
                    return (
                        f"PID_WIPED: second holder is inside the lock but the file reads "
                        f"{harness.after_release_text!r}, not {SECOND_PID!r}, after the first release at {where}"
                    )
            if harness.final_text != "":
                return f"STALE_PID: lock file reads {harness.final_text!r} with nobody inside at {where}"
        return None

    return prop


@requires_posix
def test_memory_curate_bug20_unlock_second_holder_pid_survives_every_release_point(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Arrange
    prop = _unlock_property(monkeypatch)

    # Act
    ran = check_property(prop, _cases(UNLOCK_STEPS))

    # Assert
    assert ran == len(UNLOCK_STEPS)


@requires_posix
@pytest.mark.parametrize("mode", SECOND_MODES)
@pytest.mark.parametrize("point", UNLOCK_POINTS)
def test_memory_curate_bug20_unlock_every_release_point_fires(
    monkeypatch: pytest.MonkeyPatch, point: str, mode: str
) -> None:
    # Arrange
    harness = _UnlockHarness(_load_curate(), monkeypatch)

    # Act
    harness.run(point, mode)

    # Assert
    assert harness.fired, f"release point {point} never fired, so no interleaving there was tested"


@requires_posix
def test_memory_curate_bug20_unlock_pid_is_cleared_before_the_lock_is_released(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Arrange: a second holder arrives just after the first one's unlock and stays inside.
    harness = _UnlockHarness(_load_curate(), monkeypatch)

    # Act
    harness.run("after_unlock", "hold")

    # Assert: the first holder had already cleared the file, so the second holder's pid is the only one left.
    assert harness.second_refusal is None
    assert harness.after_release_text == SECOND_PID
    assert harness.second_saw == SECOND_PID
    assert harness.final_text == ""


# ---------------------------------------------------------------------------
# BUG-20 (b): a contender arrives at a point inside apply_proposal().
# ---------------------------------------------------------------------------

SPAN_POINTS = ("before_body_write", "after_body_write", "before_apply", "in_apply", "after_apply")
# from the body write through apply() the lock must be held at every span point; the points around it are
# "before_lock" (the call has not acquired yet) and "after_lock_release" (the lock was let go: the call is over,
# or, with a release and retake in the middle, the gap is open)
APPLY_POINTS = ("before_lock", *SPAN_POINTS, "after_lock_release")
APPLY_STEPS = tuple((point, mode) for point in APPLY_POINTS for mode in SECOND_MODES)
BODY_NAME = "rule-a"
BODY_TEXT = (
    "---\nname: rule-a\ndescription: Test rule\ntype: feedback\ntier: L1\nstatus: active\n"
    "superseded_by: \nsuperseded_on: \nupdated: 2026-12-11\nsource: test\n---\n\nOriginal body.\n"
)


class _MemoryBd:
    """In-memory stand-in for BdClient: values and the ownership key live in two dicts."""

    def __init__(self, harness: _ApplyHarness | None = None) -> None:
        self.values: dict[str, str] = {}
        self.kv: dict[str, str] = {}
        self.harness = harness

    def memories(self) -> dict[str, str]:
        if self.harness is not None:
            self.harness.fire("in_apply")
        return dict(self.values)

    def remember(self, key: str, value: str) -> None:
        self.values[key] = value

    def forget(self, key: str) -> None:
        self.values.pop(key, None)

    def kv_get(self, key: str) -> str | None:
        return self.kv.get(key)

    def kv_set(self, key: str, value: str) -> None:
        self.kv[key] = value


class _ApplyHarness:
    """Calls apply_proposal() and starts a contender at one named point of it."""

    def __init__(self, module: types.ModuleType, monkeypatch: pytest.MonkeyPatch) -> None:
        self.module = module
        self.real_lock = module.curate_lock
        self.point = "none"
        self.mode = "hold"
        self.fired = False
        self.writes_seen = 0
        self.contender: contextlib.ExitStack | None = None
        self.refusal: str | None = None
        self._install(monkeypatch)

    def _install(self, monkeypatch: pytest.MonkeyPatch) -> None:
        module, harness = self.module, self
        real_write, real_apply = module._atomic_write, module.apply

        @contextlib.contextmanager
        def lock(memory_dir: Path) -> Iterator[None]:
            harness.fire("before_lock")
            try:
                with harness.real_lock(memory_dir):
                    yield
            finally:
                harness.fire("after_lock_release")

        def atomic_write(path: Path, content: str) -> bool:
            is_body = path == harness.body_path
            if is_body:
                harness.fire("before_body_write")
            elif harness.armed and harness.body_changed():
                harness.check_write_is_locked(path)
            result = real_write(path, content)
            if is_body:
                harness.fire("after_body_write")
            return result

        def apply(*args, **kwargs):  # noqa: ANN002, ANN003, ANN202
            if harness.body_changed():
                harness.fire("before_apply")
            result = real_apply(*args, **kwargs)
            if harness.body_changed():
                harness.fire("after_apply")
            return result

        monkeypatch.setattr(module, "curate_lock", lock)
        monkeypatch.setattr(module, "_atomic_write", atomic_write)
        monkeypatch.setattr(module, "apply", apply)

    def body_changed(self) -> bool:
        return ANSWER_NOTE in self.body_path.read_text(encoding="utf-8")

    def check_write_is_locked(self, path: Path) -> None:
        """Record a view write; a contender that can take the lock at that moment means the write is unlocked."""

        self.view_writes.append(path.name)
        try:
            with self.real_lock(self.memory_dir):
                self.unlocked_writes.append(path.name)
        except self.module.MeasureError:
            return

    def fire(self, point: str) -> None:
        if self.fired or point != self.point or not self.armed:
            return
        self.fired = True
        stack = contextlib.ExitStack()
        try:
            stack.enter_context(self.real_lock(self.memory_dir))
        except self.module.MeasureError as exc:
            self.refusal = str(exc)
            return
        if self.mode == "exit":
            stack.close()
            return
        self.contender = stack

    def views(self) -> dict[str, object]:
        """Everything apply() regenerates: the index, the host copies and the Beads values."""

        index = self.memory_dir / "MEMORY.md"
        host = {path.name: path.read_text(encoding="utf-8") for path in sorted(self.host_dir.glob("*.md"))}
        return {
            "index": index.read_text(encoding="utf-8") if index.exists() else None,
            "host": host,
            "bd": dict(self.bd.values),
            "kv": dict(self.bd.kv),
        }

    def stale_views(self) -> list[str]:
        """Names of the views that differ from what the script's own renderers give for the reloaded bodies."""

        module = self.module
        bodies = module.load_bodies(self.memory_dir)
        host = {body.path.name: module._marker_body(body) for body in module.active_bodies(bodies)}
        host[module.INDEX_NAME] = module._host_index(bodies)
        expected = {
            "index": module.render_index(bodies),
            "host": host,
            "bd": module._expected_bd_values(bodies),
        }
        actual = self.views()
        return [name for name, value in expected.items() if actual[name] != value]

    def run(self, point: str, mode: str) -> tuple[str, str | None]:
        """Return the call's outcome ("ok" or the error text) after it ran with the contender at `point`."""

        with tempfile.TemporaryDirectory() as tmp:
            self.memory_dir = Path(tmp) / "memory"
            self.host_dir = Path(tmp) / "host"
            (self.memory_dir / ".curate" / "proposals").mkdir(parents=True)
            self.body_path = self.memory_dir.resolve() / f"{BODY_NAME}.md"
            self.body_path.write_text(BODY_TEXT, encoding="utf-8")
            patch = {"id": PROPOSAL_ID, "path": f"{BODY_NAME}.md", "updates": {"tier": "L0", "description": NEW_DESCRIPTION}}
            (self.memory_dir / ".curate" / "proposals" / f"{PROPOSAL_ID}.patch").write_text(
                json.dumps(patch) + "\n", encoding="utf-8"
            )
            self.bd = _MemoryBd()
            self.armed = False
            self.module.apply(self.module.load_bodies(self.memory_dir), self.bd, self.host_dir, self.memory_dir)
            self.bd.harness = self
            self.before_body = self.body_path.read_text(encoding="utf-8")
            self.before_views = self.views()
            self.point, self.mode = point, mode
            self.fired, self.contender, self.refusal = False, None, None
            self.view_writes, self.unlocked_writes = [], []
            outcome = "ok"
            self.armed = True
            with _hang_guard(STEP_TIMEOUT_S):
                try:
                    self.module.apply_proposal(
                        PROPOSAL_ID, "approve", "2026-12-27",
                        self.module.load_bodies(self.memory_dir), self.bd, self.memory_dir, self.host_dir,
                    )
                except self.module.MeasureError as exc:
                    outcome = f"MeasureError: {exc}"
                finally:
                    self.armed = False
                    if self.contender is not None:
                        self.contender.close()
            self.after_body = self.body_path.read_text(encoding="utf-8")
            self.after_views = self.views()
            self.stale = self.stale_views() if outcome == "ok" else []
            return outcome, self.refusal


def _apply_property(monkeypatch: pytest.MonkeyPatch) -> Callable[[Sequence], str | None]:
    harness = _ApplyHarness(_load_curate(), monkeypatch)

    def prop(steps: Sequence[tuple[str, str]]) -> str | None:
        for index, (point, mode) in enumerate(steps):
            outcome, refusal = harness.run(point, mode)
            where = f"step {index} ({point}, {mode})"
            if not harness.fired:
                return f"POINT_NOT_REACHED: {point} never fired at {where}"
            if point in SPAN_POINTS and refusal is None:
                return f"LOCK_GAP: a contender took the curation lock at {point} inside apply_proposal at {where}"
            if refusal is not None and not refusal.rsplit("pid ", 1)[-1].isdigit():
                return f"PID_UNKNOWN: contender was refused with {refusal!r} at {where}"
            if outcome != "ok":
                # Only a lock refusal is covered: it comes before any write, so nothing may have changed.
                if "curation lock is held" not in outcome:
                    return f"UNEXPECTED_FAILURE: {outcome!r} at {where}"
                if harness.after_body != harness.before_body or harness.after_views != harness.before_views:
                    return f"WRITE_BEFORE_REFUSAL: {outcome!r} left a change behind at {where}"
                continue
            if 'tier: "L0"' not in harness.after_body:
                return f"WRONG_BODY: the tier update is missing after a successful call at {where}"
            if harness.unlocked_writes:
                return f"LATE_WRITE: {harness.unlocked_writes} written while a contender could take the lock at {where}"
            stale = harness.stale
            if stale:
                return f"STALE_VIEW: {stale} do not match the script's own rendering of the new body at {where}"
        return None

    return prop


@requires_posix
def test_memory_curate_bug20_apply_lock_spans_body_write_and_apply_at_every_point(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Arrange
    prop = _apply_property(monkeypatch)

    # Act
    ran = check_property(prop, _cases(APPLY_STEPS))

    # Assert
    assert ran == len(APPLY_STEPS)


@requires_posix
@pytest.mark.parametrize("mode", SECOND_MODES)
@pytest.mark.parametrize("point", APPLY_POINTS)
def test_memory_curate_bug20_apply_every_point_fires(monkeypatch: pytest.MonkeyPatch, point: str, mode: str) -> None:
    # Arrange
    harness = _ApplyHarness(_load_curate(), monkeypatch)

    # Act
    harness.run(point, mode)

    # Assert
    assert harness.fired, f"apply_proposal point {point} never fired, so no contender was tested there"


@requires_posix
def test_memory_curate_bug20_apply_contender_in_the_gap_is_refused_and_body_and_views_agree(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Arrange: the contender arrives right after the body write and stays inside.
    harness = _ApplyHarness(_load_curate(), monkeypatch)

    # Act
    outcome, refusal = harness.run("after_body_write", "hold")

    # Assert: the contender is refused, so the call finishes and every view matches the new body.
    assert refusal is not None and refusal.rsplit("pid ", 1)[-1].isdigit()
    assert outcome == "ok"
    assert 'tier: "L0"' in harness.after_body
    assert harness.after_views["index"] is not None and BODY_NAME in str(harness.after_views["index"])
    assert BODY_NAME in harness.after_views["bd"]
    assert f"{BODY_NAME}.md" in harness.after_views["host"]
