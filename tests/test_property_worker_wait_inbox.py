"""Property tests for worker-wait, inbox-drain and inbox-monitor (BUG-13 to BUG-16, fix #539).

Each test name carries its finding id, so `-k bug13` selects one finding.

BUG-13: `worker-wait --reap` counted only the direct reaper's action prefixes, so
        a selector-backed reap (`terminal_closed_by_worktree:`,
        `worktree_remove_requested:`) always read as reaped=False.
BUG-14: `_acquire_lock` locked a Run out on an empty lockfile, admitted two
        waiters through the stale-lock unlink race, and ignored MOGUI_STATE_DIR.
BUG-15: `inbox-drain._dispatch_id` let a null or empty top-level `dispatchId`
        hide the payload's id, so the worker_done never reached the ledger.
BUG-16: `inbox-monitor --once` exited 0 after a failed read.

The scripts are extensionless, so they load through `SourceFileLoader`. Each
property drives a public entry point with fakes (no real Orca, no real pane, no
real `dispatch`). The BUG-14 interleaving is deterministic: the second acquirer
runs to completion inside the first one at a named race point, so there are no
threads, sleeps or timing-dependent assertions.
"""

from __future__ import annotations

import ast
import contextlib
import importlib.machinery
import importlib.util
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import tempfile
from collections.abc import Callable, Iterator, Sequence
from pathlib import Path
from types import ModuleType

import pytest

from property_support import check_property, enumerate_sequences, seeded_sequences
from windows_exec_surface import skip_windows_exec_surface

try:
    import fcntl  # noqa: F401

    _HAS_FLOCK = True
except ImportError:
    _HAS_FLOCK = False

requires_flock = pytest.mark.skipif(
    not _HAS_FLOCK,
    reason="needs a real flock: this platform has no fcntl, so worker-wait refuses its lock by name",
)

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "master-ops" / "scripts"
WORKER_REAP_SOURCE = REPO_ROOT / "src" / "master_runtime" / "core" / "worker_reap.py"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

RANDOM_CASES = 100
ENUM_MAX_LEN = 2
RANDOM_MAX_LEN = 5
BUG13_BASE_SEED = 20261271
BUG14_DIR_BASE_SEED = 20261291
BUG15_BASE_SEED = 20261301
BUG16_BASE_SEED = 20261311


