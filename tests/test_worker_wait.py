"""Regression coverage for master-ops/scripts/worker-wait.

worker-wait is self-contained (master-ops/ is template-applied into repos with
no src/ tree), so it is loaded via runpy exactly like tests/test_dispatch_gate.py
loads scripts/dispatch-gate, rather than imported as a package.
"""

from __future__ import annotations

import contextlib
import json
import os
import runpy
import signal
import stat
import sys
import time
from pathlib import Path

import pytest

from windows_exec_surface import skip_windows_exec_surface

_SCRIPTS_DIR = Path(__file__).resolve().parents[1] / "master-ops" / "scripts"
if str(_SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS_DIR))
import mogui_log  # noqa: E402

try:
    import fcntl  # noqa: F401

    _HAS_FLOCK = True
except ImportError:
    _HAS_FLOCK = False

requires_flock = pytest.mark.skipif(
    not _HAS_FLOCK,
    reason="needs a real flock: this platform has no fcntl, so worker-wait refuses its lock by name",
)


@pytest.fixture(autouse=True)
def _mogui_log_writes_to_tmp(tmp_path, monkeypatch):
    """worker-wait now emits `wait_verdict`/`wait_wake` through the shared,
    process-cached `mogui_log` module — without this, an actionable-verdict
    test would append real lines to the developer's own ~/.mogui/event-log.jsonl."""

    monkeypatch.setattr(mogui_log, "LOG_DIR", str(tmp_path / "mogui-log"))


def _script() -> Path:
    return Path(__file__).resolve().parents[1] / "master-ops" / "scripts" / "worker-wait"


def _load():
    return runpy.run_path(str(_script()), run_name="worker_wait_test")


def _write_executable(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IEXEC | stat.S_IXGRP | stat.S_IXOTH)


# --- _compute_verdict: pure, no subprocess ----------------------------------


def test_pid_gone_with_no_worker_done_is_dead() -> None:
    mod = _load()
    verdict = mod["_compute_verdict"](
        pid="123", pid_alive=False, age_seconds=1.0, stall_seconds=600, sweep_class="working"
    )
    assert verdict == "DEAD"
    # Failability: a verdict function that ignored pid_alive would call this working.
    assert (
        mod["_compute_verdict"](
            pid="123", pid_alive=True, age_seconds=1.0, stall_seconds=600, sweep_class="working"
        )
        != "DEAD"
    )


def test_pid_alive_output_stale_sweep_idle_is_stall() -> None:
    mod = _load()
    verdict = mod["_compute_verdict"](
        pid="123", pid_alive=True, age_seconds=9999.0, stall_seconds=600, sweep_class="idle"
    )
    assert verdict == "STALL"
    # Failability: fresh output must not be called STALL even with the same sweep class.
    assert (
        mod["_compute_verdict"](
            pid="123", pid_alive=True, age_seconds=1.0, stall_seconds=600, sweep_class="idle"
        )
        == "working"
    )


def test_pid_alive_output_fresh_is_working() -> None:
    mod = _load()
    assert (
        mod["_compute_verdict"](
            pid="123", pid_alive=True, age_seconds=5.0, stall_seconds=600, sweep_class=None
        )
        == "working"
    )


def test_no_pid_is_unknown() -> None:
    mod = _load()
    assert (
        mod["_compute_verdict"](
            pid=None, pid_alive=None, age_seconds=None, stall_seconds=600, sweep_class=None
        )
        == "UNKNOWN"
    )
    # Failability: a no-pid row must never be reported DEAD or STALL — those
    # verdicts require a measured pid per the contract.
    assert (
        mod["_compute_verdict"](
            pid=None, pid_alive=None, age_seconds=9999.0, stall_seconds=600, sweep_class="idle"
        )
        not in ("DEAD", "STALL")
    )


def test_no_pid_but_sweep_says_working_is_working() -> None:
    mod = _load()
    assert (
        mod["_compute_verdict"](
            pid=None, pid_alive=None, age_seconds=None, stall_seconds=600, sweep_class="working"
        )
        == "working"
    )


def test_pid_alive_but_age_unmeasured_is_unknown_not_stall() -> None:
    """STALL means measured-stale, not "the sweep said something other than
    working while we happened to have no age." An unreadable lastOutputAt
    (pane not found in terminal list) must not be silently read as stale."""

    mod = _load()
    verdict = mod["_compute_verdict"](
        pid="123", pid_alive=True, age_seconds=None, stall_seconds=600, sweep_class="idle"
    )
    assert verdict == "UNKNOWN"
    # Failability: the same sweep class with a measured, stale age IS STALL —
    # proving age_seconds, not just the sweep class, gates this verdict.
    assert (
        mod["_compute_verdict"](
            pid="123", pid_alive=True, age_seconds=9999.0, stall_seconds=600, sweep_class="idle"
        )
        == "STALL"
    )


def test_pid_liveness_could_not_be_measured_is_unknown_not_dead() -> None:
    """`pid_alive=None` means the measurement itself failed (bad pid data, `ps`
    missing or erroring) — not evidence the process is gone. Only a positive
    `ps` answer (`pid_alive=False`) may report DEAD, which the runbook tells
    the coordinator to act on with worker-abandon."""

    mod = _load()
    verdict = mod["_compute_verdict"](
        pid="123", pid_alive=None, age_seconds=1.0, stall_seconds=600, sweep_class="working"
    )
    assert verdict == "UNKNOWN"
    # Failability: the same inputs with liveness actually measured false IS DEAD.
    assert (
        mod["_compute_verdict"](
            pid="123", pid_alive=False, age_seconds=1.0, stall_seconds=600, sweep_class="working"
        )
        == "DEAD"
    )


def test_pid_alive_returns_none_for_unparseable_pid() -> None:
    mod = _load()
    assert mod["_pid_alive"]("not-a-number") is None
    # Failability: an empty pid must be unmeasurable just like a non-numeric one.
    assert mod["_pid_alive"]("") is None


