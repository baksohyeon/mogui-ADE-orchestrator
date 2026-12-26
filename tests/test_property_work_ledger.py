"""Property tests for the work ledger (BUG-25, fix #533).

Each test name carries its finding id, so `-k bug25` selects the finding, `-k "bug25 and race"`
the registration half and `-k "bug25 and closed"` the CLOSED half.

BUG-25 (fix #533): `JsonlWorkLedger` (a) read the ledger, checked that the track id was free
and appended without a lock, so two registrations of one id could both write a line; and
(b) accepted `update_track(status="CLOSED")`, which set CLOSED with `closed_at=None` and
`resolution=None`. The fix wraps every mutation in an exclusive flock and routes closing
through `close_track(track_id, resolution)`, the only call that records `closed_at` and
`resolution`.

The race half is deterministic and has no threads or sleeps. A second registration of the
same id runs to completion inside the first at a named point between check and act: before
the lock, after the lock, after the existence check, before the write, after the write. Where
the real second caller would wait on the flock, the fake `flock` raises `_WouldBlock` and the
harness runs that caller again once the first has returned, which is the order the lock
enforces. Without `fcntl` the ledger runs unlocked, so the race half is skipped there.
"""

from __future__ import annotations

import contextlib
import json
import os
import signal
import tempfile
from collections.abc import Callable, Iterator, Sequence
from pathlib import Path

import pytest

from master_runtime.core.work_ledger import JsonlWorkLedger
from property_support import check_property, enumerate_sequences, seeded_sequences, violation_kind

try:
    import fcntl

    _HAS_FLOCK = True
except ImportError:
    fcntl = None  # type: ignore[assignment]
    _HAS_FLOCK = False

requires_flock = pytest.mark.skipif(
    not _HAS_FLOCK,
    reason="work ledger runs unlocked without fcntl on Windows",
)

RANDOM_CASES = 100
ENUM_MAX_LEN = 2
RANDOM_MAX_LEN = 5
BUG25_RACE_BASE_SEED = 20261325
BUG25_CLOSED_BASE_SEED = 20261326
CLOCK_START = 100.0
RACE_STEP_TIMEOUT_S = 2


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


def _clock() -> Callable[[], float]:
    """A strictly increasing, non-zero clock so every recorded timestamp is distinct."""

    ticks = iter(range(10**6))
    return lambda: CLOCK_START + next(ticks)


def _read_events(path: Path) -> list[dict]:
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _snapshot(path: Path) -> bytes | None:
    """The ledger file's bytes, or None when it does not exist yet."""

    return path.read_bytes() if path.exists() else None


# ---------------------------------------------------------------------------
# BUG-25 (a): two registrations of one id, interleaved between check and act.
# ---------------------------------------------------------------------------

RACE_IDS = ("t1", "t2")
RACE_POINTS = ("none", "before_lock", "after_lock", "after_check", "before_write", "after_write")
RACE_STEPS = tuple((track_id, point) for track_id in RACE_IDS for point in RACE_POINTS)
LOCK_POINTS = ("before_lock", "after_lock")  # only reachable where the ledger has a mutation lock


class _WouldBlock(Exception):
    """A second caller reached the flock while the first held it: it waits in real life."""


@contextlib.contextmanager
def _hang_guard(seconds: int) -> Iterator[None]:
    """Fail instead of hang when a lock call bypasses the fake flock and blocks on a held lock."""

    def on_alarm(signum, frame):  # noqa: ANN001, ANN202
        raise AssertionError(f"a race step ran longer than {seconds}s: a lock call outside the fake flock is blocking")

    previous = signal.signal(signal.SIGALRM, on_alarm)
    signal.alarm(seconds)
    try:
        yield
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous)


