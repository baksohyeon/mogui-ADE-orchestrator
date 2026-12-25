from __future__ import annotations

import io
import json
import os
from pathlib import Path

import pytest

from master_runtime.core import digest_loop
from master_runtime.core.acceptance.process import (
    DEFAULT_PROCESS_TIMEOUT_SECONDS,
    ProcessResult,
)
from master_runtime.core.digest_loop import (
    DigestConfig,
    JobObservation,
    JobStatus,
    ProcessStatus,
    RepoConfig,
    RepoObservation,
    Snapshot,
    TriageClassification,
    baseline_with_expected_updates,
    build_digest_report,
    cli_main,
    load_baseline,
    render_digest,
    save_baseline,
    suggest_next_interval_seconds,
    triage_snapshot,
    _classify_job_log,
    _collect_jobs,
    _collect_processes,
    _collect_repo,
)


def test_echo_repo_drift_is_classified_from_ledger_tail() -> None:
    snapshot = Snapshot(
        repos=(
            RepoObservation(name="app", path="/work/app", head="new-head", dirty=False),
        ),
        ledger_entries=(
            {
                "decision": "ALLOW",
                "job_id": "job-1",
                "repo": "app",
                "new_head": "new-head",
            },
        ),
    )
    baseline = {
        "repos": {
            "app": {"path": "/work/app", "head": "old-head", "dirty": False},
        }
    }

    result = triage_snapshot(snapshot, baseline)

    assert [item.classification for item in result.items] == [
        TriageClassification.ECHO,
    ]
    assert result.has_unexplained is False


def test_expected_repo_drift_updates_baseline_target() -> None:
    snapshot = Snapshot(
        repos=(
            RepoObservation(name="app", path="/work/app", head="new-head", dirty=False),
        )
    )
    baseline = {
        "repos": {
            "app": {"path": "/work/app", "head": "old-head", "dirty": False},
        },
        "expected": {
            "repos": {
                "app": {"path": "/work/app", "head": "new-head", "dirty": False},
            }
        },
    }

    result = triage_snapshot(snapshot, baseline)
    updated = baseline_with_expected_updates(baseline, result)

    assert [item.classification for item in result.items] == [
        TriageClassification.EXPECTED,
    ]
    assert updated["repos"]["app"]["head"] == "new-head"
    assert "app" not in updated["expected"]["repos"]


def test_unexplained_repo_drift_is_reported_without_baseline_update() -> None:
    snapshot = Snapshot(
        repos=(
            RepoObservation(name="app", path="/work/app", head="new-head", dirty=False),
        )
    )
    baseline = {
        "repos": {
            "app": {"path": "/work/app", "head": "old-head", "dirty": False},
        }
    }

    result = triage_snapshot(snapshot, baseline)
    updated = baseline_with_expected_updates(baseline, result)

    assert [item.classification for item in result.items] == [
        TriageClassification.UNEXPLAINED,
    ]
    assert result.has_unexplained is True
    assert updated["repos"]["app"]["head"] == "old-head"


def test_collect_repo_git_calls_use_the_long_timeout_not_the_probe_default(
    tmp_path: Path, monkeypatch
) -> None:
    # These git calls ran with no timeout before the shared runner existed;
    # a slow `git status` on a large repo must not get killed at the 30s
    # probe default and reported back as a false-clean tree.
    seen_timeouts = []

    def fake_run_process(args, cwd, timeout_seconds=None, **kwargs):
        seen_timeouts.append(timeout_seconds)
        if args[-1] == "HEAD":
            return ProcessResult(argv=tuple(args), returncode=0, stdout="abc123\n")
        return ProcessResult(argv=tuple(args), returncode=0, stdout="")

    monkeypatch.setattr(
        "master_runtime.core.digest_loop.run_process", fake_run_process
    )

    _collect_repo(RepoConfig(name="app", path=tmp_path))

    assert seen_timeouts == [DEFAULT_PROCESS_TIMEOUT_SECONDS, DEFAULT_PROCESS_TIMEOUT_SECONDS]


