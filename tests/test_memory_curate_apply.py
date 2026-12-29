from __future__ import annotations

import contextlib
import json
import os
import subprocess
import threading
import time
from pathlib import Path

from test_memory_curate_check import CURATE_COMMAND, FAKE_BD, ROOT, body, import_module, run_curate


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


def test_l1_pointer_flattens_multiline_description(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "pointer", tier="L1")
    path.write_text(path.read_text(encoding="utf-8").replace("description: pointer description\n", "description: |\n  first line\n  second line\n"), encoding="utf-8")
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host"))
    assert result.returncode == 0, result.stdout + result.stderr
    assert read_state(tmp_path)["memories"]["pointer"] == "[L1] first line second line (memory/pointer.md)"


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


def test_apply_dry_run_is_rejected_without_writes(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L0")
    result = run_curate(tmp_path, "--apply", "--dry-run", "--memory-dir", str(memory))
    assert result.returncode == 2
    assert "only supported with --migrate" in result.stderr
    assert not (memory / "MEMORY.md").exists()
    assert read_state(tmp_path)["memories"] == {}


def test_apply_reads_fresh_bodies_under_lock(tmp_path: Path, monkeypatch):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "one", tier="L0", text="old body")
    module = import_module()
    monkeypatch.setenv("FAKE_BD_STATE", str(tmp_path / "bd-state.json"))
    stale_bodies = module.load_bodies(memory)
    entered = threading.Event()
    release = threading.Event()

    @contextlib.contextmanager
    def synchronized_lock(_memory_dir):
        entered.set()
        assert release.wait(timeout=5)
        yield

    monkeypatch.setattr(module, "curate_lock", synchronized_lock)

    def edit_after_lock_entry():
        if entered.wait(timeout=5):
            path.write_text(path.read_text(encoding="utf-8").replace("old body", "fresh body"), encoding="utf-8")
            release.set()

    writer = threading.Thread(target=edit_after_lock_entry)
    writer.start()
    module.apply(stale_bodies, module.BdClient(str(FAKE_BD)), None, memory)
    writer.join(timeout=5)
    assert read_state(tmp_path)["memories"]["one"] == "[L0] fresh body"