class _RaceHarness:
    """Registers `track_id` as the first caller and runs a rival for the same id at `point`.

    The rival runs at most once per step and is never preempted itself. A rival that reaches
    a held lock is deferred until the first caller returns. It uses its own `JsonlWorkLedger`
    on the same path, as the second process of a real race would, so no per-instance state
    can stand in for the file.
    """

    def __init__(self, ledger: JsonlWorkLedger, monkeypatch: pytest.MonkeyPatch) -> None:
        self.ledger = ledger
        self.rival_ledger = JsonlWorkLedger(ledger.ledger_path, clock=ledger._clock)
        self.lock_inodes: set[int] = set()
        self.point = "none"
        self.track_id = ""
        self.rival_title = ""
        self.fired = False
        self.nested = False
        self.lock_held = False
        self.replays = 0
        self.rival_outcome: str | None = None
        self._install(monkeypatch)

    def _install(self, monkeypatch: pytest.MonkeyPatch) -> None:
        ledger = self.ledger
        real_replay, real_append = ledger._replay, ledger._append_event

        def replay():  # noqa: ANN202
            result = real_replay()
            self.replays += 1
            if self.replays == 1:
                self._fire("after_check")
            return result

        def append(event):  # noqa: ANN001, ANN202
            self._fire("before_write")
            real_append(event)
            self._fire("after_write")

        monkeypatch.setattr(ledger, "_replay", replay)
        monkeypatch.setattr(ledger, "_append_event", append)
        # The unfixed ledger has no mutation lock: there is nothing to wrap, and the rival
        # is then never blocked, which is exactly the race the lock closes.
        if hasattr(ledger, "_mutation_lock"):
            real_lock = ledger._mutation_lock

            @contextlib.contextmanager
            def lock() -> Iterator[None]:
                self._fire("before_lock")
                with real_lock():
                    self._fire("after_lock")
                    yield

            monkeypatch.setattr(ledger, "_mutation_lock", lock)

        def flock(fd, operation):  # noqa: ANN001, ANN202
            # Every mutation must lock the same file, exclusively; anything else is not a mutex.
            assert operation & (fcntl.LOCK_EX | fcntl.LOCK_UN), f"mutation lock is not exclusive (operation={operation})"
            self.lock_inodes.add(os.fstat(fd).st_ino)
            assert len(self.lock_inodes) == 1, "mutations lock different files"
            if operation & fcntl.LOCK_UN:
                self.lock_held = False
                return None
            if self.lock_held:
                raise _WouldBlock
            self.lock_held = True
            return None

        monkeypatch.setattr(fcntl, "flock", flock)

    def _fire(self, point: str) -> None:
        if self.nested or self.fired or point != self.point:
            return
        self.fired = True
        self.nested = True
        try:
            self.rival_outcome = self._rival()
        finally:
            self.nested = False

    def _rival(self) -> str | None:
        """Run the rival once; return its outcome, or None when it must wait for the lock."""

        try:
            self.rival_ledger.register_track(self.track_id, self.rival_title, ())
        except _WouldBlock:
            return None
        except ValueError:
            return "refused"
        return "won"

    def register(self, track_id: str, point: str, index: int) -> tuple[str, str]:
        """Return (first outcome, rival outcome); the rival's title names who wrote what."""

        self.point, self.track_id = point, track_id
        self.rival_title = f"rival-{index}"
        self.fired = self.nested = self.lock_held = False
        self.replays = 0
        self.rival_outcome = None
        first = "won"
        with _hang_guard(RACE_STEP_TIMEOUT_S):
            try:
                self.ledger.register_track(track_id, f"first-{index}", ())
            except ValueError:
                first = "refused"
            if point == "none" or self.rival_outcome is None:
                # No interleaving, or the rival waited on the lock: it runs after the first returns.
                self.nested = True
                try:
                    self.rival_outcome = self._rival()
                finally:
                    self.nested = False
        assert self.rival_outcome is not None, "the rival was blocked with no lock held"
        return first, self.rival_outcome


