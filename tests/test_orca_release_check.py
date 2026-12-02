from __future__ import annotations

import contextlib
import io
import importlib.util
import json
import os
import subprocess
import sys
from importlib.machinery import SourceFileLoader
from multiprocessing import Process
from pathlib import Path

import pytest
from windows_exec_surface import skip_windows_exec_surface


REPO_ROOT = Path(__file__).resolve().parents[1]
RELEASE_CHECK = REPO_ROOT / "master-ops" / "scripts" / "orca-release-check"
FAKE_ORCA = REPO_ROOT / "tests" / "fixtures" / "fake_orca.py"

pytestmark = skip_windows_exec_surface


def _module():
    loader = SourceFileLoader("orca_release_check", str(RELEASE_CHECK))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _baseline(app_version: str = "1.4.258") -> dict:
    return {
        "appVersion": app_version,
        "minimumAppVersion": "1.4.258",
        "schemaVersion": 1,
        "commandCount": 2,
        "watchedCommands": ["orchestration send", "terminal list"],
        "commandDigests": {},
        "verifiedAt": "2026-11-14T00:00:00Z",
        "smoke": {
            "orchestration send": {"verdict": "ok", "fields": []},
            "terminal list": {
                "verdict": "ok",
                "fields": ["terminals", "terminals[].handle"],
            },
        },
    }


def _calls(*, fields: list[str] | None = None) -> list[dict]:
    return [
        {"command": "orchestration send", "flags": ["--type"], "sites": ["dispatch:1"]},
        {
            "command": "terminal list",
            "flags": ["--json"],
            "fields": fields or ["terminals", "terminals[].handle"],
            "sites": ["dispatch:2"],
        },
    ]


def _fixture(tmp_path: Path, data: dict, *, name: str = "fixture.json") -> tuple[Path, Path]:
    fixture_path = tmp_path / name
    fixture_path.write_text(json.dumps(data), encoding="utf-8")
    scripts = tmp_path / "scripts"
    scripts.mkdir(exist_ok=True)
    (scripts / "dispatch.sh").write_text(
        "orca orchestration send --type status\n"
        "orca terminal list --json\n",
        encoding="utf-8",
    )
    bin_path = tmp_path / "orca"
    bin_path.symlink_to(FAKE_ORCA)
    bin_path.chmod(0o755)
    return bin_path, fixture_path


def _base_fixture(version: str = "1.4.282") -> dict:
    return {
        "version": version,
        "context": {
            "schemaVersion": 1,
            "commandCount": 2,
            "commands": [
                {"command": "orchestration send", "flags": ["type"]},
                {"command": "terminal list", "flags": ["json"]},
            ],
        },
        "help": {
            "orchestration send": "Usage: send --type",
            "terminal list": "Usage: list --json",
        },
        "json": {"terminal list": {"terminals": []}},
    }


def test_same_version_is_r0(tmp_path: Path) -> None:
    data = _base_fixture("1.4.258")
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(str(binary), _baseline(), _calls())
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R0"
    assert result["exit_code"] == 0


def test_changed_help_flag_removed_is_r3(tmp_path: Path) -> None:
    data = _base_fixture()
    data["help"]["orchestration send"] = "Usage: send"
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(str(binary), _baseline(), _calls())
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R3"
    assert result["commands"]["orchestration send"] == "broken"
    assert result["exit_code"] == 1


def test_broken_new_command_is_r3(tmp_path: Path) -> None:
    data = _base_fixture()
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(
            str(binary),
            _baseline(),
            [*_calls(), {"command": "orchestration reply", "flags": [], "sites": ["dispatch:3"]}],
        )
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R3"
    assert result["commands"]["orchestration reply"] == "broken"


def test_report_names_watched_command_that_is_no_longer_called(tmp_path: Path) -> None:
    data = _base_fixture()
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(
            str(binary),
            _baseline(),
            [{"command": "orchestration send", "flags": ["--type"]}],
        )
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["commands"] == {"orchestration send": "ok", "terminal list": "ok"}
    assert result["report_commands"]["terminal list"] == "ok"


def test_json_field_lost_with_same_help_is_r3(tmp_path: Path) -> None:
    data = _base_fixture()
    data["json"]["terminal list"] = {"items": []}
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(str(binary), _baseline(), _calls())
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R3"
    assert result["commands"]["terminal list"] == "broken"


