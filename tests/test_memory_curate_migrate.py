from __future__ import annotations

import contextlib
import json
from pathlib import Path

from test_memory_curate_check import FAKE_BD, body, import_module, run_curate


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


def test_migrate_skips_reserved_host_name_and_applies_other_body(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "schema_version.md").write_text("Metadata body\n", encoding="utf-8")
    (host / "ok.md").write_text("Okay body\n", encoding="utf-8")
    set_state(tmp_path, {})
    memory = tmp_path / "memory"

    migrated = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))

    assert migrated.returncode == 0, migrated.stdout + migrated.stderr
    assert "migration skip: host:schema_version.md uses reserved Beads metadata name schema_version" in migrated.stdout
    assert not (memory / "schema_version.md").exists()
    assert (memory / "ok.md").is_file()
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert state["memories"]["ok"] == "[L1] Okay body (memory/ok.md)"

    checked = run_curate(tmp_path, "--check", "--memory-dir", str(memory))
    assert checked.returncode == 0, checked.stdout + checked.stderr


def test_migrate_rejects_reserved_fallback_name_before_writes(tmp_path: Path, monkeypatch):
    host = tmp_path / "host"
    host.mkdir()
    (host / "legacy.md").write_text("legacy body\n", encoding="utf-8")
    set_state(tmp_path, {})
    memory = tmp_path / "memory"
    module = import_module()
    monkeypatch.setenv("FAKE_BD_STATE", str(tmp_path / "bd-state.json"))
    monkeypatch.setenv("BD_BIN", str(FAKE_BD))
    monkeypatch.setattr(module, "_unique_name", lambda base, suffix, used: "schema_version")
    bd = module.BdClient(str(FAKE_BD))

    module.migrate(memory, host, bd, dry_run=False)

    assert not (memory / "schema_version.md").exists()
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert json.loads(state["kv"]["memory-curator.keys"]) == []


def test_migrate_imports_host_and_bd_only_items(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "host-rule.md").write_text("Host rule\n", encoding="utf-8")
    set_state(tmp_path, {"bd-only": "[L0] A Beads rule"})
    memory = tmp_path / "memory"
    result = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert (memory / "host-rule.md").is_file()
    assert (memory / "bd-only.md").is_file()
    assert "Host rule" in (memory / "host-rule.md").read_text(encoding="utf-8")
    assert "A Beads rule" in (memory / "bd-only.md").read_text(encoding="utf-8")
    assert "migrated_from: \"bd:bd-only\"" in (memory / "bd-only.md").read_text(encoding="utf-8")
    assert 'migrated_value: "[L0] A Beads rule"' in (memory / "bd-only.md").read_text(encoding="utf-8")
    assert "migrated_from: \"host:host-rule.md\"" in (memory / "host-rule.md").read_text(encoding="utf-8")
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert "bd-only" in json.loads(state["kv"]["memory-curator.keys"])


def test_migrate_skips_generated_host_views(tmp_path: Path):
    host = tmp_path / "host"
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    set_state(tmp_path, {})
    applied = run_curate(tmp_path, "--apply", "--memory-dir", str(memory), "--host-dir", str(host))
    assert applied.returncode == 0, applied.stdout + applied.stderr
    migrated = run_curate(
        tmp_path,
        "--migrate",
        "--from-host",
        str(host),
        "--memory-dir",
        str(memory),
        "--host-dir",
        str(host),
    )
    assert migrated.returncode == 0, migrated.stdout + migrated.stderr
    assert "migration plan: 0 bodies" in migrated.stdout
    assert not list(memory.glob("*-host*.md"))


def test_migrate_preserves_unowned_same_name_bd_value(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "same.md").write_text("Host version\n", encoding="utf-8")
    set_state(tmp_path, {"same": "[L1] Manual Beads version"})
    memory = tmp_path / "memory"
    result = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert state["memories"]["same"] == "[L1] Manual Beads version"
    assert "same" not in json.loads(state["kv"]["memory-curator.keys"])
    assert (memory / "same-bd.md").is_file()
    assert "unowned Beads key preserved" in result.stdout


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
    assert "Host version" in (memory / "same.md").read_text(encoding="utf-8")
    assert "Beads version" in (memory / "same-bd.md").read_text(encoding="utf-8")