def _bug25_race_property(monkeypatch: pytest.MonkeyPatch) -> Callable[[Sequence], str | None]:
    def prop(steps: Sequence[tuple[str, str]]) -> str | None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "work-ledger.jsonl"
            ledger = JsonlWorkLedger(path, clock=_clock())
            harness = _RaceHarness(ledger, monkeypatch)
            winners: dict[str, list[str]] = {track_id: [] for track_id in RACE_IDS}
            for index, (track_id, point) in enumerate(steps):
                first, rival = harness.register(track_id, point, index)
                # A winning first caller walks every step, so the chosen point must have fired.
                # The unfixed ledger has no lock, so its lock points cannot fire.
                reachable = point not in LOCK_POINTS or hasattr(ledger, "_mutation_lock")
                if first == "won" and point != "none" and reachable and not harness.fired:
                    return f"POINT_NOT_REACHED: race point {point} never fired for {track_id} at step {index}"
                for who, outcome in (("first", first), ("rival", rival)):
                    if outcome == "won":
                        winners[track_id].append(f"{who}-{index}" if who == "first" else f"rival-{index}")
            registers = [event for event in _read_events(path) if event.get("event") == "register"]
            attempted = {track_id for track_id, _ in steps}
            for track_id in RACE_IDS:
                lines = [event for event in registers if event.get("track_id") == track_id]
                if len(lines) > 1:
                    return f"DUPLICATE_REGISTER: {len(lines)} lines for {track_id}, titles={[e['title'] for e in lines]}"
                if (track_id in attempted) != (len(lines) == 1):
                    return f"LIVENESS: {track_id} attempted={track_id in attempted} but {len(lines)} line(s) were written"
                if len(winners[track_id]) != len(lines):
                    return (
                        f"SILENT_LOSER: {len(winners[track_id])} registrations of {track_id} succeeded "
                        f"but {len(lines)} line(s) were written"
                    )
                if lines and winners[track_id] != [lines[0]["title"]]:
                    return f"OVERWRITE: winner {winners[track_id]} but the ledger holds {lines[0]['title']!r}"
                replayed = ledger.tracks().get(track_id)
                if lines and (replayed is None or replayed.title != lines[0]["title"]):
                    return f"REPLAY_MISMATCH: {track_id} replays as {replayed!r}"
            return None

    return prop


def _enumerated_floor(domain: Sequence) -> int:
    """Distinct sequences of length 1 and 2 over `domain`: n + n*n, whatever the random cases add."""

    return len(domain) + len(domain) ** 2


@requires_flock
def test_work_ledger_bug25_race_registrations_write_one_line_per_track(monkeypatch: pytest.MonkeyPatch) -> None:
    # Arrange
    prop = _bug25_race_property(monkeypatch)

    # Act
    ran = _run_cases(prop, RACE_STEPS, BUG25_RACE_BASE_SEED, RANDOM_MAX_LEN)

    # Assert
    assert ran >= _enumerated_floor(RACE_STEPS)


@requires_flock
@pytest.mark.parametrize("point", [point for point in RACE_POINTS if point != "none"])
def test_work_ledger_bug25_race_every_point_fires_on_the_fixed_ledger(
    monkeypatch: pytest.MonkeyPatch, point: str
) -> None:
    # Arrange
    with tempfile.TemporaryDirectory() as tmp:
        ledger = JsonlWorkLedger(Path(tmp) / "work-ledger.jsonl", clock=_clock())
        if point in LOCK_POINTS and not hasattr(ledger, "_mutation_lock"):
            pytest.skip("the unfixed ledger has no mutation lock, so its lock points cannot fire")
        harness = _RaceHarness(ledger, monkeypatch)

        # Act
        harness.register("t1", point, 0)

        # Assert
        assert harness.fired, f"race point {point} never fired, so no interleaving there was tested"


@requires_flock
def test_work_ledger_bug25_race_second_registration_waits_then_is_refused(monkeypatch: pytest.MonkeyPatch) -> None:
    # Arrange: the rival starts after the first caller's existence check, with the lock held.
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "work-ledger.jsonl"
        ledger = JsonlWorkLedger(path, clock=_clock())
        harness = _RaceHarness(ledger, monkeypatch)

        # Act
        first, rival = harness.register("t1", "after_check", 0)

        # Assert
        registers = [event for event in _read_events(path) if event.get("event") == "register"]
        assert (first, rival) == ("won", "refused")
        assert [event["title"] for event in registers] == ["first-0"]


# ---------------------------------------------------------------------------
# BUG-25 (b): a track reaches CLOSED only through close_track, with closed_at and resolution.
# ---------------------------------------------------------------------------

CLOSED_IDS = ("t1", "t2")
# REGISTERED is the state a register leaves; the CLOSED spellings are the ones update_track must refuse.
CLOSED_STATUSES = ("REGISTERED", "IN_PROGRESS", "RUNNING", "BLOCKED", "CLOSED", "closed", " Closed ", "")
CLOSED_RESOLUTIONS = ("", "merged")
CLOSED_STEPS = (
    *(("register", track_id) for track_id in CLOSED_IDS),
    *(("update", track_id, status) for track_id in CLOSED_IDS for status in CLOSED_STATUSES),
    *(("close", track_id, resolution) for track_id in CLOSED_IDS for resolution in CLOSED_RESOLUTIONS),
)