@skip_windows_exec_surface
def test_pid_alive_returns_true_for_a_real_pid(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    ps = tmp_path / "ps"
    _write_executable(ps, "#!/usr/bin/env bash\n[ \"$2\" = 4242 ] && exit 0 || exit 1\n")
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    assert mod["_pid_alive"]("4242") is True
    # Failability: an unparseable pid must never reach `ps` and read alive.
    assert mod["_pid_alive"]("not-a-number") is None


@skip_windows_exec_surface
def test_pid_alive_returns_none_when_ps_cannot_run(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    monkeypatch.setenv("PATH", str(tmp_path))  # empty dir: no `ps` on PATH at all
    assert mod["_pid_alive"]("123") is None


# --- ledger indexing ---------------------------------------------------------


def test_ledger_index_maps_job_id_to_pid_and_pane(tmp_path: Path) -> None:
    mod = _load()
    ledger = tmp_path / "ledger.jsonl"
    ledger.write_text(
        "\n".join(
            [
                json.dumps({"job_id": "ctx_a", "kind": "host_diversity_audit"}),
                json.dumps({"job_id": "ctx_b", "worker_pid": "42", "pane": "term_b"}),
                json.dumps({"job_id": "ctx_b", "pane": "term_b_2"}),
                "not json",
            ]
        ),
        encoding="utf-8",
    )
    index = mod["_ledger_index"](ledger)
    assert "ctx_a" not in index
    assert index["ctx_b"] == {"pid": "42", "pane": "term_b_2"}


# --- lock ---------------------------------------------------------------------


def test_wait_lock_refuses_by_name_when_fcntl_is_missing(tmp_path: Path, monkeypatch, capsys) -> None:
    """Runs on every platform: with `fcntl` blocked the script still loads, the lock
    raises LockUnavailableError naming fcntl, and `main` exits 2 rather than waiting unlocked."""

    monkeypatch.setitem(sys.modules, "fcntl", None)
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("MOGUI_STATE_DIR", raising=False)
    mod = _load()

    with pytest.raises(mod["LockUnavailableError"], match="fcntl"):
        mod["_acquire_lock"]("run_x")
    assert mod["main"](["--run", "run_x"]) == 2
    assert "fcntl" in capsys.readouterr().err


@skip_windows_exec_surface
@requires_flock
def test_second_waiter_refuses_while_first_holds_the_flock(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("MOGUI_STATE_DIR", raising=False)

    first = mod["_acquire_lock"]("run_x")
    try:
        assert first is not None
        assert mod["_acquire_lock"]("run_x") is None
    finally:
        mod["_release_lock"](first)
    # Releasing frees the lock: nothing stale is left to lock the next waiter out.
    again = mod["_acquire_lock"]("run_x")
    assert again is not None
    mod["_release_lock"](again)


@skip_windows_exec_surface
@requires_flock
def test_leftover_lockfile_with_dead_pid_does_not_block(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("MOGUI_STATE_DIR", raising=False)

    lock_dir = tmp_path / ".mogui" / "worker-wait"
    lock_dir.mkdir(parents=True)
    lock_path = lock_dir / "run_x.lock"
    lock_path.write_text("99999", encoding="utf-8")

    acquired = mod["_acquire_lock"]("run_x")
    try:
        assert acquired is not None
        assert lock_path.read_text(encoding="utf-8").strip() == str(os.getpid())
    finally:
        mod["_release_lock"](acquired)


@skip_windows_exec_surface
@requires_flock
def test_main_exits_2_when_lock_is_held(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("MOGUI_STATE_DIR", raising=False)

    held = mod["_acquire_lock"]("run_x")
    try:
        assert held is not None
        assert mod["main"](["--run", "run_x"]) == 2
    finally:
        mod["_release_lock"](held)


# --- messaging: heartbeat ack-chain vs a real wake --------------------------


def _write_fake_orca_for_check(tmp_path: Path) -> Path:
    """A fake `orca` whose `orchestration check` replies vary by call count.

    Call 1: a heartbeat-only batch with a keepalive doc ahead of it (proves the
    raw_decode path, not json.loads, is what parses the stream).
    Call 2 (must carry --ack from call 1's deliveryId): a worker_done batch.
    """

    counter = tmp_path / "calls"
    counter.write_text("0", encoding="utf-8")
    script = tmp_path / "orca"
    _write_executable(
        script,
        f"""#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  n=$(cat "{counter}")
  n=$((n + 1))
  echo "$n" > "{counter}"
  if [ "$n" = "1" ]; then
    printf '{{"_keepalive": true}}'
    printf '{{"result": {{"deliveryId": "d1", "messages": [{{"type": "heartbeat"}}]}}}}'
  else
    ack_seen=0
    for a in "$@"; do [ "$a" = "d1" ] && ack_seen=1; done
    if [ "$ack_seen" != 1 ]; then
      echo "FAIL: second check call did not chain --ack d1" >&2
      exit 3
    fi
    printf '{{"result": {{"deliveryId": "d2", "messages": [{{"type": "worker_done", "from": "term_x", "subject": "done"}}]}}}}'
  fi
else
  echo "{{}}"
fi
""",
    )
    return script


@skip_windows_exec_surface
def test_heartbeat_batch_is_acked_and_rearmed_without_waking(tmp_path: Path, monkeypatch) -> None:
    """`_wait_for_message` makes exactly one `check` attempt per call — it never
    loops internally on a heartbeat, or `_accounting_pass` could be starved
    for as long as heartbeats keep arriving. The caller (`_run_loop`) is what
    re-arms by calling this again, once per pass, with the chained ack."""

    mod = _load()
    fake_orca_dir = tmp_path
    _write_fake_orca_for_check(fake_orca_dir)
    monkeypatch.setenv("PATH", f"{fake_orca_dir}:{os.environ['PATH']}")

    batch1, ack1 = mod["_wait_for_message"]("run_x", None)
    assert batch1 is None
    assert ack1 == "d1"

    batch2, ack2 = mod["_wait_for_message"]("run_x", ack1)
    assert batch2 is not None
    assert batch2["messages"][0]["type"] == "worker_done"
    assert batch2["deliveryId"] == "d2"
    # Failability: a version that still looped internally on the heartbeat
    # would return the worker_done batch from the FIRST call, making batch1
    # non-None above.


@skip_windows_exec_surface
def test_check_wait_ok_false_envelope_is_reported_as_failure_not_a_wake(
    tmp_path: Path, monkeypatch
) -> None:
    """A parseable `{"ok": false, ...}` response from `orca check --wait` must
    be treated as a check failure — never as a real delivery, even when the
    failed envelope happens to carry a populated `result` body (a retried or
    stale response, a proxy error page with an echoed-back payload)."""

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  printf '{"ok": false, "error": "auth expired", "result": {"deliveryId": "evil", "messages": [{"type": "worker_done"}]}}'
else
  echo "{}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    batch, ack = mod["_wait_for_message"]("run_x", None)

    assert batch is None
    assert ack is None
    # Failability: the pre-fix behavior ignored the top-level `ok` field
    # entirely and returned the embedded `result` as a real, non-None batch
    # (`deliveryId` "evil", a worker_done message) — a wake manufactured from
    # a call that never actually succeeded.


@skip_windows_exec_surface
def test_empty_result_with_no_messages_and_no_delivery_id_is_a_quiet_pass(
    tmp_path: Path, monkeypatch
) -> None:
    """A successful check call whose `result` has no messages and no
    `deliveryId` — timedOut or not — must never read as a wake."""

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  printf '{"result": {}}'
else
  echo "{}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    batch, ack = mod["_wait_for_message"]("run_x", None)

    assert batch is None
    assert ack is None
    # Failability: the pre-fix behavior returned `({}, None)` — a non-None
    # batch — for this exact envelope, since it lacks `timedOut` too.


@skip_windows_exec_surface
def test_heartbeat_without_delivery_id_is_quiet_and_keeps_the_prior_ack(
    tmp_path: Path, monkeypatch
) -> None:
    """A heartbeat batch with a missing/falsy `deliveryId` cannot be acked —
    there is nothing to send. It must not zero out an already-valid ack
    either, which would silence `--ack` on every future call and let orca
    replay the same heartbeat forever instead of blocking."""

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  printf '{"result": {"messages": [{"type": "heartbeat"}]}}'
else
  echo "{}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    batch, ack = mod["_wait_for_message"]("run_x", "already-acked")

    assert batch is None
    assert ack == "already-acked"
    # Failability: the pre-fix behavior returned `(None, None)` here (the
    # falsy `deliveryId` itself), discarding a still-valid prior ack.


@skip_windows_exec_surface
def test_wait_for_message_bounds_the_subprocess_and_treats_timeout_as_quiet(
    tmp_path: Path, monkeypatch
) -> None:
    """A wedged `orca check --wait` must not block `_wait_for_message`
    forever. Bound the subprocess with `timeout=` and treat
    `subprocess.TimeoutExpired` as a quiet pass, the same path as a
    server-side timeout.

    The production bound is `DEFAULT_CHECK_TIMEOUT_MS` (60s) plus a 30s
    margin — far too slow to wait out here. This patches both constants down
    via the loaded function's own `__globals__`, not the `runpy.run_path`
    return value: that return value is a snapshot dict distinct from the
    live namespace the function actually reads from, so assigning into it
    would silently fail to reach `_wait_for_message` at all — the exact
    false-negative a first draft of this test had.

    Asserts on real elapsed wall-clock time rather than on a `TimeoutError`
    raised by the `signal.setitimer` guard the loop tests use: that guard's
    `TimeoutError` is itself an `OSError` subclass, and `_wait_for_message`
    already has its own `except OSError` right below `except
    subprocess.TimeoutExpired` — a guard that actually fires here would be
    silently swallowed by that clause and the test would pass against a
    mutant that removes the bound entirely, the exact false-negative the
    `_flush_ack` bound test below documents for this same file. The guard is
    still carried as a backstop against a genuine unbounded hang, sized
    comfortably above the fake orca's fixed 5s sleep so it never actually
    fires in either the correct-code or the mutant run.
    """

    mod = _load()
    wait_for_message = mod["_wait_for_message"]
    wait_for_message.__globals__["DEFAULT_CHECK_TIMEOUT_MS"] = 100
    wait_for_message.__globals__["CHECK_WAIT_SUBPROCESS_TIMEOUT_MARGIN_SECONDS"] = 0.2

    orca = tmp_path / "orca"
    _write_executable(orca, "#!/usr/bin/env bash\nsleep 5\n")
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    with _wall_clock_guard(20):
        started = time.monotonic()
        batch, ack = wait_for_message("run_x", None)
        elapsed = time.monotonic() - started

    assert batch is None
    assert ack is None
    assert elapsed < 2.0
    # Failability: a version with no `timeout=` on the subprocess call lets
    # the fake orca's fixed 5s sleep run to completion instead of being cut
    # off at the shrunk ~0.3s bound, pushing `elapsed` well past 2.0s.


@skip_windows_exec_surface
def test_worker_done_wakes_and_is_not_acked(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    script = tmp_path / "orca"
    _write_executable(
        script,
        """#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  for a in "$@"; do [ "$a" = "--ack" ] && { echo "FAIL: worker_done call was acked" >&2; exit 3; }; done
  printf '{"result": {"deliveryId": "d9", "messages": [{"type": "worker_done"}]}}'
else
  echo "{}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    payload, ack = mod["_wait_for_message"]("run_x", None)

    assert payload["messages"][0]["type"] == "worker_done"
    # Not acked *by this call*: no --ack flag was ever sent for this delivery,
    # which the fake orca itself would have refused with exit 3 above had it
    # seen one. The returned ack is this batch's own deliveryId — correct to
    # return (a caller that chains it forward acks the batch it just saw, not
    # a stale one) but this caller does not chain it forward at all; it wakes
    # instead, leaving the batch itself unacknowledged for the coordinator.
    assert ack == "d9"


# --- accounting end to end: DEAD, STALL, working, OPEN_PANE in one pass ----


@skip_windows_exec_surface
def test_accounting_pass_end_to_end(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    monkeypatch.delenv("ORCA_TERMINAL_HANDLE", raising=False)

    dead_handle = "term_d0000000-0000-0000-0000-000000000001"
    stall_handle = "term_e0000000-0000-0000-0000-000000000002"
    work_handle = "term_a0000000-0000-0000-0000-000000000003"
    open_handle = "term_b0000000-0000-0000-0000-000000000004"
    fresh_unclassified_handle = "term_c0000000-0000-0000-0000-000000000005"

    now_ms = time.time() * 1000
    worker_list = {
        "ok": True,
        "result": {
            "workers": [
                {"dispatchId": "ctx_dead0001", "dispatchStatus": "dispatched", "agentTerminalHandle": dead_handle},
                {"dispatchId": "ctx_stall002", "dispatchStatus": "dispatched", "agentTerminalHandle": stall_handle},
                {"dispatchId": "ctx_work0003", "dispatchStatus": "dispatched", "agentTerminalHandle": work_handle},
                {"dispatchId": "ctx_open0004", "dispatchStatus": "completed", "agentTerminalHandle": open_handle},
                {"dispatchId": "ctx_fresh0005", "dispatchStatus": "dispatched", "agentTerminalHandle": fresh_unclassified_handle},
            ],
            "page": {"hasMore": False},
        }
    }
    terminal_list = {
        "ok": True,
        "result": {
            "terminals": [
                {"handle": dead_handle, "lastOutputAt": now_ms},
                {"handle": stall_handle, "lastOutputAt": now_ms - 9_999_000},
                {"handle": work_handle, "lastOutputAt": now_ms - 1_000},
                {"handle": open_handle, "lastOutputAt": now_ms},
                {"handle": fresh_unclassified_handle, "lastOutputAt": now_ms - 1_000},
            ]
        }
    }
    worker_list_path = tmp_path / "worker_list.json"
    terminal_list_path = tmp_path / "terminal_list.json"
    worker_list_path.write_text(json.dumps(worker_list, indent=2), encoding="utf-8")
    terminal_list_path.write_text(json.dumps(terminal_list, indent=2), encoding="utf-8")

    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
case "$1 $2" in
  "orchestration worker-list") cat "{worker_list_path}" ;;
  "terminal list")
    if printf '%s\\n' "$@" | grep -q -- '--json'; then
      cat "{terminal_list_path}"
    else
      awk -F'"' '/"handle"/{{print $4, "pane"}}' "{terminal_list_path}"
    fi
    ;;
  "terminal read")
    handle="$4"
    case "${{handle: -2}}" in
      01) echo "irrelevant, pid decides DEAD" ;;
      02) echo "❯ " ;;
      03)
        printf '%s\n' \
          '• Working (4s • esc to interrupt)' \
          '  └ Tip: Type / to open the command popup; Tab autocompletes slash commands.' \
          '› Ask Codex to do anything'
        ;;
      *) echo "" ;;
    esac
    ;;
  *) echo "{{}}" ;;
esac
""",
    )
    ps = tmp_path / "ps"
    _write_executable(
        ps,
        "#!/usr/bin/env bash\n[ \"$2\" = 4242 ] && exit 0 || exit 1\n",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    ledger = tmp_path / "ledger.jsonl"
    ledger.write_text(
        "\n".join(
            [
                json.dumps({"job_id": "ctx_dead0001", "worker_pid": "9999", "pane": dead_handle}),
                json.dumps({"job_id": "ctx_stall002", "worker_pid": "4242", "pane": stall_handle}),
                json.dumps({"job_id": "ctx_work0003", "worker_pid": "4242", "pane": work_handle}),
                json.dumps({"job_id": "ctx_fresh0005", "worker_pid": "4242", "pane": fresh_unclassified_handle}),
            ]
        ),
        encoding="utf-8",
    )

    rows, dispatched_count = mod["_accounting_pass"]("run_x", ledger, stall_seconds=60)

    assert dispatched_count == 4
    by_dispatch = {r["dispatch_id"]: r for r in rows if r["dispatch_id"]}
    assert by_dispatch["ctx_dead0001"]["verdict"] == "DEAD"
    assert by_dispatch["ctx_stall002"]["verdict"] == "STALL"
    assert by_dispatch["ctx_work0003"]["verdict"] == "working"
    assert by_dispatch["ctx_fresh0005"]["verdict"] == "working"

    open_rows = [r for r in rows if r["verdict"] == "OPEN_PANE"]
    assert len(open_rows) == 1
    assert open_rows[0]["pane"] == open_handle

    # Failability: shrinking the stall window to 0 turns the fresh-but-
    # unclassifiable pane's verdict from working to UNKNOWN, which would not
    # happen if age_seconds were computed wrong (e.g. never set, or ignored).
    # ctx_work0003 stays "working" regardless because its sweep class is
    # independently "working" — proving the two code paths are distinct.
    tight_rows, _ = mod["_accounting_pass"]("run_x", ledger, stall_seconds=0)
    by_dispatch_tight = {r["dispatch_id"]: r for r in tight_rows if r["dispatch_id"]}
    assert by_dispatch_tight["ctx_fresh0005"]["verdict"] == "UNKNOWN"
    assert by_dispatch_tight["ctx_work0003"]["verdict"] == "working"


# --- --reap: one worker-reap call per OPEN_PANE row, and none without it --


def _open_pane_fixture(tmp_path: Path):
    """One dispatched worker (never reaped) and one OPEN_PANE candidate with a
    resolvable task id (the row `--reap` should act on)."""

    dispatched_handle = "term_a0000000-0000-0000-0000-0000000000d1"
    open_handle = "term_b0000000-0000-0000-0000-0000000000d2"
    now_ms = time.time() * 1000
    worker_list_path = tmp_path / "worker_list.json"
    worker_list_path.write_text(
        json.dumps(
            {
                "ok": True,
                "result": {
                    "workers": [
                        {
                            "dispatchId": "ctx_live",
                            "taskId": "task_live",
                            "dispatchStatus": "dispatched",
                            "agentTerminalHandle": dispatched_handle,
                        },
                        {
                            "dispatchId": "ctx_settled",
                            "taskId": "task_settled",
                            "dispatchStatus": "completed",
                            "agentTerminalHandle": open_handle,
                        },
                    ],
                    "page": {"hasMore": False},
                },
            }
        ),
        encoding="utf-8",
    )
    terminal_list_path = tmp_path / "terminal_list.json"
    terminal_list_path.write_text(
        json.dumps(
            {
                "ok": True,
                "result": {
                    "terminals": [
                        {"handle": dispatched_handle, "lastOutputAt": now_ms},
                        {"handle": open_handle, "lastOutputAt": now_ms},
                    ]
                },
            }
        ),
        encoding="utf-8",
    )
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
case "$1 $2" in
  "orchestration worker-list") cat "{worker_list_path}" ;;
  "terminal list")
    if printf '%s\\n' "$@" | grep -q -- '--json'; then cat "{terminal_list_path}"
    else printf '%s pane\\n%s pane\\n' "{dispatched_handle}" "{open_handle}"; fi
    ;;
  "terminal read") echo "" ;;
  *) echo "{{}}" ;;
esac
""",
    )
    ledger = tmp_path / "ledger.jsonl"
    ledger.write_text(
        json.dumps({"job_id": "ctx_live", "worker_pid": "4242", "pane": dispatched_handle}) + "\n",
        encoding="utf-8",
    )
    ps = tmp_path / "ps"
    _write_executable(ps, "#!/usr/bin/env bash\n[ \"$2\" = 4242 ] && exit 0 || exit 1\n")
    return open_handle, ledger


@skip_windows_exec_surface
def test_wait_verdict_for_open_pane_carries_task_id(tmp_path: Path, monkeypatch) -> None:
    """dispatch-timeline can only join an OPEN_PANE row's verdict event to a
    task's timeline via the task id — OPEN_PANE rows have no dispatch id."""
    mod = _load()
    _open_handle, ledger = _open_pane_fixture(tmp_path)
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")
    log_path = tmp_path / "mogui-log" / "event-log.jsonl"

    mod["_accounting_pass"]("run_x", ledger, stall_seconds=600, reap=False)

    lines = [json.loads(line) for line in log_path.read_text().splitlines() if line.strip()]
    verdict_lines = [
        line
        for line in lines
        if line.get("event") == "wait_verdict" and line.get("verdict") == "OPEN_PANE"
    ]
    assert len(verdict_lines) == 1
    assert verdict_lines[0]["task_id"] == "task_settled"
    # Failability: a version that dropped the task id for OPEN_PANE rows
    # (they have no dispatch id) would leave this field empty, and
    # dispatch-timeline would have no way to join the event to task_settled.


@skip_windows_exec_surface
def test_reap_flag_invokes_reaper_once_per_open_pane_row(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    open_handle, ledger = _open_pane_fixture(tmp_path)
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    fake_worker_reap = tmp_path / "worker-reap"
    _write_executable(
        fake_worker_reap,
        """#!/usr/bin/env bash
echo "$@" >> "$(dirname "$0")/reap_calls.txt"
echo '{"record": {"actions_taken": "terminal_closed:'"$2"'"}, "dry_run": false}'
""",
    )
    # Same live-namespace patch technique used elsewhere in this file: runpy's
    # returned dict is a snapshot, so patching `_accounting_pass`'s own
    # __globals__ (shared with every function this module defines) is what
    # actually reaches `_reap_open_pane`'s call to `_reaper_script_path()`.
    mod["_accounting_pass"].__globals__["_reaper_script_path"] = lambda: fake_worker_reap

    rows, _ = mod["_accounting_pass"]("run_x", ledger, stall_seconds=600, reap=True)

    open_rows = [r for r in rows if r["verdict"] == "OPEN_PANE"]
    assert len(open_rows) == 1
    assert open_rows[0]["pane"] == open_handle
    assert open_rows[0]["reap"]["reaped"] is True

    calls_file = tmp_path / "reap_calls.txt"
    assert calls_file.exists()
    calls = calls_file.read_text().strip().splitlines()
    assert len(calls) == 1
    assert "--task-id task_settled" in calls[0]
    # Failability: a version that called the reaper for every row (not just
    # OPEN_PANE) would write more than one line here, since a dispatched row
    # is present in this fixture too.


@skip_windows_exec_surface
def test_without_reap_flag_no_reaper_call_and_no_reap_key(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    open_handle, ledger = _open_pane_fixture(tmp_path)
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    fake_worker_reap = tmp_path / "worker-reap"
    _write_executable(
        fake_worker_reap,
        """#!/usr/bin/env bash
echo "FAIL: worker-reap must not be called without --reap" >> "$(dirname "$0")/reap_calls.txt"
exit 1
""",
    )
    mod["_accounting_pass"].__globals__["_reaper_script_path"] = lambda: fake_worker_reap

    rows, _ = mod["_accounting_pass"]("run_x", ledger, stall_seconds=600, reap=False)

    open_rows = [r for r in rows if r["verdict"] == "OPEN_PANE"]
    assert len(open_rows) == 1
    assert "reap" not in open_rows[0]
    assert "task_id" not in open_rows[0]
    assert not (tmp_path / "reap_calls.txt").exists()
    # Failability: a version that always added task_id to OPEN_PANE rows
    # (regardless of --reap) would change the --once --json projection PR
    # #151 shipped without --reap, breaking byte-compatibility with it.


# --- _reap_open_pane: every refusal branch, not just the happy path --------


def test_reap_open_pane_refuses_with_no_task_id() -> None:
    mod = _load()
    assert mod["_reap_open_pane"](None) == {"reaped": False, "reason": "no_task_id"}


def test_reap_open_pane_refuses_when_reaper_script_not_found() -> None:
    mod = _load()
    mod["_reap_open_pane"].__globals__["_reaper_script_path"] = lambda: None
    assert mod["_reap_open_pane"]("task_x") == {
        "reaped": False,
        "reason": "worker_reap_not_found",
    }


@skip_windows_exec_surface
def test_reap_open_pane_refuses_when_reaper_exits_nonzero(tmp_path: Path) -> None:
    mod = _load()
    fake_worker_reap = tmp_path / "worker-reap"
    _write_executable(
        fake_worker_reap,
        """#!/usr/bin/env bash
echo '{"record": {"actions_taken": "terminal_left:t1:pane_absent"}}'
exit 3
""",
    )
    mod["_reap_open_pane"].__globals__["_reaper_script_path"] = lambda: fake_worker_reap
    row = mod["_reap_open_pane"]("task_x")
    assert row["reaped"] is False
    assert row["reason"] == "reap_exit_3"


@skip_windows_exec_surface
def test_reap_open_pane_refuses_on_unparseable_output(tmp_path: Path) -> None:
    mod = _load()
    fake_worker_reap = tmp_path / "worker-reap"
    _write_executable(fake_worker_reap, "#!/usr/bin/env bash\necho 'not json'\n")
    mod["_reap_open_pane"].__globals__["_reaper_script_path"] = lambda: fake_worker_reap
    row = mod["_reap_open_pane"]("task_x")
    assert row["reaped"] is False
    assert row["reason"].startswith("reap_unparseable")


@skip_windows_exec_surface
def test_reap_open_pane_refuses_on_non_object_json(tmp_path: Path) -> None:
    """A parseable non-object response (`[]`, `null`, ...) must not reach
    `payload.get()` and raise — it is a refusal like any other malformed
    reply."""
    mod = _load()
    fake_worker_reap = tmp_path / "worker-reap"
    _write_executable(fake_worker_reap, "#!/usr/bin/env bash\necho 'null'\n")
    mod["_reap_open_pane"].__globals__["_reaper_script_path"] = lambda: fake_worker_reap
    row = mod["_reap_open_pane"]("task_x")
    assert row["reaped"] is False
    assert row["reason"].startswith("reap_unparseable")


@skip_windows_exec_surface
def test_reap_open_pane_refuses_when_reaper_exec_fails(tmp_path: Path) -> None:
    mod = _load()
    missing_script = tmp_path / "does-not-exist"
    mod["_reap_open_pane"].__globals__["_reaper_script_path"] = lambda: missing_script
    row = mod["_reap_open_pane"]("task_x")
    assert row["reaped"] is False
    assert row["reason"].startswith("reap_failed:")


@skip_windows_exec_surface
def test_reap_open_pane_reports_reaped_false_for_a_safety_refusal(tmp_path: Path) -> None:
    """`worker-reap` exits 0 even for a safety refusal (a `terminal_left:*`
    record) — `reaped` must come from the record's actions, not exit code."""
    mod = _load()
    fake_worker_reap = tmp_path / "worker-reap"
    _write_executable(
        fake_worker_reap,
        """#!/usr/bin/env bash
echo '{"record": {"actions_taken": "terminal_left:t1:agent_process_unmeasured"}, "dry_run": false}'
""",
    )
    mod["_reap_open_pane"].__globals__["_reaper_script_path"] = lambda: fake_worker_reap
    row = mod["_reap_open_pane"]("task_x")
    assert row["reaped"] is False
    # Failability: a version that read `reaped` off the process exit code
    # (0 here) would call this a successful reap.


# --- worker-list failure must never read as an empty, settled Run ----------


@skip_windows_exec_surface
def test_worker_list_failure_raises_instead_of_reporting_empty(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(orca, "#!/usr/bin/env bash\nexit 1\n")
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    with pytest.raises(mod["WorkerListError"]):
        mod["_worker_list"]("run_x")


@skip_windows_exec_surface
def test_worker_list_pane_to_task_map_keeps_the_latest_claim(
    tmp_path: Path, monkeypatch
) -> None:
    """Two worker-list rows can name the same pane: an older dispatch that
    once held it, and the dispatch that claimed it since. An `OPEN_PANE`
    verdict and its `--reap` target both come from this handle's row, so
    `handle_status` and `handle_task_id` must agree on which row that is —
    the latter claim, not whichever row `orca` happened to list first."""

    mod = _load()
    handle = "term_a0000000-0000-0000-0000-0000000000d1"
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
echo '{{"ok": true, "result": {{"workers": [
  {{"dispatchId": "ctx_old", "taskId": "task_old", "dispatchStatus": "dispatched", "agentTerminalHandle": "{handle}"}},
  {{"dispatchId": "ctx_new", "taskId": "task_new", "dispatchStatus": "completed", "agentTerminalHandle": "{handle}"}}
], "page": {{"hasMore": false}}}}}}'
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    _dispatched, handle_status, handle_task_id = mod["_worker_list"]("run_x")

    assert handle_task_id[handle] == "task_new"
    assert handle_status[handle] == "completed"
    # Failability: a version that kept the first row seen per pane for
    # either map would leave handle_task_id "task_old" or handle_status
    # "dispatched", pointing an OPEN_PANE verdict and its --reap target at
    # the wrong (already-settled) dispatch instead of the one that reused
    # the pane.


@skip_windows_exec_surface
def test_orca_json_rejects_a_well_formed_but_failed_envelope(tmp_path: Path, monkeypatch) -> None:
    """Exit 0 with parseable JSON is not success unless the envelope's own
    `"ok"` field says so — an `{"ok": false, ...}` error response must not be
    read as a valid (if empty) worker-list result."""

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
echo '{"ok": false, "error": "auth expired"}'
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    assert mod["_orca_json"](["orca", "orchestration", "worker-list"]) is None
    with pytest.raises(mod["WorkerListError"]):
        mod["_worker_list"]("run_x")


@skip_windows_exec_surface
def test_once_mode_reports_failure_instead_of_false_success(tmp_path: Path, monkeypatch) -> None:
    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(orca, "#!/usr/bin/env bash\nexit 1\n")
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")
    ledger = tmp_path / "ledger.jsonl"
    ledger.write_text("", encoding="utf-8")

    rc = mod["main"](["--once", "--run", "run_x", "--ledger", str(ledger)])
    assert rc == 2
    # Failability: the pre-fix behavior returned 0 here (empty list == success).


# --- _run_loop: return on wake, never re-enter with a stale ack -------------

LOOP_TEST_WALL_CLOCK_GUARD_SECONDS = 5


@contextlib.contextmanager
def _wall_clock_guard(seconds: float = LOOP_TEST_WALL_CLOCK_GUARD_SECONDS):
    """A regression that makes `_run_loop` re-enter `check --wait` forever
    hangs the whole suite instead of failing this one test — the fake
    `orca` above answers a second call with `exit 3`, which only fails the
    test if something actually reads that exit code; an infinite loop never
    gets that far. POSIX-only (`SIGALRM`); every caller is already marked
    `@skip_windows_exec_surface`.
    """

    def _on_alarm(signum, frame):
        raise TimeoutError(f"test exceeded its {seconds}s wall-clock guard — main() never returned")

    previous = signal.signal(signal.SIGALRM, _on_alarm)
    signal.setitimer(signal.ITIMER_REAL, seconds)
    try:
        yield
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous)