def test_migrate_rerun_preserves_unowned_collision_through_apply(tmp_path: Path, monkeypatch):
    host = tmp_path / "host"
    host.mkdir()
    (host / "same.md").write_text("Host version\n", encoding="utf-8")
    set_state(tmp_path, {"same": "[L1] Manual Beads version"})
    memory = tmp_path / "memory"
    module = import_module()
    monkeypatch.setenv("FAKE_BD_STATE", str(tmp_path / "bd-state.json"))
    monkeypatch.setenv("BD_BIN", str(FAKE_BD))
    bd = module.BdClient(str(FAKE_BD))

    module.migrate(memory, host, bd, dry_run=False)
    module.migrate(memory, host, bd, dry_run=False)

    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert "same" not in json.loads(state["kv"]["memory-curator.keys"])
    applied = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert applied.returncode == 1, applied.stdout + applied.stderr
    assert "same-name unowned Beads memory preserved" in applied.stdout
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert state["memories"]["same"] == "[L1] Manual Beads version"


def test_migrate_preserves_hand_edited_bd_body_through_apply(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    memory = tmp_path / "memory"
    memory.mkdir()
    (memory / "recoverable.md").write_text(
        "---\n"
        "name: recoverable\n"
        "description: recovered body\n"
        "type: reference\n"
        "tier: L1\n"
        "status: active\n"
        "superseded_by: \n"
        "superseded_on: \n"
        "updated: 2026-11-30\n"
        "source: migrated\n"
        "migrated_from: \"bd:recoverable\"\n"
        "---\n"
        "Recovered body\n",
        encoding="utf-8",
    )
    set_state(tmp_path, {"recoverable": "[L1] Manual Beads value"})
    migrated = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert migrated.returncode == 0, migrated.stdout + migrated.stderr
    assert "migration preserve: body recoverable.md remains unclaimed" in migrated.stdout

    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert json.loads(state["kv"]["memory-curator.keys"]) == []
    assert state["memories"]["recoverable"] == "[L1] Manual Beads value"

    applied = run_curate(tmp_path, "--apply", "--memory-dir", str(memory))
    assert applied.returncode == 1, applied.stdout + applied.stderr
    assert "same-name unowned Beads memory preserved" in applied.stdout
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert json.loads(state["kv"]["memory-curator.keys"]) == []
    assert state["memories"]["recoverable"] == "[L1] Manual Beads value"


def test_migrate_reclaims_bd_body_when_value_matches_rendered_body(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    memory = tmp_path / "memory"
    memory.mkdir()
    (memory / "recoverable.md").write_text(
        "---\n"
        "name: recoverable\n"
        "description: recovered body\n"
        "type: reference\n"
        "tier: L1\n"
        "status: active\n"
        "superseded_by: \n"
        "superseded_on: \n"
        "updated: 2026-11-30\n"
        "source: migrated\n"
        "migrated_from: \"bd:recoverable\"\n"
        "---\n"
        "Recovered body\n",
        encoding="utf-8",
    )
    set_state(tmp_path, {"recoverable": "[L1] recovered body (memory/recoverable.md)"})

    migrated = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert migrated.returncode == 0, migrated.stdout + migrated.stderr

    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert json.loads(state["kv"]["memory-curator.keys"]) == ["recoverable"]
    assert state["memories"]["recoverable"] == "[L1] recovered body (memory/recoverable.md)"


def test_migrate_reclaims_interrupted_l1_body_from_migrated_value(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    set_state(tmp_path, {"recoverable": "[L1] recovered body"})
    memory = tmp_path / "memory"

    first = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert first.returncode == 0, first.stdout + first.stderr
    assert 'migrated_value: "[L1] recovered body"' in (memory / "recoverable.md").read_text(encoding="utf-8")
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    state["kv"]["memory-curator.keys"] = "[]"
    state["memories"]["recoverable"] = "[L1] recovered body"
    (tmp_path / "bd-state.json").write_text(json.dumps(state), encoding="utf-8")

    migrated = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert migrated.returncode == 0, migrated.stdout + migrated.stderr
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert json.loads(state["kv"]["memory-curator.keys"]) == ["recoverable"]
    assert state["memories"]["recoverable"] == "[L1] recovered body (memory/recoverable.md)"


def test_name_collision_loops_for_three_non_ascii_host_stems(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    for name, text in (("가", "first"), ("나", "second"), ("다", "third")):
        (host / f"{name}.md").write_text(text + "\n", encoding="utf-8")
    set_state(tmp_path, {})
    memory = tmp_path / "memory"
    result = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    names = sorted(path.name for path in memory.glob("*.md") if path.name != "MEMORY.md")
    assert names == ["migrated-memory-host-2.md", "migrated-memory-host.md", "migrated-memory.md"]
    assert {path.read_text(encoding="utf-8").splitlines()[-1] for path in memory.glob("*.md") if path.name != "MEMORY.md"} == {"first", "second", "third"}


def test_migrate_rerun_preserves_existing_body_and_ownership(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "one.md").write_text("Original\n", encoding="utf-8")
    set_state(tmp_path, {"bd-only": "[L1] Imported"})
    memory = tmp_path / "memory"
    first = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert first.returncode == 0
    original = (memory / "one.md").read_text(encoding="utf-8")
    (memory / "one.md").write_text(original.replace("Original", "Owner edit"), encoding="utf-8")
    second = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert second.returncode == 0, second.stdout + second.stderr
    assert "Owner edit" in (memory / "one.md").read_text(encoding="utf-8")
    assert not list(memory.glob("*-bd*.md"))
    state = json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))
    assert json.loads(state["kv"]["memory-curator.keys"]) == ["bd-only", "one"]


def test_partial_front_matter_migration_keeps_description_type_and_body(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "partial.md").write_text(
        "---\nname: partial\ndescription: Kept description\ntype: project\n---\nBody after front matter\n",
        encoding="utf-8",
    )
    set_state(tmp_path, {})
    memory = tmp_path / "memory"
    result = run_curate(tmp_path, "--migrate", "--from-host", str(host), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    text = (memory / "partial.md").read_text(encoding="utf-8")
    assert 'description: "Kept description"' in text
    assert 'type: "project"' in text
    assert text.endswith("Body after front matter\n")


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


def test_migration_merges_ownership_read_under_lock(tmp_path: Path):
    host = tmp_path / "host"
    host.mkdir()
    (host / "new.md").write_text("New host memory\n", encoding="utf-8")
    memory = tmp_path / "memory"
    module = import_module()

    class RacingBd:
        def __init__(self):
            self.reads = 0
            self.owned = "[]"

        def memories(self):
            return {}

        def kv_get(self, key):
            assert key == module.OWNERSHIP_KEY
            self.reads += 1
            return "[]" if self.reads == 1 else '["concurrent"]'

        def kv_set(self, key, value):
            assert key == module.OWNERSHIP_KEY
            self.owned = value

    bd = RacingBd()
    module.migrate(memory, host, bd, dry_run=False)

    assert bd.reads == 2
    assert json.loads(bd.owned) == ["concurrent"]


def test_migration_does_not_adopt_body_skipped_under_lock(tmp_path: Path, monkeypatch):
    host = tmp_path / "host"
    host.mkdir()
    (host / "one.md").write_text("Beads body\n", encoding="utf-8")
    memory = tmp_path / "memory"
    memory.mkdir()
    module = import_module()

    class RacingBd:
        def __init__(self):
            self.owned = "[]"

        def memories(self):
            return {"one": "[L1] Beads body"}

        def kv_get(self, key):
            assert key == module.OWNERSHIP_KEY
            return self.owned

        def kv_set(self, key, value):
            assert key == module.OWNERSHIP_KEY
            self.owned = value

    real_lock = module.curate_lock

    @contextlib.contextmanager
    def racing_lock(memory_dir):
        (memory_dir / "one.md").write_text(
            "---\nname: one\ndescription: existing\ntype: reference\ntier: L1\nstatus: active\n"
            "superseded_by: \nsuperseded_on: \nupdated: 2026-11-30\nsource: owner\n---\nExisting\n",
            encoding="utf-8",
        )
        with real_lock(memory_dir):
            yield

    monkeypatch.setattr(module, "curate_lock", racing_lock)
    bd = RacingBd()
    module.migrate(memory, host, bd, dry_run=False)
    assert json.loads(bd.owned) == []
    assert "Existing" in (memory / "one.md").read_text(encoding="utf-8")
