from __future__ import annotations

import importlib.util
import json
import os
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path
from urllib.error import URLError

import pytest


REPO_ROOT = Path(__file__).resolve().parents[1]
RELEASE_CHECK = REPO_ROOT / "master-ops" / "scripts" / "orca-release-check"
DOCS = REPO_ROOT / "tests" / "fixtures" / "orca_docs"


def _module():
    loader = SourceFileLoader("orca_release_check_docs", str(RELEASE_CHECK))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _fetch(url: str) -> str:
    return (DOCS / ("changelog.html" if "changelog" in url else "orchestration.html")).read_text(
        encoding="utf-8"
    )


def _calls(command: str) -> list[dict]:
    return [{"command": command, "flags": [], "sites": ["dispatch:1"]}]


def _baseline() -> dict:
    return {
        "appVersion": "1.4.258",
        "minimumAppVersion": "1.4.258",
        "commandCount": 0,
        "watchedCommands": [],
        "commandDigests": {},
        "smoke": {},
    }


def _fake_orca(tmp_path: Path, *, unreachable: bool = False, name: str = "orca") -> tuple[list[str], Path]:
    fixture = tmp_path / f"{name}.json"
    fixture.write_text(
        json.dumps(
            {
                "version": "1.4.282",
                "unreachable": unreachable,
                "context": {"schemaVersion": 1, "commandCount": 0, "commands": []},
                "help": {"orchestration send": "Usage: send"},
            }
        ),
        encoding="utf-8",
    )
    return [sys.executable, str(REPO_ROOT / "tests" / "fixtures" / "fake_orca.py")], fixture


def test_retirement_of_called_command_is_flagged(tmp_path: Path) -> None:
    module = _module()
    docs = module.scan_docs(_fetch, _calls("orchestration run"))

    assert docs["state"] == "ok"
    notice = next(item for item in docs["notices"] if "orchestration run" in item["commands"])
    assert notice["called"] is True


def test_retirement_of_uncalled_command_is_reported_not_breaking() -> None:
    docs = _module().scan_docs(
        lambda _url: "<p><code>orca orchestration run</code> performs <b>no effects</b>.</p>",
        _calls("orchestration send"),
    )

    notice = next(item for item in docs["notices"] if "orchestration run" in item["commands"])
    assert notice["called"] is False
    assert not any(item["called"] for item in docs["notices"])


def test_linking_verb_before_retirement_notice_is_flagged() -> None:
    docs = _module().scan_docs(
        lambda _url: "<p><code>orca terminal create</code> has been deprecated.</p>",
        _calls("terminal create"),
    )

    notice = next(item for item in docs["notices"] if "terminal create" in item["commands"])
    assert notice["called"] is True


def test_verb_first_wrapped_retirement_notice_is_flagged() -> None:
    docs = _module().scan_docs(
        lambda _url: "<p>Retired: <code>orca terminal create</code></p>",
        _calls("terminal create"),
    )

    notice = next(item for item in docs["notices"] if "terminal create" in item["commands"])
    assert notice["called"] is True


def test_historical_retirement_notice_does_not_block_but_new_notice_does() -> None:
    module = _module()
    baseline = _baseline()
    baseline["appVersion"] = "1.4.282"
    baseline["verifiedAt"] = "2026-11-14T00:00:00Z"

    historical = module.scan_docs(
        lambda _url: "<p>Version 1.4.280: <code>orca terminal list</code> was retired.</p>",
        _calls("terminal list"),
        baseline,
    )
    historical_notice = next(item for item in historical["notices"] if item["commands"])
    assert historical_notice["new"] is False
    assert historical_notice["called"] is False

    current = module.scan_docs(
        lambda _url: "<p>Version 1.4.283: <code>orca terminal list</code> was retired.</p>",
        _calls("terminal list"),
        baseline,
    )
    current_notice = next(item for item in current["notices"] if item["commands"])
    assert current_notice["new"] is True
    assert current_notice["called"] is True


def test_same_day_retirement_notice_is_new() -> None:
    module = _module()
    baseline = _baseline()
    baseline["appVersion"] = "1.4.282"
    baseline["verifiedAt"] = "2026-11-14T09:00:00Z"

    docs = module.scan_docs(
        lambda _url: "<p>2026-11-14: <code>orca terminal list</code> was retired.</p>",
        _calls("terminal list"),
        baseline,
    )

    notice = next(item for item in docs["notices"] if item["commands"])
    assert notice["new"] is True
    assert notice["called"] is True


