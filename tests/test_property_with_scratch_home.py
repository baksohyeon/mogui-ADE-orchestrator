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
from windows_exec_surface import skip_windows_exec_surface

WRAPPER = Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "with-scratch-home"
MARKER_TIMEOUT_S = 5.0
WRAPPER_TIMEOUT_S = 20.0  # the wrapper's own grace plus KILL waits add up to 6s
GONE_TIMEOUT_S = 3.0
POLL_S = 0.05

# signal.SIGHUP does not exist on Windows, where the tests are skipped but the module is still imported.
SIGNALS = (
    {
        name: getattr(signal, f"SIG{name}")
        for name in ("HUP", "INT", "TERM", "USR1", "USR2", "PIPE", "QUIT", "ALRM")
    }
    if os.name == "posix"
    else {}
)
FAIL_STATUS = 7
# The child records its HOME while the directory exists, so the test knows scratch was there.
RECORD_HOME = '[ -d "$HOME" ] && echo "$HOME" > "$1/home.path"; '
PUBLISH_PID = 'echo $$ > "$1/child.tmp"; mv "$1/child.tmp" "$1/child.pid"; '
# Blocks on a same-group grandchild, so the property covers the whole group, not one pid.
# On TERM it lingers 0.3s and then records whether its HOME is already gone, so a wrapper that
# removes scratch before stopping the group, or exits without waiting for it, is caught.
BLOCKING_CHILD = (
    RECORD_HOME
    + 'trap \'sleep 0.3; [ -d "$HOME" ] || : > "$1/home-gone"; exit 0\' TERM; '
    + 'sleep 300 >/dev/null 2>&1 & echo $! > "$1/grandchild.pid"; '
    + PUBLISH_PID
    + "wait"
)
EXITING_CHILD = RECORD_HOME + PUBLISH_PID + 'exit "$2"'
# Exits 0 at once but leaves a background process in its group: the wrapper must stop it before removing scratch.
LINGERING_CHILD = (
    RECORD_HOME + 'sleep 300 >/dev/null 2>&1 & echo $! > "$1/grandchild.pid"; ' + PUBLISH_PID + "exit 0"
)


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


def _kill_group(repo: Path) -> None:
    """KILL the child's whole process group, if any member is still alive.

    The child is its group's leader (the wrapper makes it one), so its pid is the group id.
    """

    pids = _group_pids(repo)
    if not any(_alive(pid) for pid in pids):
        return
    child_pid = _read_pid(repo / "child.pid")
    if child_pid is not None:
        try:
            os.killpg(child_pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
    for pid in pids:
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass


def _scratch_existed(repo: Path) -> bool:
    """True when the child saw its HOME as a directory directly under the repo's scratch root."""

    try:
        home = Path((repo / "home.path").read_text(encoding="utf-8").strip())
    except OSError:
        return False
    return home.parent.resolve() == (repo / ".review" / "scratch").resolve()


def _judge(repo: Path, rc: int, expected_rc: int) -> str | None:
    """Judge the state at the instant the wrapper has exited: no grace period."""

    live = [pid for pid in _group_pids(repo) if _alive(pid)]
    scratch = _scratch_dirs(repo)
    if not _scratch_existed(repo):
        return f"SCRATCH_MISSING: the child never saw its HOME under .review/scratch, rc={rc}"
    if live and not scratch:
        return f"SCRATCH_REMOVED_UNDER_LIVE_CHILD: rc={rc} live={live}"
    if (repo / "home-gone").exists():
        return f"SCRATCH_REMOVED_UNDER_LIVE_CHILD: the child's HOME was gone while it still ran, rc={rc}"
    if live:
        return f"CHILD_SURVIVED: rc={rc} live={live}"
    if scratch:
        return f"SCRATCH_LEFT: rc={rc} dirs={[p.name for p in scratch]}"
    if rc != expected_rc:
        return f"BAD_STATUS: rc={rc} expected={expected_rc}"
    return None


def _run_scenario(scenario: str, repo: Path) -> str | None:
    is_signal = scenario in SIGNALS
    script = BLOCKING_CHILD if is_signal else LINGERING_CHILD if scenario == "linger" else EXITING_CHILD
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
        try:
            rc = proc.wait(timeout=WRAPPER_TIMEOUT_S)
        except subprocess.TimeoutExpired:
            return f"WRAPPER_HUNG: still running {WRAPPER_TIMEOUT_S}s after {scenario}"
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
        _kill_group(repo)


def _scenario_property(steps) -> str | None:
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        return _run_scenario(steps[0], repo)


@skip_windows_exec_surface
@pytest.mark.parametrize("scenario", ["HUP", "INT", "TERM"])
def test_bug17_signal_stops_group_before_scratch_is_removed(scenario: str) -> None:
    ran = check_property(_scenario_property, [(scenario, (scenario,))])

    assert ran == 1


@skip_windows_exec_surface
@pytest.mark.parametrize("scenario", ["normal", "fail"])
def test_bug17_child_exit_keeps_status_and_removes_scratch(scenario: str) -> None:
    ran = check_property(_scenario_property, [(scenario, (scenario,))])

    assert ran == 1


@skip_windows_exec_surface
@pytest.mark.parametrize("scenario", ["USR1", "USR2", "PIPE", "QUIT", "ALRM"])
def test_bigsignals_every_terminating_signal_stops_group_before_scratch_is_removed(scenario: str) -> None:
    ran = check_property(_scenario_property, [(scenario, (scenario,))])

    assert ran == 1


@skip_windows_exec_surface
def test_bigsignals_lingering_background_process_is_stopped_on_normal_exit() -> None:
    ran = check_property(_scenario_property, [("linger", ("linger",))])

    assert ran == 1