@skip_windows_exec_surface
@requires_flock
def test_run_loop_returns_immediately_after_a_real_delivery(tmp_path: Path, monkeypatch) -> None:
    """The historical bug: after printing a real (non-heartbeat) delivery, the
    loop re-entered `check --wait` with the same already-seen ack, which would
    just replay the same unacknowledged batch forever instead of returning
    control to the coordinator who is supposed to act and ack it."""

    mod = _load()
    monkeypatch.delenv("ORCA_TERMINAL_HANDLE", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))

    handle = "term_a0000000-0000-0000-0000-000000000009"
    worker_list_path = tmp_path / "worker_list.json"
    worker_list_path.write_text(
        json.dumps(
            {
                "ok": True,
                "result": {
                    "workers": [
                        {
                            "dispatchId": "ctx_x",
                            "dispatchStatus": "dispatched",
                            "agentTerminalHandle": handle,
                        }
                    ],
                    "page": {"hasMore": False},
                },
            }
        ),
        encoding="utf-8",
    )
    terminal_list_path = tmp_path / "terminal_list.json"
    terminal_list_path.write_text(
        json.dumps(
            {"ok": True, "result": {"terminals": [{"handle": handle, "lastOutputAt": time.time() * 1000}]}}
        ),
        encoding="utf-8",
    )
    ledger = tmp_path / "ledger.jsonl"
    ledger.write_text(
        json.dumps({"job_id": "ctx_x", "worker_pid": "4242", "pane": handle}),
        encoding="utf-8",
    )

    calls = tmp_path / "check_calls"
    calls.write_text("0", encoding="utf-8")
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
case "$1 $2" in
  "orchestration worker-list") cat "{worker_list_path}" ;;
  "terminal list")
    if printf '%s\\n' "$@" | grep -q -- '--json'; then cat "{terminal_list_path}"
    else echo "{handle} pane"; fi
    ;;
  "terminal read") echo "esc to interrupt" ;;
  "orchestration check")
    n=$(cat "{calls}"); n=$((n + 1)); echo "$n" > "{calls}"
    if [ "$n" -gt 1 ]; then
      echo "FAIL: check --wait was called again after a real delivery" >&2
      exit 3
    fi
    printf '{{"result": {{"deliveryId": "d1", "messages": [{{"type": "worker_done"}}]}}}}'
    ;;
  *) echo "{{}}" ;;
