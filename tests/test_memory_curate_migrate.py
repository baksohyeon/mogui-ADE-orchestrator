from __future__ import annotations

import json
from pathlib import Path

from test_memory_curate_check import run_curate


def set_state(tmp_path: Path, memories: dict[str, str]) -> None:
    (tmp_path / "bd-state.json").write_text(
        json.dumps({"memories": memories, "kv": {}, "audit": {}}), encoding="utf-8"
    )


def test_dry_run_writes_nothing(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "old.md").write_text("old host memory\n", encoding="utf-8")
    set_state(tmp_path, {"bd-only": "[L1] bd memory"})
    memory = tmp_path / "memory"
    result = run_curate(
        tmp_path,
        "--migrate",
        "--from-host",
        str(host),
        "--memory-dir",
        str(memory),
        "--dry-run",
    )
    assert result.returncode == 0
    assert "would create memory/old.md" in result.stdout
    assert not memory.exists()
    assert (host / "old.md").read_text(encoding="utf-8") == "old host memory\n"
    assert "memory-curator.keys" not in json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))["kv"]


def test_migrate_imports_host_and_bd_only_items(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "host-rule.md").write_text("<!-- memory-curate: generated -->\n\nHost rule\n", encoding="utf-8")
    set_state(tmp_path, {"bd-only": "[L0] A Beads rule"})
    memory = tmp_path / "memory"
    result = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert (memory / "host-rule.md").is_file()
    assert (memory / "bd-only.md").is_file()
    assert "migrated_from: \"host:host-rule.md\"" in (memory / "host-rule.md").read_text(encoding="utf-8")
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert "bd-only" in json.loads(state["kv"]["memory-curator.keys"])


def test_name_collision_host_vs_bd_keeps_both_with_suffix_and_reports(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "same.md").write_text("Host version\n", encoding="utf-8")
    set_state(tmp_path, {"same": "[L1] Beads version"})
    memory = tmp_path / "memory"
    result = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert result.returncode == 0
    assert "collision" in result.stdout
    assert (memory / "same.md").is_file()
    assert (memory / "same-bd.md").is_file()


def test_migrate_then_check_has_no_i1_i6_violations(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "host-rule.md").write_text("Host rule\n", encoding="utf-8")
    set_state(tmp_path, {"bd-only": "[L0] A Beads rule"})
    memory = tmp_path / "memory"
    migrated = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert migrated.returncode == 0
    checked = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert "I1" not in checked.stdout
    assert "I6" not in checked.stdout