def test_json_list_item_field_lost_with_same_help_is_r3(tmp_path: Path) -> None:
    data = _base_fixture()
    data["json"]["terminal list"] = {"terminals": [{"name": "worker"}]}
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(str(binary), _baseline(), _calls())
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R3"
    assert result["commands"]["terminal list"] == "broken"
    assert "terminals[].handle" in result["smoke"]["terminal list"]["reason"]


@pytest.mark.parametrize(
    ("command", "identifier"),
    [
        ("orchestration dispatch-show", "--task"),
        ("orchestration worker-show", "--dispatch"),
        ("terminal show", "--terminal"),
    ],
)
def test_identifier_bound_show_is_unmeasured_unconditionally(
    tmp_path: Path, command: str, identifier: str
) -> None:
    data = _base_fixture()
    data["context"]["commands"].append(
        {"command": command, "flags": [identifier.removeprefix("--"), "json"]}
    )
    data["context"]["commandCount"] = 3
    data["help"][command] = f"Usage: {command.split()[-1]} {identifier} --json"
    data["json"][command] = {
        "ok": True,
        "result": {"status": "dispatched"},
    }
    binary, fixture = _fixture(tmp_path, data)
    baseline = _baseline()
    baseline["watchedCommands"].append(command)
    baseline["smoke"][command] = {"verdict": "ok", "fields": ["status"]}
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(
            str(binary),
            baseline,
            [
                {
                    "command": command,
                    "flags": [identifier, "--json"],
                    "sites": ["dispatch:3"],
                }
            ],
        )
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    # Each command is listed in READ_ONLY_IDENTIFIER_FLAGS, so its smoke
    # stays unmeasured before the JSON read for every argument set.
    assert result["state"] == "R5"
    assert result["exit_code"] == 2
    assert result["commands"][command] == "unmeasured"
    assert result["smoke"][command]["verdict"] == "unmeasured"
    assert result["smoke"][command]["reason"] == (
        f"read-only smoke requires {identifier}; no safe fixture identifier is configured"
    )
    assert result["smoke"][command]["fields"] == ["status"]


def test_smoke_reads_unwrapped_status_field_for_peek_command(tmp_path: Path) -> None:
    data = _base_fixture()
    data["context"]["commands"].append(
        {"command": "orchestration status", "flags": ["peek", "json"]}
    )
    data["context"]["commandCount"] = 3
    data["help"]["orchestration status"] = "Usage: status --peek --json"
    data["json"]["orchestration status --peek"] = {
        "ok": True,
        "result": {"status": "dispatched"},
    }
    binary, fixture = _fixture(tmp_path, data)
    baseline = _baseline()
    baseline["watchedCommands"].append("orchestration status")
    baseline["smoke"]["orchestration status"] = {"verdict": "ok", "fields": ["status"]}
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(
            str(binary),
            baseline,
            [
                {
                    "command": "orchestration status",
                    "flags": ["--peek", "--json"],
                    "fields": ["status"],
                    "sites": ["dispatch:3"],
                }
            ],
        )
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R2"
    assert result["commands"]["orchestration status"] == "ok"
    assert result["smoke"]["orchestration status"]["verdict"] == "ok"
    assert result["smoke"]["orchestration status"]["fields"] == ["status"]


def test_unreachable_orca_is_r5(tmp_path: Path) -> None:
    data = _base_fixture()
    data["unreachable"] = True
    binary, fixture = _fixture(tmp_path, data)
    os.environ["FAKE_ORCA_FIXTURE"] = str(fixture)
    try:
        result = _module().run_check(str(binary), _baseline(), _calls())
    finally:
        os.environ.pop("FAKE_ORCA_FIXTURE", None)

    assert result["state"] == "R5"
    assert result["exit_code"] == 2
    assert "ok" not in result["commands"].values()