esac
""",
    )
    ps = tmp_path / "ps"
    _write_executable(ps, "#!/usr/bin/env bash\n[ \"$2\" = 4242 ] && exit 0 || exit 1\n")
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    with _wall_clock_guard():
        rc = mod["main"](["--run", "run_x", "--ledger", str(ledger)])

    assert rc == 0
    assert calls.read_text().strip() == "1"


@skip_windows_exec_surface
@requires_flock
def test_run_loop_exits_without_waiting_when_already_settled(tmp_path: Path, monkeypatch) -> None:
    """An already-settled Run must not incur a full `check --wait` timeout
    before the first accounting pass even runs."""

    mod = _load()
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    calls = tmp_path / "check_calls"
    calls.write_text("0", encoding="utf-8")
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
case "$1 $2" in
  "orchestration worker-list") echo '{{"ok": true, "result": {{"workers": [], "page": {{"hasMore": false}}}}}}' ;;
  "terminal list")
    if printf '%s\\n' "$@" | grep -q -- '--json'; then echo '{{"ok": true, "result": {{"terminals": []}}}}'; fi ;;
  "orchestration check")
    n=$(cat "{calls}"); n=$((n + 1)); echo "$n" > "{calls}"
    echo "FAIL: check --wait must not run when nothing is dispatched" >&2
    exit 3
    ;;
  *) echo "{{}}" ;;
esac
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    with _wall_clock_guard():
        rc = mod["main"](["--run", "run_empty", "--ledger", str(tmp_path / "ledger.jsonl")])

    assert rc == 0
    assert calls.read_text().strip() == "0"


@skip_windows_exec_surface
@requires_flock
def test_run_loop_flushes_a_heartbeats_ack_when_the_next_pass_wakes(
    tmp_path: Path, monkeypatch
) -> None:
    """The heartbeat's own ack is only ever chained forward into the *next*
    `_wait_for_message` call. When the pass right after a heartbeat is the
    one that returns control — here, the dispatch's pid dies between the
    pre-wait accounting pass and the post-heartbeat one, producing an
    actionable DEAD verdict — there is no next call left to carry that ack,
    so `_run_loop` must flush it directly instead of dropping it."""

    mod = _load()
    monkeypatch.delenv("ORCA_TERMINAL_HANDLE", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))

    handle = "term_a0000000-0000-0000-0000-00000000000a"
    worker_list_path = tmp_path / "worker_list.json"
    worker_list_path.write_text(
        json.dumps(
            {
                "ok": True,
                "result": {
                    "workers": [
                        {
                            "dispatchId": "ctx_x",
                            "dispatchStatus": "dispatched",
                            "agentTerminalHandle": handle,
                        }
                    ],
                    "page": {"hasMore": False},
                },
            }
        ),
        encoding="utf-8",
    )
    terminal_list_path = tmp_path / "terminal_list.json"
    terminal_list_path.write_text(
        json.dumps(
            {"ok": True, "result": {"terminals": [{"handle": handle, "lastOutputAt": time.time() * 1000}]}}
        ),
        encoding="utf-8",
    )
    ledger = tmp_path / "ledger.jsonl"
    ledger.write_text(
        json.dumps({"job_id": "ctx_x", "worker_pid": "4242", "pane": handle}),
        encoding="utf-8",
    )

    ps_calls = tmp_path / "ps_calls"
    ps_calls.write_text("0", encoding="utf-8")
    ps = tmp_path / "ps"
    _write_executable(
        ps,
        f"""#!/usr/bin/env bash
