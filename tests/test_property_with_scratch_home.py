"""Property tests for master-ops/scripts/with-scratch-home (BUG-17, fix #539).

Each test name carries its finding id, so `-k bug17` selects them.

BUG-17: the wrapper trapped EXIT, INT and TERM but not HUP, so SIGHUP ran the EXIT
cleanup (`rm -rf` of the scratch HOME) without stopping the child process group. An
orphan child kept running on a deleted HOME.

Property: for every ending in {HUP, INT, TERM signal, normal exit, failing child}, once
the wrapper has exited, no process of the child's group is alive, the scratch directory
is gone, and the exit status is 128+N for a signal or the child's own status. The shape
of the bug is asserted directly: scratch removed while a child is alive.

The wrapper runs in a throwaway git repository. The child writes its pid to a marker
file and blocks, so the signal always lands on a live child. Every wait is bounded and a
timeout is reported as a violation, so nothing can hang the suite.
"""

from __future__ import annotations

import os
import signal
import subprocess
import tempfile
import time
from pathlib import Path

import pytest

from property_support import check_property

posix_only = pytest.mark.skipif(
    os.name != "posix",
    reason="with-scratch-home is a bash script that relies on POSIX process groups",
)

WRAPPER = Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "with-scratch-home"
MARKER_TIMEOUT_S = 5.0
WRAPPER_TIMEOUT_S = 20.0  # the wrapper's own grace plus KILL waits add up to 6s
GONE_TIMEOUT_S = 3.0
POLL_S = 0.05

# signal.SIGHUP does not exist on Windows, where the tests are skipped but the module is still imported.
SIGNALS = (
    {name: getattr(signal, f"SIG{name}") for name in ("HUP", "INT", "TERM")}
    if os.name == "posix"
    else {}
)
FAIL_STATUS = 7
# Blocks on a same-group grandchild, so the property covers the whole group, not one pid.
BLOCKING_CHILD = (
    'sleep 300 >/dev/null 2>&1 & echo $! > "$1/grandchild.pid"; '
    'echo $$ > "$1/child.tmp"; mv "$1/child.tmp" "$1/child.pid"; wait'
)
EXITING_CHILD = 'echo $$ > "$1/child.tmp"; mv "$1/child.tmp" "$1/child.pid"; exit "$2"'


def _default_signals() -> None:
    """Restore default dispositions; a harness that ignores HUP or INT would hide the bug."""

    for sig in SIGNALS.values():
        signal.signal(sig, signal.SIG_DFL)


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    state = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False
    ).stdout.strip()
    return bool(state) and not state.startswith("Z")


def _read_pid(path: Path) -> int | None:
    try:
        return int(path.read_text(encoding="utf-8").strip())
    except (OSError, ValueError):
        return None


def _wait_until(done, timeout_s: float) -> bool:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if done():
            return True
        time.sleep(POLL_S)
    return done()


def _group_pids(repo: Path) -> list[int]:
    pids = (_read_pid(repo / "child.pid"), _read_pid(repo / "grandchild.pid"))
    return [pid for pid in pids if pid is not None]


def _scratch_dirs(repo: Path) -> list[Path]:
    return list((repo / ".review" / "scratch").glob("home.*"))


def _wait_for_wrapper(proc: subprocess.Popen, repo: Path) -> tuple[int | None, list[int] | None]:
    """Wait for the wrapper; also report any pids alive at the moment scratch is first seen gone.

    Returns ``(rc, live_pids)``; ``rc`` is None on timeout. ``live_pids`` is None when scratch
    was never seen gone while a tracked process lived, so the ordering result survives a later exit.
    """

    pids = _group_pids(repo)
    deadline = time.monotonic() + WRAPPER_TIMEOUT_S
    while proc.poll() is None and time.monotonic() < deadline:
        if not _scratch_dirs(repo):
            live = [pid for pid in pids if _alive(pid)]
            if live:
                return proc.wait(timeout=WRAPPER_TIMEOUT_S), live
        time.sleep(POLL_S / 5)
    return proc.poll(), None


def _judge(repo: Path, rc: int, expected_rc: int) -> str | None:
    pids = _group_pids(repo)
    all_gone = _wait_until(lambda: not any(_alive(pid) for pid in pids), GONE_TIMEOUT_S)
    scratch = _scratch_dirs(repo)
    if not all_gone and not scratch:
        return f"SCRATCH_REMOVED_UNDER_LIVE_CHILD: rc={rc} live={[p for p in pids if _alive(p)]}"
    if not all_gone:
        return f"CHILD_SURVIVED: rc={rc} live={[p for p in pids if _alive(p)]}"
    if scratch:
        return f"SCRATCH_LEFT: rc={rc} dirs={[p.name for p in scratch]}"
    if rc != expected_rc:
        return f"BAD_STATUS: rc={rc} expected={expected_rc}"
    return None


def _run_scenario(scenario: str, repo: Path) -> str | None:
    is_signal = scenario in SIGNALS
    script = BLOCKING_CHILD if is_signal else EXITING_CHILD
    command = ["bash", "-c", script, "child", str(repo), str(FAIL_STATUS if scenario == "fail" else 0)]
    stderr_path = repo / "wrapper.stderr"
    with stderr_path.open("wb") as stderr:
        proc = subprocess.Popen(
            ["bash", str(WRAPPER), *command],
            cwd=repo,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=stderr,
            start_new_session=True,
            preexec_fn=_default_signals,
        )
    try:
        if not _wait_until(lambda: _read_pid(repo / "child.pid") is not None, MARKER_TIMEOUT_S):
            return f"MARKER_TIMEOUT: child never wrote its pid within {MARKER_TIMEOUT_S}s"
        if is_signal:
            os.kill(proc.pid, SIGNALS[scenario])
        rc, removed_early = _wait_for_wrapper(proc, repo)
        if rc is None:
            return f"WRAPPER_HUNG: still running {WRAPPER_TIMEOUT_S}s after {scenario}"
        if removed_early is not None:
            return f"SCRATCH_REMOVED_UNDER_LIVE_CHILD: scratch gone while {removed_early} alive, rc={rc}"
        expected = 128 + int(SIGNALS[scenario]) if is_signal else (FAIL_STATUS if scenario == "fail" else 0)
        found = _judge(repo, rc, expected)
        if found is not None:
            stderr_text = stderr_path.read_text(encoding="utf-8", errors="replace").strip()
            return f"{found} stderr={stderr_text!r}"
        return None
    finally:
        if proc.poll() is None:
            # TERM first: a working wrapper stops its own child group, which a marker-less child needs.
            proc.terminate()
            try:
                proc.wait(timeout=GONE_TIMEOUT_S * 3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=WRAPPER_TIMEOUT_S)
        for pid in _group_pids(repo):
            if _alive(pid):
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


def _scenario_property(steps) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        return _run_scenario(steps[0], repo)


@posix_only
@pytest.mark.parametrize("scenario", ["HUP", "INT", "TERM"])
def test_bug17_signal_stops_group_before_scratch_is_removed(scenario: str) -> None:
    ran = check_property(_scenario_property, [(scenario, (scenario,))])

    assert ran == 1


@posix_only
@pytest.mark.parametrize("scenario", ["normal", "fail"])
def test_bug17_child_exit_keeps_status_and_removes_scratch(scenario: str) -> None:
    ran = check_property(_scenario_property, [(scenario, (scenario,))])

    assert ran == 1
