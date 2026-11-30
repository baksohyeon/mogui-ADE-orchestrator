from __future__ import annotations

import json
import os
import subprocess
import time
from pathlib import Path

from test_memory_curate_check import FAKE_BD, ROOT, body, run_curate


def read_state(tmp_path: Path) -> dict:
    return json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))


def test_apply_regenerates_index_and_bd_values(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "live", tier="L0", text="한국어 규칙")
    body(memory, "pointer", tier="L1", text="pointer body")
    body(memory, "cold", tier="L2", text="on demand")
    host = tmp_path / "host"
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(host))
    assert result.returncode == 0, result.stdout + result.stderr
    state = read_state(tmp_path)
    assert state["memories"]["live"] == "[L0] 한국어 규칙"
    assert state["memories"]["pointer"].startswith("[L1] pointer description")
    assert "cold" not in state["memories"]
    assert "[live](live.md)" in (memory / "MEMORY.md").read_text(encoding="utf-8")
    assert "한국어 규칙" in (host / "live.md").read_text(encoding="utf-8")
    assert "cold" not in state["kv"]["memory-curator.keys"]


def test_apply_twice_second_run_changes_nothing(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L0")
    host = tmp_path / "host"
    first = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(host))
    assert first.returncode == 0
    before = {path.relative_to(tmp_path): path.read_bytes() for path in tmp_path.rglob("*") if path.is_file()}
    state_before = read_state(tmp_path)
    second = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(host))
    assert second.returncode == 0
    after = {path.relative_to(tmp_path): path.read_bytes() for path in tmp_path.rglob("*") if path.is_file()}
    assert before == after
    assert state_before == read_state(tmp_path)
    assert "0 view change" in second.stdout


def test_concurrent_apply_one_proceeds(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    state = tmp_path / "bd-state.json"
    env = os.environ.copy()
    env.update({"FAKE_BD_STATE": str(state), "BD_BIN": str(FAKE_BD), "MEMORY_CURATE_HOLD": "0.8"})
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    command = [str(ROOT / "master-ops/scripts/memory-curate"), "--apply", "--memory-dir", str(memory)]
    first = subprocess.Popen(command, cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    time.sleep(0.15)
    second = subprocess.run(command, cwd=ROOT, env=env, text=True, capture_output=True, check=False)
    first_out, first_err = first.communicate(timeout=5)
    assert first.returncode == 0, first_out + first_err
    assert second.returncode == 2
    assert "lock" in second.stderr.lower()
    assert (memory / "MEMORY.md").is_file()


def test_interrupt_between_bd_and_index_converges(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L0")
    env = os.environ.copy()
    env["MEMORY_CURATE_FAIL_AFTER_BD"] = "1"
    state = tmp_path / "bd-state.json"
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    env.update({"FAKE_BD_STATE": str(state), "BD_BIN": str(FAKE_BD)})
    interrupted = subprocess.run(
        [str(ROOT / "master-ops/scripts/memory-curate"), "--apply", "--memory-dir", str(memory)],
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    assert interrupted.returncode == 1
    assert not (memory / "MEMORY.md").exists()
    env.pop("MEMORY_CURATE_FAIL_AFTER_BD")
    recovered = subprocess.run(
        [str(ROOT / "master-ops/scripts/memory-curate"), "--apply", "--memory-dir", str(memory)],
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    assert recovered.returncode == 0, recovered.stdout + recovered.stderr
    assert (memory / "MEMORY.md").is_file()


def test_unmarked_host_file_survives_and_is_reported(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    host = tmp_path / "host"
    host.mkdir()
    original = "owner content\n"
    (host / "one.md").write_text(original, encoding="utf-8")
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(host))
    assert result.returncode == 1
    assert (host / "one.md").read_text(encoding="utf-8") == original
    assert "unmarked host file" in result.stdout


def test_unowned_bd_key_with_same_name_not_overwritten(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L0", text="Git rule")
    (tmp_path / "bd-state.json").write_text(
        json.dumps({"memories": {"one": "manual value"}, "kv": {}, "audit": {}}), encoding="utf-8"
    )
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert result.returncode == 1
    assert read_state(tmp_path)["memories"]["one"] == "manual value"
    assert "unowned" in result.stdout


def test_korean_body_round_trips_byte_identical(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "korean", tier="L0", text="판단은 소유자가 승인한다.\n근거를 보존한다.")
    host = tmp_path / "host"
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(host))
    assert result.returncode == 0
    assert "판단은 소유자가 승인한다." in (host / "korean.md").read_text(encoding="utf-8")
    assert read_state(tmp_path)["memories"]["korean"] == "[L0] 판단은 소유자가 승인한다.\n근거를 보존한다."


def test_superseded_item_has_no_bd_value(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "current", tier="L1")
    old = body(memory, "old", tier="L0", status="superseded")
    old.write_text(old.read_text(encoding="utf-8").replace("superseded_by: \n", "superseded_by: current\n"), encoding="utf-8")
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "old" not in read_state(tmp_path)["memories"]
    assert "old" in (tmp_path / "memory/MEMORY.md").read_text(encoding="utf-8")