def test_collect_processes_records_a_launch_oserror_and_continues(monkeypatch) -> None:
    # run_process deliberately lets an OSError other than FileNotFoundError/
    # PermissionError/TimeoutExpired propagate (e.g. EMFILE); one pattern's
    # launch failure must not stop the remaining patterns from being
    # observed.
    def fake_run_process(args, cwd, **kwargs):
        if args[-1] == "broken-pattern":
            raise OSError("too many open files")
        return ProcessResult(argv=tuple(args), returncode=0, stdout="123 claude\n")

    monkeypatch.setattr(
        "master_runtime.core.digest_loop.run_process", fake_run_process
    )

    observations = _collect_processes(["broken-pattern", "ok-pattern"])

    assert observations[0].status == ProcessStatus.IDLE
    assert observations[0].error == "too many open files"
    assert observations[1].status == ProcessStatus.RUNNING
    assert observations[1].error is None


def test_cli_tick_returns_exit_4_for_unexplained_and_writes_digest(
    tmp_path: Path,
) -> None:
    baseline_path = tmp_path / "baseline.json"
    digest_dir = tmp_path / "digests"
    config_path = tmp_path / "config.json"
    baseline_path.write_text(
        json.dumps(
            {
                "repos": {
                    "app": {
                        "path": "/work/app",
                        "head": "old-head",
                        "dirty": False,
                    }
                }
            }
        ),
        encoding="utf-8",
    )
    config_path.write_text(
        json.dumps(
            {
                "repos": [],
                "ledger_path": str(tmp_path / "ledger.jsonl"),
                "job_log_globs": [],
                "monitor_pgrep_patterns": [],
                "baseline_path": str(baseline_path),
                "digest_dir": str(digest_dir),
            }
        ),
        encoding="utf-8",
    )
    snapshot = Snapshot(
        repos=(
            RepoObservation(name="app", path="/work/app", head="new-head", dirty=False),
        )
    )
    stdout = io.StringIO()

    code = cli_main(
        ["tick", "--config", str(config_path)],
        collect_fn=lambda config: snapshot,
        stdout=stdout,
        now=lambda: 1_000.0,
    )

    digest_path = digest_dir / "l1-digest-1000.md"
    assert code == 4
    assert "## Unexplained" in stdout.getvalue()
    assert digest_path.read_text(encoding="utf-8") == stdout.getvalue()
    assert json.loads(baseline_path.read_text(encoding="utf-8"))["repos"]["app"][
        "head"
    ] == "old-head"


def test_digest_section_order_is_stop_reading_friendly() -> None:
    snapshot = Snapshot(
        repos=(
            RepoObservation(name="app", path="/work/app", head="new-head", dirty=False),
        ),
        jobs=(JobObservation(name="worker.log", path="/logs/worker.log", status=JobStatus.RUNNING),),
    )
    baseline = {
        "repos": {
            "app": {"path": "/work/app", "head": "old-head", "dirty": False},
        }
    }

    report = build_digest_report(snapshot, baseline, generated_at=1_000.0)
    digest = render_digest(report)

    assert digest.index("## Unexplained") < digest.index("## Job Status")
    assert digest.index("## Job Status") < digest.index("## Repo Drift")
    assert digest.index("## Repo Drift") < digest.index("## Ledger Summary")
    assert digest.index("## Ledger Summary") < digest.index("## Next Observation Interval")


def test_pace_is_short_with_active_jobs_and_long_when_idle() -> None:
    active = Snapshot(
        jobs=(
            JobObservation(name="worker.log", path="/logs/worker.log", status=JobStatus.RUNNING),
        )
    )
    idle = Snapshot()

    assert suggest_next_interval_seconds(active) == 600
    assert suggest_next_interval_seconds(idle) == 1800


def test_job_log_triage_classifies_dormant_finished_and_stalled(tmp_path: Path) -> None:
    dormant = tmp_path / "dormant.log"
    finished = tmp_path / "finished.log"
    stalled = tmp_path / "stalled.log"
    dormant.write_text("still old\n", encoding="utf-8")
    finished.write_text("log tail with only a completion summary\n", encoding="utf-8")
    finished.with_suffix(".json").write_text(
        json.dumps({"status": "completed"}),
        encoding="utf-8",
    )
    stalled.write_text("working\n", encoding="utf-8")
    old = 1_000.0
    recent_idle = 11_500.0
    now = 12_000.0
    for path in (dormant, finished):
        path.touch()
    stalled.touch()

    assert _classify_job_log(
        dormant,
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("completed", "cancelled"),
        now=lambda: now,
        stat_mtime=lambda path: old,
    ).classification == "dormant"
    assert _classify_job_log(
        finished,
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("completed", "cancelled"),
        now=lambda: now,
        stat_mtime=lambda path: old,
    ).classification == "finished"
    assert _classify_job_log(
        stalled,
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("completed", "cancelled"),
        now=lambda: now,
        stat_mtime=lambda path: recent_idle,
    ).classification == "stalled"