n=$(cat "{ps_calls}"); n=$((n + 1)); echo "$n" > "{ps_calls}"
[ "$n" = "1" ] && exit 0 || exit 1
""",
    )

    check_calls = tmp_path / "check_calls"
    check_calls.write_text("0", encoding="utf-8")
    ack_flush_seen = tmp_path / "ack_flush_seen"
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
case "$1 $2" in
  "orchestration worker-list") cat "{worker_list_path}" ;;
  "terminal list")
    if printf '%s\\n' "$@" | grep -q -- '--json'; then cat "{terminal_list_path}"
    else echo "{handle} pane"; fi
    ;;
  "terminal read") echo "esc to interrupt" ;;
  "orchestration check")
    for a in "$@"; do [ "$a" = "d1" ] && echo yes > "{ack_flush_seen}"; done
    n=$(cat "{check_calls}"); n=$((n + 1)); echo "$n" > "{check_calls}"
    if [ "$n" = "1" ]; then
      printf '{{"result": {{"deliveryId": "d1", "messages": [{{"type": "heartbeat"}}]}}}}'
    else
      printf '{{"result": {{"timedOut": true}}}}'
    fi
    ;;
  *) echo "{{}}" ;;
esac
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    with _wall_clock_guard():
        rc = mod["main"](["--run", "run_x", "--ledger", str(ledger)])

    assert rc == 0
    assert ack_flush_seen.exists()
    # Failability: a version that only chains a heartbeat's ack into a next
    # `_wait_for_message` call — which never happens here, since this exact
    # pass is the one that wakes on the newly-DEAD row — would leave "d1"
    # unacked and this file would never be written.


# --- _flush_ack: ack without --wait must not eat a queued delivery ----------


@skip_windows_exec_surface
def test_flush_ack_emits_a_queued_worker_done_instead_of_dropping_it(
    tmp_path: Path, monkeypatch
) -> None:
    """A delivery may already be queued behind the heartbeat being flushed —
    `_flush_ack` must surface it rather than silently discarding the check
    output, which is exactly how a `check --ack --wait` call whose result is
    thrown away drops a queued `worker_done`."""

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  for a in "$@"; do [ "$a" = "--wait" ] && { echo "FAIL: ack flush must not --wait" >&2; exit 3; }; done
  ack_seen=0
  for a in "$@"; do [ "$a" = "d1" ] && ack_seen=1; done
  if [ "$ack_seen" != 1 ]; then
    echo "FAIL: ack flush did not ack d1" >&2
    exit 3
  fi
  printf '{"result": {"deliveryId": "d9", "messages": [{"type": "worker_done", "from": "term_x", "subject": "done"}]}}'
else
  echo "{}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    batch = mod["_flush_ack"]("run_x", "d1")

    assert batch is not None
    assert batch["messages"][0]["type"] == "worker_done"
    assert batch["deliveryId"] == "d9"
    # Failability: a version that discards the check subprocess's output (the
    # pre-fix pattern) returns None unconditionally instead of this batch.


@skip_windows_exec_surface
def test_flush_ack_chains_through_a_queued_heartbeat_to_a_real_delivery(
    tmp_path: Path, monkeypatch
) -> None:
    """The queued item behind a flushed heartbeat can itself be another
    heartbeat — `_flush_ack` must ack that one too and keep looking, bounded
    to `MAX_ACK_FLUSH_ROUNDS`, rather than stopping at the first heartbeat."""

    mod = _load()
    counter = tmp_path / "calls"
    counter.write_text("0", encoding="utf-8")
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        f"""#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  n=$(cat "{counter}"); n=$((n + 1)); echo "$n" > "{counter}"
  if [ "$n" = "1" ]; then
    ack_seen=0
    for a in "$@"; do [ "$a" = "d1" ] && ack_seen=1; done
    [ "$ack_seen" = "1" ] || {{ echo "FAIL: round 1 did not ack d1" >&2; exit 3; }}
    printf '{{"result": {{"deliveryId": "d2", "messages": [{{"type": "heartbeat"}}]}}}}'
  else
    ack_seen=0
    for a in "$@"; do [ "$a" = "d2" ] && ack_seen=1; done
    [ "$ack_seen" = "1" ] || {{ echo "FAIL: round 2 did not ack d2" >&2; exit 3; }}
    printf '{{"result": {{"deliveryId": "d3", "messages": [{{"type": "worker_done"}}]}}}}'
  fi
