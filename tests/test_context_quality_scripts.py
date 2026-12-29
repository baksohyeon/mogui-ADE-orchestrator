from __future__ import annotations

import datetime as dt
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

from windows_exec_surface import skip_windows_exec_surface

pytestmark = skip_windows_exec_surface


REPO_ROOT = Path(__file__).resolve().parents[1]
CONTEXT_LOG = REPO_ROOT / "master-ops" / "scripts" / "context-quality-log.sh"
COMPACTION_PROBE = REPO_ROOT / "master-ops" / "scripts" / "compaction-probe.sh"


def _run_log(*args: str, env: dict[str, str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["/bin/bash", str(CONTEXT_LOG), *args],
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
    )


def test_context_quality_log_summary_skips_non_object_lines(tmp_path: Path):
    ledger = tmp_path / "context-quality.jsonl"
    ts = dt.datetime.now(dt.timezone.utc).isoformat()
    ledger.write_text(
        "[]\n"
        + json.dumps(
            {
                "ts": ts,
                "session": "s-1",
                "event": "compact",
                "model": "m-1",
                "recall": {},
                "loss_notes": [],
                "proposed_succession": True,
            }
        )
        + "\n",
        encoding="utf-8",
    )
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = str(ledger)

    result = _run_log("--summary", env=env)
    assert result.returncode == 0, result.stderr
    assert "records: 1" in result.stdout
    assert "proposed_succession_true: 1" in result.stdout


def test_context_quality_log_summary_excludes_future_records(tmp_path: Path):
    ledger = tmp_path / "context-quality.jsonl"
    now = dt.datetime.now(dt.timezone.utc)
    present_ts = now.isoformat()
    future_ts = (now + dt.timedelta(days=1)).isoformat()
    ledger.write_text(
        json.dumps(
            {
                "ts": future_ts,
                "session": "future",
                "event": "compact",
                "model": "m-1",
                "recall": {"tracks": "future"},
                "loss_notes": [],
                "proposed_succession": False,
            }
        )
        + "\n"
        + json.dumps(
            {
                "ts": present_ts,
                "session": "present",
                "event": "compact",
                "model": "m-1",
                "recall": {"tracks": "present"},
                "loss_notes": [],
                "proposed_succession": False,
            }
        )
        + "\n",
        encoding="utf-8",
    )
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = str(ledger)

    result = _run_log("--summary", env=env)
    assert result.returncode == 0, result.stderr
    assert "records: 1" in result.stdout
    assert "present" in result.stdout
    assert "future" not in result.stdout


def test_context_quality_log_accepts_proposed_succession_field(tmp_path: Path):
    ledger = tmp_path / "context-quality.jsonl"
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = str(ledger)
    payload = json.dumps(
        {
            "ts": dt.datetime.now(dt.timezone.utc).isoformat(),
            "session": "s-1",
            "event": "compact",
            "model": "m-1",
            "recall": {},
            "loss_notes": [],
            "proposed_succession": False,
        }
    )

    result = _run_log(payload, env=env)
    assert result.returncode == 0, result.stderr
    assert "appended:" in result.stdout


def test_context_quality_log_accepts_recall_skipped_event(tmp_path: Path):
    ledger = tmp_path / "context-quality.jsonl"
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = str(ledger)
    payload = json.dumps(
        {
            "ts": dt.datetime.now(dt.timezone.utc).isoformat(),
            "session": "s-1",
            "event": "recall_skipped",
            "model": "<hook>",
            "recall": {},
            "loss_notes": ["compact recall record was not recorded before rehydration"],
            "proposed_succession": False,
        }
    )

    result = _run_log(payload, env=env)
    assert result.returncode == 0, result.stderr
    assert json.loads(ledger.read_text(encoding="utf-8"))["event"] == "recall_skipped"


def test_context_quality_log_rejects_legacy_proposed_respawn_field(tmp_path: Path):
    ledger = tmp_path / "context-quality.jsonl"
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = str(ledger)
    payload = json.dumps(
        {
            "ts": dt.datetime.now(dt.timezone.utc).isoformat(),
            "session": "s-1",
            "event": "compact",
            "model": "m-1",
            "recall": {},
            "loss_notes": [],
            "proposed_respawn": False,
        }
    )

    result = _run_log(payload, env=env)
    assert result.returncode == 2
    assert "missing fields: proposed_succession" in result.stderr


def test_compaction_probe_includes_card_recall_item(tmp_path: Path):
    if shutil.which("python3") is None:
        pytest.skip("python3 unavailable")
    env = os.environ.copy()
    env["CONTEXT_QUALITY_LOG"] = "/tmp/context-quality-test.jsonl"
    env["DISPATCH_GATE_LEDGER"] = "/tmp/dispatch-ledger-test.jsonl"
    env["MOGUI_STATE_DIR"] = str(tmp_path / "compact-state")
    result = subprocess.run(
        ["/bin/bash", str(COMPACTION_PROBE)],
        input='{"source":"compact","session_id":"session-card"}\n',
        capture_output=True,
        text=True,
        env=env,
    )
    assert result.returncode == 0
    output = json.loads(result.stdout)
    context = output["hookSpecificOutput"]["additionalContext"]
    assert '"cards":' in context
    assert "R5 Dispatch cards:" in context
    assert "Append the recall record with this runnable command:" in context
    assert "CONTEXT_QUALITY_LOG=" in context
    assert "context-quality-test.jsonl " in context
    assert "context-quality-log.sh" in context
    assert "Dispatch ledger path:\n/tmp/dispatch-ledger-test.jsonl" in context