def test_collect_jobs_excludes_dormant_and_finished_logs(tmp_path: Path) -> None:
    dormant = tmp_path / "dormant.output"
    finished = tmp_path / "finished.output"
    stalled = tmp_path / "stalled.output"
    dormant.write_text("old progress\n", encoding="utf-8")
    finished.write_text("completion summary\n", encoding="utf-8")
    finished.with_suffix(".json").write_text(
        json.dumps({"status": "failed"}),
        encoding="utf-8",
    )
    stalled.write_text("active but idle\n", encoding="utf-8")

    jobs = _collect_jobs(
        (str(tmp_path / "*.output"),),
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("completed", "cancelled"),
        now=lambda: 12_000.0,
        stat_mtime=lambda path: 11_500.0
        if path.name == "stalled.output"
        else 1_000.0,
    )

    assert jobs == [
        JobObservation(
            name="stalled.output",
            path=str(stalled),
            status=JobStatus.STALLED,
            idle_seconds=500.0,
            reason="IDLE_TIMEOUT",
        )
    ]


def test_job_log_sidecar_status_marks_finished_before_text_or_mtime(tmp_path: Path) -> None:
    log_path = tmp_path / "task-mrsjvxwx-jxyb81.log"
    sidecar_path = tmp_path / "task-mrsjvxwx-jxyb81.json"
    log_path.write_text("log tail with only a completion summary\n", encoding="utf-8")
    sidecar_path.write_text(
        json.dumps({"status": "completed", "phase": "done"}),
        encoding="utf-8",
    )

    decision = _classify_job_log(
        log_path,
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("completed", "cancelled"),
        now=lambda: 12_000.0,
        stat_mtime=lambda path: 11_500.0,
    )

    assert decision.classification == "finished"
    assert decision.reason == "SIDECAR_STATUS"


def test_job_log_marker_is_fallback_when_sidecar_is_unreadable(tmp_path: Path) -> None:
    log_path = tmp_path / "task-mrsjvxwx-jxyb81.log"
    sidecar_path = tmp_path / "task-mrsjvxwx-jxyb81.json"
    log_path.write_text("worker cleanup finished\n", encoding="utf-8")
    sidecar_path.write_text("{not-json", encoding="utf-8")

    decision = _classify_job_log(
        log_path,
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("finished",),
        now=lambda: 12_000.0,
        stat_mtime=lambda path: 11_500.0,
    )

    assert decision.classification == "finished"
    assert decision.reason == "FINISHED_MARKER"


def test_collect_jobs_uses_json_sidecar_and_falls_back_when_absent(
    tmp_path: Path,
) -> None:
    finished = tmp_path / "finished.log"
    stalled = tmp_path / "stalled.log"
    finished.write_text("completion summary\n", encoding="utf-8")
    stalled.write_text("active but idle\n", encoding="utf-8")
    finished.with_suffix(".json").write_text(
        json.dumps({"status": "cancelled"}),
        encoding="utf-8",
    )

    jobs = _collect_jobs(
        (str(tmp_path / "*.log"),),
        max_idle_seconds=360,
        active_window_seconds=3_600,
        finished_markers=("completed", "cancelled"),
        now=lambda: 12_000.0,
        stat_mtime=lambda path: 11_500.0,
    )

    assert jobs == [
        JobObservation(
            name="stalled.log",
            path=str(stalled),
            status=JobStatus.STALLED,
            idle_seconds=500.0,
            reason="IDLE_TIMEOUT",
        )
    ]


def test_config_requires_contract_fields(tmp_path: Path) -> None:
    config = DigestConfig.from_mapping(
        {
            "repos": [],
            "ledger_path": str(tmp_path / "ledger.jsonl"),
            "job_log_globs": [],
            "monitor_pgrep_patterns": [],
            "baseline_path": str(tmp_path / "baseline.json"),
            "digest_dir": str(tmp_path / "digests"),
        }
    )

    assert config.baseline_path == tmp_path / "baseline.json"
    assert config.digest_dir == tmp_path / "digests"
    assert config.active_window_seconds == 21_600
    assert "completed" in config.finished_markers