else
  echo "{{}}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    batch = mod["_flush_ack"]("run_x", "d1")

    assert batch is not None
    assert batch["deliveryId"] == "d3"
    assert batch["messages"][0]["type"] == "worker_done"
    assert counter.read_text().strip() == "2"


@skip_windows_exec_surface
def test_flush_ack_bounds_the_subprocess_and_reports_the_unacked_id(
    tmp_path: Path, monkeypatch, capsys
) -> None:
    """A wedged `orca` must not hang `_flush_ack` — and the per-Run lock held
    behind it — forever. Bound each round with `timeout=` and name the
    delivery id that never got acked so the coordinator can ack it by hand.

    Measures wall-clock time directly against the production 5s bound rather
    than via the SIGALRM-based `_wall_clock_guard`: that guard's
    `TimeoutError` is itself an `OSError` subclass, so it would be silently
    swallowed by `_flush_ack`'s own `except OSError` and this test would pass
    even against an unbounded `subprocess.run` — the exact false-negative a
    first draft of this test had. `runpy.run_path`'s returned namespace is
    also a snapshot, not the running module's live `__globals__`, so
    monkeypatching the module's timeout constant here would not reach the
    already-defined `_flush_ack` closure either — the fake orca's sleep must
    outlast the real bound instead.
    """

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
if [ "$1 $2" = "orchestration check" ]; then
  sleep 10