def _load_script(name: str) -> ModuleType:
    """Load an extensionless script under master-ops/scripts as a fresh module."""

    path = SCRIPTS_DIR / name
    loader = importlib.machinery.SourceFileLoader(f"property_{name.replace('-', '_')}", str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def _distinct_cases(domain: Sequence, base_seed: int, max_len: int) -> list[tuple[object, tuple]]:
    """Every short sequence, then seeded random ones, with repeated sequences dropped."""

    seen: set[tuple] = set()
    cases: list[tuple[object, tuple]] = []
    enumerated = ((f"enum{i}", steps) for i, steps in enumerate(enumerate_sequences(domain, max_len=ENUM_MAX_LEN)))
    random_cases = seeded_sequences(domain, base_seed=base_seed, count=RANDOM_CASES, min_len=1, max_len=max_len)
    for label, steps in (*enumerated, *random_cases):
        if steps not in seen:
            seen.add(steps)
            cases.append((label, steps))
    return cases


def _run_cases(prop: Callable[[Sequence], str | None], domain: Sequence, base_seed: int, max_len: int) -> int:
    """Run `prop` over the distinct cases; return how many distinct sequences ran."""

    return check_property(prop, _distinct_cases(domain, base_seed, max_len))


# ---------------------------------------------------------------------------
# BUG-13: worker-wait --reap must read both reaper namings as reaped.
# ---------------------------------------------------------------------------

# One action per prefix the reaper can emit (worker_reap.py), each with a sample tail.
REAPER_ACTIONS = (
    "terminal_closed:term-1",
    "terminal_closed_by_worktree:id:repo::wt1",
    "worktree_removed:/work/wt1",
    "worktree_remove_requested:/work/wt1:branch_delete_requested",
    "would_close_terminal:term-1",
    "would_close_worktree:id:repo::wt1",
    "would_remove_worktree:/work/wt1",
    "would_delete_branch:feature",
    "terminal_left:term-1:pane_absent",
    "terminal_left:term-1:reused_by:worker",
    "worktree_left:/work/wt1:dirty",
    "worktree_remove_failed:busy",
    "cleanup_partial:branch",
    "branch_deleted:feature",
    "branch_left:feature:not merged",
)
ACTION_HEAD = re.compile(r"^[a-z_]+:")
# Both namings of "the pane was closed" and "the worktree removal was requested or done".
ACTION_TAKEN_PREFIXES = (
    "terminal_closed:",
    "terminal_closed_by_worktree:",
    "worktree_removed:",
    "worktree_remove_requested:",
)


def _bug13_reaped(mod: ModuleType, monkeypatch: pytest.MonkeyPatch, actions: Sequence[str], wrapped: bool) -> object:
    record = {"actions_taken": ";".join(actions)}
    stdout = json.dumps({"record": record} if wrapped else record)
    monkeypatch.setattr(mod, "_reaper_script_path", lambda: Path("worker-reap"))
    monkeypatch.setattr(
        subprocess,
        "run",
        lambda argv, **_kw: subprocess.CompletedProcess(argv, 0, stdout=stdout, stderr=""),
    )
    return mod._reap_open_pane("task_1")["reaped"]


def _emitted_action_prefixes(source: str) -> set[str]:
    """Heads shaped `name:` of every f-string in `source`.

    The reaper builds each action as an f-string, so a plain string, a comment or
    a docstring that happens to hold a prefix is not an emitter.
    """

    prefixes: set[str] = set()
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, ast.JoinedStr) and node.values:
            head = node.values[0]
            match = isinstance(head, ast.Constant) and isinstance(head.value, str) and ACTION_HEAD.match(head.value)
            if match:
                prefixes.add(match.group(0))
    return prefixes


def test_worker_wait_bug13_tested_actions_are_exactly_the_emitted_prefixes() -> None:
    # Arrange: the tested action list must track what the reaper really emits, both ways.
    emitted = _emitted_action_prefixes(WORKER_REAP_SOURCE.read_text(encoding="utf-8"))
    tested = {action.split(":", 1)[0] + ":" for action in REAPER_ACTIONS}

    # Act / Assert
    assert emitted - tested == set(), f"worker_reap.py emits prefixes REAPER_ACTIONS does not cover: {sorted(emitted - tested)}"
    assert tested - emitted == set(), f"REAPER_ACTIONS lists prefixes worker_reap.py no longer emits: {sorted(tested - emitted)}"
    assert set(ACTION_TAKEN_PREFIXES) <= emitted


def test_worker_wait_bug13_reaped_matches_taken_actions_in_either_naming(monkeypatch: pytest.MonkeyPatch) -> None:
    # Arrange
    mod = _load_script("worker-wait")

    def prop(actions: Sequence[str]) -> str | None:
        expected = any(action.startswith(ACTION_TAKEN_PREFIXES) for action in actions)
        for wrapped in (True, False):
            got = _bug13_reaped(mod, monkeypatch, actions, wrapped)
            if got is not expected:
                return f"REAPED_MISMATCH: wrapped={wrapped} reaped={got!r} expected={expected} actions={list(actions)}"
        return None

    # Act
    ran = _run_cases(prop, REAPER_ACTIONS, BUG13_BASE_SEED, RANDOM_MAX_LEN)

    # Assert
    assert ran == len(_distinct_cases(REAPER_ACTIONS, BUG13_BASE_SEED, RANDOM_MAX_LEN))


def test_worker_wait_bug13_selector_backed_reap_reads_as_reaped(monkeypatch: pytest.MonkeyPatch) -> None:
    # Arrange: exactly what the selector-backed reaper emits for a completed reap.
    mod = _load_script("worker-wait")
    actions = ["terminal_closed_by_worktree:id:repo::wt1", "worktree_remove_requested:/work/wt1:branch_delete_requested"]

    # Act
    reaped = _bug13_reaped(mod, monkeypatch, actions, wrapped=True)

    # Assert
    assert reaped is True, f"selector-backed reap read as reaped={reaped!r}"