VALID_RESOLUTION = "merged"
# close_track accepts these today and records no usable resolution (card mgm-zsq7).
MGM_ZSQ7_RESOLUTIONS = {"whitespace": "  ", "non_string": 1}


def _apply(ledger: JsonlWorkLedger, step: Sequence[object]) -> None:
    if step[0] == "register":
        ledger.register_track(step[1], f"title-{step[1]}", ())
    elif step[0] == "update":
        ledger.update_track(step[1], step[2], "note")
    else:
        ledger.close_track(step[1], step[2])


def _bug25_closed_property(steps: Sequence[Sequence[object]]) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "work-ledger.jsonl"
        ledger = JsonlWorkLedger(path, clock=_clock())
        for step in steps:
            before = _snapshot(path)
            was_active = step[1] in ledger.active_tracks()
            try:
                _apply(ledger, step)
            except ValueError:
                if _snapshot(path) != before:
                    return f"REFUSED_WROTE: {list(step)} raised but changed the ledger file"
                if step[0] == "close" and step[2] == VALID_RESOLUTION and was_active:
                    return f"LIVENESS: a valid close of the active track {step[1]} was refused"
                continue
            for track in ledger.tracks().values():
                # Same normalisation as update_track's refusal, so a spelling of CLOSED cannot slip past.
                is_closed = isinstance(track.status, str) and track.status.strip().upper() == "CLOSED"
                resolution = track.resolution if isinstance(track.resolution, str) else ""
                if is_closed and (track.closed_at is None or not resolution.strip()):
                    return (
                        f"CLOSED_INCOMPLETE: {track.track_id} is CLOSED with closed_at={track.closed_at!r} "
                        f"resolution={track.resolution!r} after {list(step)}"
                    )
        return None


def test_work_ledger_bug25_closed_needs_closed_at_and_resolution_and_refusal_writes_nothing() -> None:
    # Arrange / Act
    ran = _run_cases(_bug25_closed_property, CLOSED_STEPS, BUG25_CLOSED_BASE_SEED, RANDOM_MAX_LEN)

    # Assert
    assert ran >= _enumerated_floor(CLOSED_STEPS)


@pytest.mark.parametrize("kind", sorted(MGM_ZSQ7_RESOLUTIONS))
@pytest.mark.xfail(
    strict=True,
    raises=AssertionError,
    reason="mgm-zsq7: close_track accepts a whitespace-only or non-string resolution and records CLOSED without a usable one",
)
def test_work_ledger_bug25_closed_mgm_zsq7_unusable_resolution_is_refused(kind: str) -> None:
    # Arrange: register, then close with one unusable resolution. Once src refuses it, this passes and strict xfail flips.
    steps = (("register", "t1"), ("close", "t1", MGM_ZSQ7_RESOLUTIONS[kind]))

    # Act: exceptions other than a violation string propagate and fail the test.
    message = _bug25_closed_property(steps)

    # Assert: only the known gap may fail here; any other violation is a new defect, not an expected failure.
    if message is not None and violation_kind(message) != "CLOSED_INCOMPLETE":
        pytest.fail(f"unexpected violation, not the mgm-zsq7 gap: {message}")
    assert message is None, message


def test_work_ledger_bug25_closed_update_to_closed_is_refused_and_close_records_both_fields() -> None:
    # Arrange
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "work-ledger.jsonl"
        ledger = JsonlWorkLedger(path, clock=_clock())
        ledger.register_track("t1", "Track 1", ())
        before = _snapshot(path)

        # Act
        with pytest.raises(ValueError):
            ledger.update_track("t1", "CLOSED", "bypass")
        unchanged = _snapshot(path) == before
        closed = ledger.close_track("t1", "merged")

        # Assert
        assert unchanged, "a refused update_track(CLOSED) changed the ledger file"
        assert closed.status == "CLOSED"
        assert closed.resolution == "merged"
        assert closed.closed_at is not None