def test_interrupted_save_keeps_previous_baseline_and_leaves_no_temp(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    baseline_path = tmp_path / "baseline.json"
    save_baseline(baseline_path, {"repos": {"app": {"head": "old"}}})

    def fail_replace(src: object, dst: object) -> None:
        raise OSError("killed before replace")

    monkeypatch.setattr(os, "replace", fail_replace)

    with pytest.raises(OSError):
        save_baseline(baseline_path, {"repos": {"app": {"head": "new"}}})

    assert load_baseline(baseline_path) == {"repos": {"app": {"head": "old"}}}
    assert sorted(path.name for path in tmp_path.iterdir()) == ["baseline.json"]


def test_save_follows_symlink_and_keeps_mode(tmp_path: Path) -> None:
    target = tmp_path / "real.json"
    target.write_text("{}", encoding="utf-8")
    target.chmod(0o640)
    link = tmp_path / "baseline.json"
    link.symlink_to(target)

    save_baseline(link, {"a": 1})

    assert link.is_symlink()
    assert load_baseline(target) == {"a": 1}
    if os.name == "posix":
        assert target.stat().st_mode & 0o777 == 0o640


def test_quarantine_moves_symlink_target_and_keeps_link(tmp_path: Path) -> None:
    target = tmp_path / "real.json"
    target.write_text("{bad", encoding="utf-8")
    link = tmp_path / "baseline.json"
    link.symlink_to(target)

    baseline = digest_loop.load_baseline_or_quarantine(link, 1_000.0)
    save_baseline(link, {"a": 1})

    assert baseline == {}
    assert len(digest_loop.pending_quarantines(link)) == 1
    assert link.is_symlink()
    assert load_baseline(link) == {"a": 1}
    assert [p.read_text(encoding="utf-8") for p in tmp_path.glob("real.json.corrupt-*")] == ["{bad"]


def test_second_quarantine_in_same_second_keeps_both_files(tmp_path: Path) -> None:
    baseline_path = tmp_path / "baseline.json"
    for text in ("{bad one", "{bad two"):
        baseline_path.write_text(text, encoding="utf-8")
        digest_loop.load_baseline_or_quarantine(baseline_path, 1_000.0)

    kept = sorted(p.read_text(encoding="utf-8") for p in tmp_path.glob("*.corrupt-*"))
    assert kept == ["{bad one", "{bad two"]


def _write_tick_config(tmp_path: Path) -> Path:
    config_path = tmp_path / "config.json"
    config_path.write_text(
        json.dumps(
            {
                "repos": [],
                "ledger_path": str(tmp_path / "ledger.jsonl"),
                "job_log_globs": [],
                "monitor_pgrep_patterns": [],
                "baseline_path": str(tmp_path / "baseline.json"),
                "digest_dir": str(tmp_path / "digests"),
            }
        ),
        encoding="utf-8",
    )
    return config_path


def test_corrupt_baseline_is_moved_aside_and_tick_continues(tmp_path: Path) -> None:
    baseline_path = tmp_path / "baseline.json"
    baseline_path.write_text('{"repos": {"app"', encoding="utf-8")
    config_path = _write_tick_config(tmp_path)
    snapshot = Snapshot(
        repos=(RepoObservation(name="app", path="/work/app", head="h1", dirty=False),)
    )

    first_out = io.StringIO()
    first = cli_main(
        ["tick", "--config", str(config_path)],
        collect_fn=lambda config: snapshot,
        stdout=first_out,
        now=lambda: 1_000.0,
    )

    moved = tmp_path / "baseline.json.corrupt-19700101T001640Z"
    assert first == 0
    reported = moved.with_name(moved.name + ".reported")
    assert reported.read_text(encoding="utf-8") == '{"repos": {"app"'
    assert "## Baseline Alert" in first_out.getvalue()
    assert moved.name in first_out.getvalue()
    assert json.loads(baseline_path.read_text(encoding="utf-8"))["repos"]["app"][
        "head"
    ] == "h1"

    second_out = io.StringIO()
    second = cli_main(
        ["tick", "--config", str(config_path)],
        collect_fn=lambda config: snapshot,
        stdout=second_out,
        now=lambda: 2_000.0,
    )

    assert second == 0
    assert "Baseline Alert" not in second_out.getvalue()


def test_alert_survives_a_tick_that_fails_after_quarantine(tmp_path: Path) -> None:
    (tmp_path / "baseline.json").write_text("{bad", encoding="utf-8")
    config_path = _write_tick_config(tmp_path)
    snapshot = Snapshot()

    def failing_collect(config: DigestConfig) -> Snapshot:
        raise OSError("collector failed")

    failed = cli_main(
        ["tick", "--config", str(config_path)],
        collect_fn=failing_collect,
        stdout=io.StringIO(),
        stderr=io.StringIO(),
        now=lambda: 1_000.0,
    )
    outputs = []
    for moment in (2_000.0, 3_000.0):
        out = io.StringIO()
        code = cli_main(
            ["tick", "--config", str(config_path)],
            collect_fn=lambda config: snapshot,
            stdout=out,
            now=lambda moment=moment: moment,
        )
        outputs.append((code, out.getvalue()))

    assert failed == 2
    assert outputs[0][0] == 0
    assert outputs[0][1].count("moved to baseline.json.corrupt-") == 1
    assert "Baseline Alert" not in outputs[1][1]


def test_base_exception_mid_write_keeps_previous_baseline_and_no_temp(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    baseline_path = tmp_path / "baseline.json"
    save_baseline(baseline_path, {"v": "old"})

    def interrupt(*args: object, **kwargs: object) -> None:
        raise KeyboardInterrupt

    monkeypatch.setattr(os, "fsync", interrupt)

    with pytest.raises(KeyboardInterrupt):
        save_baseline(baseline_path, {"v": "new"})

    assert load_baseline(baseline_path) == {"v": "old"}
    assert sorted(path.name for path in tmp_path.iterdir()) == ["baseline.json"]


@pytest.mark.skipif(os.name != "posix", reason="file modes are posix only")
def test_new_baseline_follows_umask_when_none_exists(tmp_path: Path) -> None:
    previous = os.umask(0o022)
    try:
        save_baseline(tmp_path / "baseline.json", {"a": 1})
    finally:
        os.umask(previous)

    assert (tmp_path / "baseline.json").stat().st_mode & 0o777 == 0o644


def test_quarantine_does_not_reuse_the_name_of_a_reported_file(tmp_path: Path) -> None:
    baseline_path = tmp_path / "baseline.json"
    baseline_path.write_text("{bad one", encoding="utf-8")
    digest_loop.load_baseline_or_quarantine(baseline_path, 1_000.0)
    digest_loop.mark_quarantines_reported(digest_loop.pending_quarantines(baseline_path))

    baseline_path.write_text("{bad two", encoding="utf-8")
    digest_loop.load_baseline_or_quarantine(baseline_path, 1_000.0)
    digest_loop.mark_quarantines_reported(digest_loop.pending_quarantines(baseline_path))

    kept = sorted(p.read_text(encoding="utf-8") for p in tmp_path.glob("*.corrupt-*"))
    assert kept == ["{bad one", "{bad two"]


def test_pending_scan_matches_a_baseline_name_with_glob_characters(tmp_path: Path) -> None:
    baseline_path = tmp_path / "base[1].json"
    baseline_path.write_text("{bad", encoding="utf-8")

    digest_loop.load_baseline_or_quarantine(baseline_path, 1_000.0)

    assert len(digest_loop.pending_quarantines(baseline_path)) == 1


def test_marking_a_quarantine_reported_twice_is_idempotent(tmp_path: Path) -> None:
    baseline_path = tmp_path / "baseline.json"
    baseline_path.write_text("{bad", encoding="utf-8")
    digest_loop.load_baseline_or_quarantine(baseline_path, 1_000.0)
    pending = digest_loop.pending_quarantines(baseline_path)

    digest_loop.mark_quarantines_reported(pending)
    digest_loop.mark_quarantines_reported(pending)

    assert [p.name for p in tmp_path.glob("*.corrupt-*")] == [
        "baseline.json.corrupt-19700101T001640Z.reported"
    ]


def test_baseline_that_vanishes_after_the_exists_check_loads_as_missing(
    tmp_path: Path,
) -> None:
    baseline_path = tmp_path / "baseline.json"

    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(Path, "exists", lambda self: True)
        assert digest_loop.load_baseline(baseline_path) == {}


def test_overlapping_ticks_both_see_a_corrupt_baseline_without_error(tmp_path: Path) -> None:
    baseline_path = tmp_path / "baseline.json"
    baseline_path.write_text("{bad", encoding="utf-8")
    real_replace = os.replace

    def racing_replace(src, dst):
        # The other tick moves the file first, then this tick's move runs.
        real_replace(src, tmp_path / "taken-by-other-tick")
        return real_replace(src, dst)

    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(digest_loop.os, "replace", racing_replace)
        assert digest_loop.load_baseline_or_quarantine(baseline_path, 1_000.0) == {}