# ---------------------------------------------------------------------------
# BUG-14: the per-run lock under random starting files and interleavings.
# ---------------------------------------------------------------------------

LOCK_STATES = ("absent", "empty", "live", "dead", "garbage")
LOCK_CHOICES = ("none", "other")  # "other": run the second acquirer to completion at this race point
LOCK_SCHEDULE_LEN = 4
LOCK_SCHEDULES = sum(len(LOCK_CHOICES) ** n for n in range(1, LOCK_SCHEDULE_LEN + 1))
LIVE_PID, DEAD_PID = "111", "222"
LOCK_CONTENT = {"absent": None, "empty": "", "live": LIVE_PID, "dead": DEAD_PID, "garbage": "not-a-pid"}
NEVER_BLOCKED_STATES = frozenset({"absent", "empty", "dead", "garbage"})
RUN_ID = "run_prop"


class _LockRace:
    """Runs a second acquirer inside the first at a race point, chosen by a schedule.

    Race points are the steps between check and act: the lock file open, the
    flock call, the liveness probe, and the stale-lock unlink. The k-th point reached consults
    `schedule[k % len(schedule)]`. The second acquirer runs at most once and is
    never preempted itself, so every case is one fixed order of steps.
    """

    def __init__(self, mod: ModuleType, schedule: Sequence[str]) -> None:
        self.mod = mod
        self.schedule = tuple(schedule)
        self.hits = 0
        self.ran_other = False
        self.nested = False
        self.other_result: object = None

    def point(self) -> None:
        if self.nested or self.ran_other:
            return
        choice = self.schedule[self.hits % len(self.schedule)]
        self.hits += 1
        if choice != "other":
            return
        self.ran_other = True
        self.nested = True
        try:
            self.other_result = self.mod._acquire_lock(RUN_ID)
        finally:
            self.nested = False

    def run(self) -> tuple[object, object]:
        first = self.mod._acquire_lock(RUN_ID)
        if not self.ran_other:
            self.ran_other = True
            self.other_result = self.mod._acquire_lock(RUN_ID)
        return first, self.other_result


@contextlib.contextmanager
def _race_hooks(monkeypatch: pytest.MonkeyPatch, mod: ModuleType, holder: list[_LockRace]) -> Iterator[None]:
    """Route the race points of `mod._acquire_lock` to the active `_LockRace`."""

    real_open, real_unlink = os.open, pathlib.Path.unlink

    def fire() -> None:
        if holder:
            holder[0].point()

    def fake_pid_alive(pid: object) -> bool | None:
        fire()
        return {LIVE_PID: True, DEAD_PID: False}.get(str(pid).strip())

    def fake_open(path, *args, **kwargs):  # noqa: ANN001, ANN202
        if str(path).endswith(".lock"):
            fire()
        return real_open(path, *args, **kwargs)

    def fake_unlink(self, *args, **kwargs):  # noqa: ANN001, ANN202
        if self.name.endswith(".lock"):
            fire()
        return real_unlink(self, *args, **kwargs)

    monkeypatch.setattr(mod, "_pid_alive", fake_pid_alive)
    fcntl_module = getattr(mod, "fcntl", None)
    if fcntl_module is not None:
        real_flock = fcntl_module.flock

        def fake_flock(fd, operation):  # noqa: ANN001, ANN202
            # A blocking flock would wait forever on the other acquirer's lock, so fail here instead.
            assert operation & fcntl_module.LOCK_NB, "a blocking flock would hang the waiter: LOCK_NB is missing"
            fire()
            return real_flock(fd, operation)

        monkeypatch.setattr(fcntl_module, "flock", fake_flock)
    monkeypatch.setattr(os, "open", fake_open)
    monkeypatch.setattr(pathlib.Path, "unlink", fake_unlink)
    yield