def _run_cli(
    tmp_path: Path,
    binary: Path,
    fixture: Path,
    baseline: Path,
    state: Path,
    *extra: str,
    skip_docs: bool = True,
):
    env = dict(os.environ, ORCA_BIN=str(binary), FAKE_ORCA_FIXTURE=str(fixture))
    argv = [
        "--check",
        "--root",
        str(tmp_path),
        "--baseline",
        str(baseline),
        "--state",
        str(state),
        *extra,
    ]
    if skip_docs:
        env["ORCA_RELEASE_SKIP_DOCS"] = "1"
        return subprocess.run(
            [sys.executable, str(RELEASE_CHECK), *argv],
            cwd=REPO_ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    module = _module()
    original = dict(os.environ)
    os.environ.update(env)
    os.environ.pop("ORCA_RELEASE_SKIP_DOCS", None)
    stdout = io.StringIO()
    stderr = io.StringIO()
    try:
        module._fetch_doc = lambda _url: "<html><body>Version notes.</body></html>"
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            returncode = module.main(argv)
    finally:
        os.environ.clear()
        os.environ.update(original)
    return subprocess.CompletedProcess(
        [sys.executable, str(RELEASE_CHECK), *argv],
        returncode,
        stdout=stdout.getvalue(),
        stderr=stderr.getvalue(),
    )


def test_refresh_baseline_refused_unless_r2(tmp_path: Path) -> None:
    data = _base_fixture()
    data["help"]["orchestration send"] = "Usage: send"
    binary, fixture = _fixture(tmp_path, data)
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(_baseline(), indent=2) + "\n", encoding="utf-8")
    original = baseline.read_bytes()
    state = tmp_path / "state.json"

    failed = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline")
    assert failed.returncode == 2, failed.stdout + failed.stderr
    assert "R5" in failed.stdout
    assert baseline.read_bytes() == original

    data["help"]["orchestration send"] = "Usage: send --type"
    fixture.write_text(json.dumps(data), encoding="utf-8")
    skipped = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline")
    assert skipped.returncode == 2, skipped.stdout + skipped.stderr
    assert "documentation scan skipped" in skipped.stdout
    assert baseline.read_bytes() == original

    passed = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline", skip_docs=False)
    assert passed.returncode == 0, passed.stdout + passed.stderr
    refreshed = json.loads(baseline.read_text(encoding="utf-8"))
    assert refreshed["appVersion"] == "1.4.282"
    assert refreshed["verifiedAt"]
    assert refreshed["smoke"]


def test_missing_baseline_refresh_returns_structured_r5(tmp_path: Path) -> None:
    binary, fixture = _fixture(tmp_path, _base_fixture())
    baseline = tmp_path / "missing-baseline.json"
    state = tmp_path / "state.json"

    result = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline")

    assert result.returncode == 2, result.stdout + result.stderr
    assert "Orca release: R5" in result.stdout
    assert "UnboundLocalError" not in result.stderr
    assert json.loads(state.read_text(encoding="utf-8"))["state"] == "R5"


def test_refresh_refused_while_changed_command_unmeasured(tmp_path: Path) -> None:
    module = _module()
    baseline = _baseline()
    target = tmp_path / "baseline.json"
    target.write_text(json.dumps(baseline), encoding="utf-8")
    original = target.read_bytes()
    result = {
        "state": "R2",
        "version": "1.4.282",
        "changed_commands": ["orchestration reply"],
        "commands": {"orchestration reply": "unmeasured"},
        "surface": {},
        "smoke": {},
    }

    with pytest.raises(module.BaselineRefreshRefused, match="orchestration reply"):
        module._refresh_baseline(target, baseline, result)
    assert target.read_bytes() == original


def test_incomplete_surface_is_r5_and_refuses_refresh(tmp_path: Path) -> None:
    data = _base_fixture()
    data["context"] = {}
    binary, fixture = _fixture(tmp_path, data)
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(_baseline(), indent=2) + "\n", encoding="utf-8")
    original = baseline.read_bytes()
    state = tmp_path / "state.json"

    result = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline")

    assert result.returncode == 2, result.stdout + result.stderr
    assert baseline.read_bytes() == original
    assert "R5" in result.stdout


def test_malformed_surface_flags_are_r5_and_refuse_refresh(tmp_path: Path) -> None:
    data = _base_fixture()
    data["context"]["commands"][0]["flags"] = "type"
    binary, fixture = _fixture(tmp_path, data)
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(_baseline(), indent=2) + "\n", encoding="utf-8")
    original = baseline.read_bytes()
    state = tmp_path / "state.json"

    result = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline")

    assert result.returncode == 2, result.stdout + result.stderr
    assert baseline.read_bytes() == original


def test_malformed_baseline_is_r5_and_does_not_continue(tmp_path: Path) -> None:
    data = _base_fixture()
    binary, fixture = _fixture(tmp_path, data)
    baseline = tmp_path / "baseline.json"
    baseline.write_text("[]\n", encoding="utf-8")
    state = tmp_path / "state.json"

    result = _run_cli(tmp_path, binary, fixture, baseline, state)

    assert result.returncode == 2, result.stdout + result.stderr
    assert "R5" in result.stdout
    assert "baseline must be a JSON object" in result.stdout