else
  echo "{}"
fi
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    started = time.monotonic()
    batch = mod["_flush_ack"]("run_x", "d1")
    elapsed = time.monotonic() - started

    assert batch is None
    assert elapsed < 8.0
    assert "d1" in capsys.readouterr().err
    # Failability: a version with no `timeout=` on the subprocess call blocks
    # for the fake orca's full 10s sleep instead of returning within ~5s.


@skip_windows_exec_surface
def test_flush_ack_reports_the_delivery_id_when_orca_fails_to_run(
    tmp_path: Path, monkeypatch, capsys
) -> None:
    """`orca` missing entirely raises `FileNotFoundError`, an `OSError`
    subclass — `_flush_ack` must name the delivery id and the failure on
    stderr instead of returning `None` with no trace, the same wording
    family as `_wait_for_message`'s own `except OSError` line.

    Failability: a version with a bare `except OSError: return None` (the
    pre-fix code) returns `None` here too but leaves stderr empty.
    """

    mod = _load()
    monkeypatch.setenv("PATH", str(tmp_path))  # empty dir: no `orca` on PATH at all

    batch = mod["_flush_ack"]("run_x", "d1")

    assert batch is None
    err = capsys.readouterr().err
    assert "d1" in err
    assert "failed to run" in err


@skip_windows_exec_surface
def test_flush_ack_reports_the_delivery_id_on_a_malformed_envelope(
    tmp_path: Path, monkeypatch, capsys
) -> None:
    """A non-zero exit or unparseable JSON from the ack-flush `check` call
    must not vanish silently either: `_flush_ack` names the delivery id on
    stderr, the same wording family as `_wait_for_message`'s malformed-
    envelope line.

    Failability: a version that falls straight through to `return None`
    without a `print` (the pre-fix code) returns `None` here too but leaves
    stderr empty.
    """

    mod = _load()
    orca = tmp_path / "orca"
    _write_executable(
        orca,
        """#!/usr/bin/env bash
echo "not json"
exit 1
""",
    )
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")

    batch = mod["_flush_ack"]("run_x", "d1")

    assert batch is None
    err = capsys.readouterr().err
    assert "d1" in err
    assert "malformed envelope" in err