def test_refresh_baseline_records_document_notice_keys(tmp_path: Path) -> None:
    module = _module()
    target = tmp_path / "baseline.json"
    baseline = _baseline()
    result = {
        "state": "R2",
        "version": "1.4.283",
        "changed_commands": [],
        "commands": {},
        "surface": {"schemaVersion": 1, "commandCount": 0, "commandDigests": {}},
        "smoke": {},
        "docs": {
            "notices": [
                {
                    "url": "https://orca.dev/changelog",
                    "sentence": "A historical notice.",
                    "key": "notice-key",
                    "called": True,
                }
            ]
        },
    }

    module._refresh_baseline(target, baseline, result)

    refreshed = json.loads(target.read_text(encoding="utf-8"))
    assert refreshed["acknowledgedNotices"] == ["notice-key"]


def test_refresh_baseline_does_not_acknowledge_uncalled_notice(tmp_path: Path) -> None:
    module = _module()
    target = tmp_path / "baseline.json"
    baseline = _baseline()
    result = {
        "state": "R2",
        "version": "1.4.283",
        "changed_commands": [],
        "commands": {},
        "surface": {"schemaVersion": 1, "commandCount": 0, "commandDigests": {}},
        "smoke": {},
        "docs": {
            "notices": [
                {
                    "url": "https://orca.dev/changelog",
                    "sentence": "A historical notice.",
                    "key": "notice-key",
                    "called": False,
                }
            ]
        },
    }

    module._refresh_baseline(target, baseline, result)

    refreshed = json.loads(target.read_text(encoding="utf-8"))
    assert refreshed["acknowledgedNotices"] == []


def test_malformed_notice_metadata_fails_closed() -> None:
    module = _module()
    baseline = _baseline()
    baseline["acknowledgedNotices"] = [42]
    with pytest.raises(module.MeasurementError, match="acknowledgedNotices"):
        module.scan_docs(lambda _url: "<p>Version 1.4.283: <code>orca terminal list</code> was retired.</p>", _calls("terminal list"), baseline)

    baseline["acknowledgedNotices"] = []
    baseline["verifiedAt"] = "2026-11-30T99:99:99Z"
    with pytest.raises(module.MeasurementError, match="verifiedAt"):
        module.scan_docs(lambda _url: "<p>2026-11-30: <code>orca terminal list</code> was retired.</p>", _calls("terminal list"), baseline)


def test_called_retirement_marks_report_command_broken() -> None:
    module = _module()
    result = {
        "state": "R2",
        "exit_code": 0,
        "commands": {"orchestration run": "ok"},
        "report_commands": {"orchestration run": "ok"},
        "reasons": [],
    }
    docs = {
        "state": "ok",
        "reasons": [],
        "notices": [{"called": True, "commands": ["orchestration run"]}],
    }

    result = module._apply_docs(result, docs)

    assert result["state"] == "R3"
    assert result["commands"]["orchestration run"] == "broken"
    assert result["report_commands"]["orchestration run"] == "broken"


def test_incoming_r5_preserves_exit_two_with_called_notice() -> None:
    module = _module()
    result = {
        "state": "R5",
        "exit_code": 2,
        "commands": {"terminal list": "ok"},
        "report_commands": {"terminal list": "ok"},
        "reasons": ["surface unavailable"],
    }
    docs = {
        "state": "ok",
        "reasons": [],
        "notices": [{"called": True, "commands": ["terminal list"]}],
    }

    applied = module._apply_docs(result, docs)

    assert applied["state"] == "R5"
    assert applied["exit_code"] == 2
    assert applied["commands"]["terminal list"] == "broken"
    assert applied["report_commands"]["terminal list"] == "broken"
    assert "docs notice names called command(s): terminal list" in applied["reasons"]


def test_surface_drift_runbook_requires_candidate_version_change() -> None:
    runbook = (REPO_ROOT / "master-ops" / "docs" / "runbooks" / "orca-surface-drift.md").read_text(
        encoding="utf-8"
    )

    assert "candidate Orca build whose `appVersion` differs from the stored baseline" in runbook
    assert "equal-version run returns R0" in runbook
    assert "records no smoke entries or baseline change" in runbook


def test_network_failure_marks_overall_result_r5(tmp_path: Path) -> None:
    module = _module()

    def fail(_url: str) -> str:
        raise URLError("offline")

    docs = module.scan_docs(fail, _calls("orchestration send"))
    assert docs["state"] == "R5"

    binary, fixture = _fake_orca(tmp_path)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = module.run_check(binary, _baseline(), _calls("orchestration send"), docs=docs)
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)
    assert result["state"] == "R5"
    assert result["exit_code"] == 2
    assert result["docs"]["state"] == "R5"
    assert result["smoke"]["orchestration send"]["verdict"] == "ok"

    binary, fixture = _fake_orca(tmp_path, unreachable=True, name="orca-unreachable")
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = module.run_check(binary, _baseline(), _calls("orchestration send"), docs=docs)
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)
    assert result["state"] == "R5"
    assert result["exit_code"] == 2