def _bug14_race_property(
    mod: ModuleType, monkeypatch: pytest.MonkeyPatch, holder: list[_LockRace], state: str
) -> Callable[[Sequence], str | None]:
    """Property over a schedule of choices; the starting lockfile state is fixed per property."""

    def prop(schedule: Sequence[str]) -> str | None:
        with tempfile.TemporaryDirectory() as tmp:
            lock_dir = Path(tmp) / "locks"
            lock_dir.mkdir()
            content = LOCK_CONTENT[state]
            if content is not None:
                (lock_dir / f"{RUN_ID}.lock").write_text(content, encoding="utf-8")
            monkeypatch.setattr(mod, "_lock_dir", lambda: lock_dir)
            race = _LockRace(mod, schedule)
            holder.append(race)
            held: list[object] = []
            try:
                held = [r for r in race.run() if r is not None]
            finally:
                holder.clear()
            try:
                if len(held) > 1:
                    return f"MUTEX: both acquirers hold the lock (state={state})"
                if state in NEVER_BLOCKED_STATES and not held:
                    return f"BLOCKED: nobody could take a {state} lock"
                return None
            finally:
                for handle in held:
                    mod._release_lock(handle)

    return prop


def _check_lock_states(monkeypatch: pytest.MonkeyPatch, states: Sequence[str]) -> int:
    """Run the lock property for every state over every schedule; return the distinct case count."""

    mod = _load_script("worker-wait")
    holder: list[_LockRace] = []
    ran = 0
    # The hooks stay installed for every case; each case activates its own race.
    with _race_hooks(monkeypatch, mod, holder):
        for state in states:
            cases = ((f"{state}:{'/'.join(s)}", s) for s in enumerate_sequences(LOCK_CHOICES, max_len=LOCK_SCHEDULE_LEN))
            ran += check_property(_bug14_race_property(mod, monkeypatch, holder, state), cases)
    return ran


@skip_windows_exec_surface
@requires_flock
def test_worker_wait_bug14_lock_is_exclusive_and_never_blocked_forever(monkeypatch: pytest.MonkeyPatch) -> None:
    # Act
    ran = _check_lock_states(monkeypatch, LOCK_STATES)

    # Assert: every (state, schedule) pair is distinct and exhaustive, so there is no seed.
    assert ran == len(LOCK_STATES) * LOCK_SCHEDULES


@skip_windows_exec_surface
@requires_flock
def test_worker_wait_bug14_race_dead_pid_admits_one_holder(monkeypatch: pytest.MonkeyPatch) -> None:
    # Act: a dead pid is the only state in which two acquirers both see a stale lock.
    ran = _check_lock_states(monkeypatch, ("dead",))

    # Assert
    assert ran == LOCK_SCHEDULES


@skip_windows_exec_surface
@requires_flock
def test_worker_wait_bug14_lock_directory_follows_mogui_state_dir(monkeypatch: pytest.MonkeyPatch) -> None:
    # Arrange
    mod = _load_script("worker-wait")
    run_ids = ("run_a", "run_b", "ctx_1")

    def prop(steps: Sequence[str]) -> str | None:
        with tempfile.TemporaryDirectory() as tmp:
            state, home = Path(tmp) / "state", Path(tmp) / "home"
            state.mkdir()
            home.mkdir()
            monkeypatch.setenv("MOGUI_STATE_DIR", str(state))
            monkeypatch.setenv("HOME", str(home))
            for run_id in steps:
                handle = mod._acquire_lock(run_id)
                if handle is None:
                    return f"BLOCKED: fresh lock for {run_id} was refused"
                try:
                    if not (state / "worker-wait" / f"{run_id}.lock").exists():
                        return f"LOCK_DIR: no lock file under MOGUI_STATE_DIR for {run_id}"
                finally:
                    mod._release_lock(handle)
            if (home / ".mogui").exists():
                return "LOCK_DIR: a lock was written under the home directory"
            return None

    # Act
    ran = _run_cases(prop, run_ids, BUG14_DIR_BASE_SEED, RANDOM_MAX_LEN)

    # Assert
    assert ran == len(_distinct_cases(run_ids, BUG14_DIR_BASE_SEED, RANDOM_MAX_LEN))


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