def test_concurrent_apply_one_proceeds(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    state = tmp_path / "bd-state.json"
    env = os.environ.copy()
    ready = tmp_path / "curation-ready"
    marker = tmp_path / "memory-curate-test.marker"
    marker.write_text("pytest memory-curate test\n", encoding="utf-8")
    env.update({
        "FAKE_BD_STATE": str(state),
        "BD_BIN": str(FAKE_BD),
        "MEMORY_CURATE_TESTING": "1",
        "MEMORY_CURATE_TEST_MARKER": str(marker),
        "MEMORY_CURATE_HOLD": "0.8",
        "MEMORY_CURATE_READY_FILE": str(ready),
    })
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    command = [*CURATE_COMMAND, "--apply", "--memory-dir", str(memory)]
    if os.name == "nt":
        env.pop("MEMORY_CURATE_READY_FILE")
    else:
        command.extend(["--host-dir", str(tmp_path / "host")])
    first = subprocess.Popen(command, cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if os.name == "nt":
        time.sleep(0.15)
    else:
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and not ready.exists():
            time.sleep(0.02)
        assert ready.exists(), "first curator did not report lock acquisition"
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
    marker = tmp_path / "memory-curate-test.marker"
    marker.write_text("pytest memory-curate test\n", encoding="utf-8")
    env.update({"MEMORY_CURATE_TESTING": "1", "MEMORY_CURATE_FAIL_AFTER_BD": "1"})
    env["MEMORY_CURATE_TEST_MARKER"] = str(marker)
    state = tmp_path / "bd-state.json"
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    env.update({"FAKE_BD_STATE": str(state), "BD_BIN": str(FAKE_BD)})
    interrupted = subprocess.run(
        [*CURATE_COMMAND, "--apply", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host")],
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
        [*CURATE_COMMAND, "--apply", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host")],
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    assert recovered.returncode == 0, recovered.stdout + recovered.stderr
    assert (memory / "MEMORY.md").is_file()


def test_interrupted_after_ownership_claim_converges(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one", tier="L0", text="first")
    env = {"MEMORY_CURATE_TESTING": "1", "MEMORY_CURATE_FAIL_AFTER_CLAIM": "1"}
    interrupted = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), extra_env=env)
    assert interrupted.returncode == 1
    state = read_state(tmp_path)
    assert json.loads(state["kv"]["memory-curator.keys"]) == ["one"]
    assert state["memories"] == {"one": "[L0] first"}
    recovered = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host"))
    assert recovered.returncode == 0, recovered.stdout + recovered.stderr
    assert read_state(tmp_path)["memories"]["one"] == "[L0] first"


def test_claim_after_write_preserves_intervening_owner_value(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "foo", tier="L1", text="A stable test rule.")

    interrupted = run_curate(
        tmp_path,
        "--apply",
        "--memory-dir",
        str(memory),
        extra_env={
            "MEMORY_CURATE_TESTING": "1",
            "MEMORY_CURATE_FAIL_BEFORE_CLAIM": "1",
        },
    )
    assert interrupted.returncode == 1, interrupted.stdout + interrupted.stderr
    after_write = read_state(tmp_path)
    assert after_write["memories"]["foo"] == "[L1] foo description (memory/foo.md)"
    assert "memory-curator.keys" not in after_write["kv"]

    after_write["memories"]["foo"] = "OWNER VALUE"
    (tmp_path / "bd-state.json").write_text(json.dumps(after_write), encoding="utf-8")
    recovered = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert recovered.returncode == 1, recovered.stdout + recovered.stderr
    final = read_state(tmp_path)
    assert final["memories"]["foo"] == "OWNER VALUE"
    assert json.loads(final["kv"].get("memory-curator.keys", "[]")) == []

    (tmp_path / "bd-state.json").write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    uninterrupted = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert uninterrupted.returncode == 0, uninterrupted.stdout + uninterrupted.stderr
    stable_state = read_state(tmp_path)
    assert stable_state["memories"]["foo"] == "[L1] foo description (memory/foo.md)"
    assert json.loads(stable_state["kv"]["memory-curator.keys"]) == ["foo"]
    repeated = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert repeated.returncode == 0, repeated.stdout + repeated.stderr
    assert read_state(tmp_path) == stable_state


def test_fault_injection_requires_explicit_test_mode(tmp_path: Path):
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
        extra_env={"MEMORY_CURATE_TESTING": "0", "MEMORY_CURATE_FAIL_AFTER_BD": "1"},
    )
    assert result.returncode == 0, result.stdout + result.stderr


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
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host"))
    assert result.returncode == 1
    assert read_state(tmp_path)["memories"]["one"] == "manual value"
    assert "unowned" in result.stdout


def test_apply_rejects_reserved_metadata_body_without_writing(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "schema_version", tier="L0", text="owner metadata")
    set_state = {
        "memories": {"schema_version": "metadata value"},
        "kv": {},
        "audit": {},
    }
    (tmp_path / "bd-state.json").write_text(json.dumps(set_state), encoding="utf-8")

    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))

    assert result.returncode == 1
    assert "schema_version" in result.stdout + result.stderr
    assert "reserved Beads metadata key" in result.stdout + result.stderr
    assert read_state(tmp_path)["memories"]["schema_version"] == "metadata value"
    assert "memory-curator.keys" not in read_state(tmp_path)["kv"]
    assert not (memory / "MEMORY.md").exists()


def test_apply_escapes_invalid_body_path_and_parse_error(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    (memory / "broken.md").write_text("---\nbad\x1b[31mline\n---\n", encoding="utf-8")

    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    output = result.stdout + result.stderr

    assert result.returncode == 1
    assert "\\x1b[31mline" in output
    assert "\x1b[31mline" not in output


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
    old.write_text(
        old.read_text(encoding="utf-8").replace("superseded_by: \n", "superseded_by: current\n").replace("superseded_on: \n", "superseded_on: 2026-11-30\n"),
        encoding="utf-8",
    )
    result = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host"))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "old" not in read_state(tmp_path)["memories"]
    index = (tmp_path / "memory/MEMORY.md").read_text(encoding="utf-8")
    assert "[current]" in index
    assert "[old]" not in index