def test_duplicate_surface_commands_are_r5_and_refuse_refresh(tmp_path: Path) -> None:
    data = _base_fixture()
    data["context"]["commands"].append(dict(data["context"]["commands"][0]))
    data["context"]["commandCount"] = 3
    binary, fixture = _fixture(tmp_path, data)
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(_baseline(), indent=2) + "\n", encoding="utf-8")
    original = baseline.read_bytes()
    state = tmp_path / "state.json"

    result = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline")

    assert result.returncode == 2, result.stdout + result.stderr
    assert baseline.read_bytes() == original


def test_below_minimum_version_is_r3_and_refuses_refresh(tmp_path: Path) -> None:
    data = _base_fixture("1.4.257")
    binary, fixture = _fixture(tmp_path, data)
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(_baseline(), indent=2) + "\n", encoding="utf-8")
    original = baseline.read_bytes()
    state = tmp_path / "state.json"

    result = _run_cli(tmp_path, binary, fixture, baseline, state, "--refresh-baseline", skip_docs=False)

    assert result.returncode == 1, result.stdout + result.stderr
    assert baseline.read_bytes() == original
    assert json.loads(state.read_text(encoding="utf-8"))["state"] == "R3"


def test_docs_r5_forces_r5_when_surface_is_r2() -> None:
    module = _module()
    result = {
        "state": "R2",
        "exit_code": 0,
        "commands": {"terminal list": "ok"},
        "report_commands": {"terminal list": "ok"},
    }

    applied = module._apply_docs(result, {"state": "R5", "notices": [], "reasons": ["offline"]})

    assert applied["state"] == "R5"
    assert applied["exit_code"] == 2
    assert applied["commands"]["terminal list"] == "ok"


def test_docs_r5_preserves_called_notice_and_marks_command_broken() -> None:
    module = _module()
    result = {
        "state": "R2",
        "exit_code": 0,
        "commands": {"terminal list": "ok"},
        "report_commands": {"terminal list": "ok"},
        "reasons": [],
    }
    docs = {
        "state": "R5",
        "reasons": ["offline"],
        "notices": [{"called": True, "commands": ["terminal list"]}],
    }

    applied = module._apply_docs(result, docs)

    assert applied["state"] == "R5"
    assert applied["exit_code"] == 2
    assert applied["commands"]["terminal list"] == "broken"
    assert applied["report_commands"]["terminal list"] == "broken"


def test_docs_scan_matches_elliptical_hyphenated_code_command() -> None:
    module = _module()
    document = "<p>The <code>run-stop</code> command has no effects.</p>"

    result = module.scan_docs(lambda _url: document, [{"command": "orchestration run-stop"}])

    assert result["notices"]
    assert result["notices"][0]["commands"] == ["orchestration run-stop"]
    assert result["notices"][0]["called"] is True


def _concurrent_check(binary: str, fixture: str, baseline: str, state: str) -> None:
    env = dict(os.environ, ORCA_BIN=binary, FAKE_ORCA_FIXTURE=fixture)
    env["ORCA_RELEASE_SKIP_DOCS"] = "1"
    subprocess.run(
        [sys.executable, str(RELEASE_CHECK), "--check", "--root", str(Path(fixture).parent), "--baseline", baseline, "--state", state],
        cwd=REPO_ROOT,
        env=env,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )


def test_concurrent_checks_one_state(tmp_path: Path) -> None:
    binary, fixture = _fixture(tmp_path, _base_fixture())
    baseline = tmp_path / "baseline.json"
    baseline.write_text(json.dumps(_baseline()), encoding="utf-8")
    state = tmp_path / "state.json"
    processes = [
        Process(target=_concurrent_check, args=(str(binary), str(fixture), str(baseline), str(state)))
        for _ in range(2)
    ]
    for process in processes:
        process.start()
    for process in processes:
        process.join(timeout=10)
        if process.is_alive():
            process.terminate()
            process.join(timeout=5)
        assert process.exitcode == 0
    payload = json.loads(state.read_text(encoding="utf-8"))
    assert isinstance(payload, dict)
    assert payload["state"] in {"R0", "R2", "R3", "R5"}
