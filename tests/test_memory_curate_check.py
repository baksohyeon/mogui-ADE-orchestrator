from __future__ import annotations

import importlib.util
from importlib.machinery import SourceFileLoader
import json
import os
import stat
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "master-ops/scripts/memory-curate"
FAKE_BD = ROOT / "master-ops/scripts/fixtures/fake_bd.py"
CURATE_COMMAND = [sys.executable, str(SCRIPT)]


def run_curate(
    tmp_path: Path,
    *args: str,
    bd_bin: Path | None = None,
    extra_env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    state = tmp_path / "bd-state.json"
    if not state.exists():
        state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    env["FAKE_BD_STATE"] = str(state)
    env["BD_BIN"] = str(bd_bin or FAKE_BD)
    if extra_env:
        env.update(extra_env)
    if env.get("MEMORY_CURATE_TESTING") == "1":
        marker = tmp_path / "memory-curate-test.marker"
        marker.write_text("pytest memory-curate test\n", encoding="utf-8")
        env["MEMORY_CURATE_TEST_MARKER"] = str(marker)
    return subprocess.run(
        [*CURATE_COMMAND, *args],
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )


def body(
    memory_dir: Path,
    name: str,
    *,
    tier: str = "L1",
    status: str = "active",
    updated: str = "2026-11-30",
    text: str = "A short rule.",
    source: str = "owner quote, 2026-11-30",
    stem: str | None = None,
) -> Path:
    path = memory_dir / f"{stem or name}.md"
    path.write_text(
        "---\n"
        f"name: {name}\n"
        f"description: {name} description\n"
        "type: reference\n"
        f"tier: {tier}\n"
        f"status: {status}\n"
        "superseded_by: \n"
        "superseded_on: \n"
        f"updated: {updated}\n"
        f"source: {source}\n"
        "---\n"
        f"{text}\n",
        encoding="utf-8",
    )
    return path


def import_module():
    loader = SourceFileLoader("memory_curate", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def test_i1_name_must_equal_stem(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "actual-name", stem="wrong-stem")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I1" in result.stdout and "wrong-stem.md" in result.stdout


def test_i1_bad_front_matter_is_reported(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    (memory / "broken.md").write_text("not front matter\n", encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I1" in result.stdout and "broken.md" in result.stdout


def test_i3_index_line_with_paragraph_is_reported(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    (memory / "MEMORY.md").write_text("# Memory index\n\n- [one](one.md): first\ncontinued paragraph\n", encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I3" in result.stdout


def test_i4_many_bd_entries_are_checked_from_plain_hook_output(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    state = tmp_path / "bd-state.json"
    state.write_text(json.dumps({"memories": {f"item-{i:02d}": "x" for i in range(16)}, "kv": {}, "audit": {}}), encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I4" not in result.stdout
    assert "I6" in result.stdout


def test_i4_index_line_limit_is_reported(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    (memory / "MEMORY.md").write_text("\n".join(["# Memory index", *(["# filler"] * 200)]) + "\n", encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I4" in result.stdout and "lines" in result.stdout


def test_i5_stale_project_state_is_info(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "old-state", updated="2026-08-03", text="active-tracks and in-flight state")
    path.write_text(path.read_text(encoding="utf-8").replace("type: reference", "type: project"), encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "INFO" in result.stdout and "I5" in result.stdout


def test_i6_orphan_bd_key_owned_by_curator(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    state = tmp_path / "bd-state.json"
    state.write_text(json.dumps({"memories": {"orphan": "x"}, "kv": {"memory-curator.keys": '["orphan"]'}, "audit": {}}), encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I6" in result.stdout and "orphan" in result.stdout


def test_i6_unowned_orphan_bd_key_is_reported(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    (tmp_path / "bd-state.json").write_text(
        json.dumps({"memories": {"orphan": "manual value"}, "kv": {}, "audit": {}}),
        encoding="utf-8",
    )
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I6" in result.stdout and "unowned Beads memory has no Git body" in result.stdout


def test_i7_masked_time_is_info(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "masked-time", text="The event was at 13:3x KST.")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "INFO" in result.stdout and "I7" in result.stdout


def test_i7_exact_time_is_not_masked(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "exact-time", text="The event was at 13:30 KST.")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I7" not in result.stdout


def test_info_only_findings_have_a_zero_exit_code():
    module = import_module()
    info = [module.Violation("I4", "bd prime", "host output is over the measured limit", "INFO")]
    blocking = [module.Violation("I4", "MEMORY.md", "index is too large")]
    assert module._violation_exit_code(info) == 0
    assert module._violation_exit_code(blocking) == 1
    assert module._summary_line(info) == "Summary: 1 informational finding(s)"
    assert module._summary_line([*blocking, *info]) == "Summary: 1 violation(s)"


def test_word_elided_in_memory_is_not_a_budget_marker(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", text="The old report was elided in the archive.")
    (memory / "MEMORY.md").write_text(
        "# Memory index\n\n## Active\n\n- [one](one.md): one description\n",
        encoding="utf-8",
    )
    (tmp_path / "bd-state.json").write_text(
        json.dumps({
            "memories": {"one": "[L1] one description (memory/one.md)"},
            "kv": {"memory-curator.keys": '["one"]'},
            "audit": {},
        }),
        encoding="utf-8",
    )
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "I4" not in result.stdout


def test_i8_delegates_to_memory_link_check(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", text="See [[oen]].")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I8" in result.stdout and "oen" in result.stdout


def test_active_l1_body_requires_a_beads_pointer(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L1")
    (memory / "MEMORY.md").write_text("# Memory index\n\n## Active\n\n- [one](one.md): one description\n", encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert "I2" in result.stdout and "required Beads value is missing" in result.stdout


def test_missing_dir_exits_2(tmp_path: Path):
    result = run_curate(tmp_path, "--check", "--memory-dir", str(tmp_path / "missing"))
    assert result.returncode == 2
    assert "could not measure" in result.stderr.lower()


def test_bd_absent_exits_2(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory), bd_bin=tmp_path / "no-such-bd")
    assert result.returncode == 2
    assert "bd" in result.stderr.lower()


def test_bd_ownership_store_error_exits_before_apply(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L0")
    result = run_curate(
        tmp_path,
        "--apply",
        "--memory-dir",
        str(memory),
        "--host-dir",
        str(tmp_path / "host"),
        extra_env={"FAKE_BD_KV_ERROR": "1"},
    )
    assert result.returncode == 2
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert state["memories"] == {}
    assert state["kv"] == {}


def test_real_bd_unset_messages_are_pinned(tmp_path: Path, monkeypatch):
    state = tmp_path / "bd-state.json"
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    env = os.environ.copy()
    env["FAKE_BD_STATE"] = str(state)
    missing_kv = subprocess.run(
        [sys.executable, str(FAKE_BD), "kv", "get", "memory-curator.keys"],
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    assert missing_kv.returncode == 1
    assert missing_kv.stderr.strip() == "memory-curator.keys (not set)"
    missing_config = subprocess.run(
        [sys.executable, str(FAKE_BD), "config", "get", "prime.max-memories"],
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    assert missing_config.returncode == 0
    assert missing_config.stdout.strip() == "prime.max-memories (not set in config.yaml)"
    monkeypatch.setenv("FAKE_BD_STATE", str(state))
    module = import_module()
    bd = module.BdClient(str(FAKE_BD))
    assert bd.kv_get("memory-curator.keys") is None
    assert bd.config_int("prime.max-memories", 15) == 15


def test_atomic_write_oserror_is_exit_2(tmp_path: Path, monkeypatch, capsys):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    module = import_module()
    monkeypatch.setenv("FAKE_BD_STATE", str(tmp_path / "bd-state.json"))
    monkeypatch.setenv("BD_BIN", str(FAKE_BD))

    def fail_replace(source, target):
        raise OSError("disk full")

    monkeypatch.setattr(module.os, "replace", fail_replace)
    result = module.main(["--apply", "--memory-dir", str(memory)])
    captured = capsys.readouterr()
    assert result == 2
    assert "could not write" in captured.err
    assert "disk full" in captured.err
    assert "\n" not in captured.err.rstrip("\n")


def test_render_body_preserves_unknown_front_matter_order(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "one")
    original = path.read_text(encoding="utf-8")
    original = original.replace("name: one\n", "name: one\nowner: primary\n").replace(
        "source: owner quote, 2026-11-30\n", "source: owner quote, 2026-11-30\nretention: seven\n"
    )
    path.write_text(original, encoding="utf-8")
    module = import_module()
    rendered = module.render_body(module._read_body(path))
    assert "owner: \"primary\"" in rendered
    assert "retention: \"seven\"" in rendered
    assert rendered.index("owner:") < rendered.index("retention:")


def test_clean_fixture_exits_0(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    (memory / "MEMORY.md").write_text(
        "# Memory index\n\n## Active\n\n- [one](one.md): one description\n",
        encoding="utf-8",
    )
    (tmp_path / "bd-state.json").write_text(
        json.dumps({"memories": {"one": "[L1] one description (memory/one.md)"}, "kv": {"memory-curator.keys": '["one"]'}, "audit": {}}),
        encoding="utf-8",
    )
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert result.returncode == 0
    assert "clean" in result.stdout.lower()


def test_malformed_runtime_config_exits_2(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    config = tmp_path / "config.json"
    config.write_text("[]", encoding="utf-8")
    result = run_curate(tmp_path, "--check", "--memory-dir", str(memory), "--config", str(config))
    assert result.returncode == 2
    assert "runtime config" in result.stderr.lower()


def test_closed_standard_stream_does_not_abort_import(tmp_path: Path):
    script = tmp_path / "closed-stream.py"
    script.write_text(
        "import runpy, sys\n"
        "sys.stdout.close()\n"
        f"runpy.run_path({str(SCRIPT)!r}, run_name='memory_curate')\n",
        encoding="utf-8",
    )
    result = subprocess.run([sys.executable, str(script)], cwd=ROOT, capture_output=True, text=True, check=False)
    assert result.returncode == 0, result.stderr
