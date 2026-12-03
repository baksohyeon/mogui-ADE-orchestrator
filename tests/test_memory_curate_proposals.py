from __future__ import annotations

import json
from pathlib import Path

from test_memory_curate_check import FAKE_BD, body, import_module, run_curate


def read_state(tmp_path: Path) -> dict:
    return json.loads((tmp_path / "bd-state.json").read_text(encoding="utf-8"))


def state_with(
    tmp_path: Path,
    memories: dict[str, str],
    audit: dict | None = None,
    owned: list[str] | None = None,
) -> None:
    (tmp_path / "bd-state.json").write_text(
        json.dumps({
            "memories": memories,
            "kv": {"memory-curator.keys": json.dumps(owned)} if owned is not None else {},
            "audit": audit or {},
        }),
        encoding="utf-8",
    )


def test_report_uses_bd_rules_audit_candidates(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "alpha", text="Keep the first rule.")
    body(memory, "beta", text="Keep the second rule.")
    state_with(tmp_path, {}, {"merge_candidates": [{"left": "alpha", "right": "beta"}]})
    report = tmp_path / "report.md"
    result = run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "contradiction-alpha-beta" in report.read_text(encoding="utf-8")
    assert (memory / ".curate/proposals/contradiction-alpha-beta.patch").is_file()


def test_report_demote_proposals_when_over_budget(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    for index in range(16):
        name = f"item-{index:02d}"
        body(memory, name, tier="L0" if index % 2 else "L1")
    state_with(
        tmp_path,
        {f"item-{index:02d}": "[L0] value" for index in range(16)},
        owned=[f"item-{index:02d}" for index in range(16)],
    )
    report = tmp_path / "report.md"
    result = run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory))
    assert result.returncode == 0
    text = report.read_text(encoding="utf-8")
    assert "demote-item-15" in text
    assert "tier" in (memory / ".curate/proposals/demote-item-15.patch").read_text(encoding="utf-8")


def test_report_does_not_demote_unowned_memory_when_over_budget(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    for index in range(16):
        name = f"item-{index:02d}"
        body(memory, name, tier="L0" if index % 2 else "L1")
    state_with(
        tmp_path,
        {f"item-{index:02d}": "[L0] value" for index in range(16)},
        owned=[],
    )
    report = tmp_path / "report.md"
    result = run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert not list((memory / ".curate/proposals").glob("demote-*.patch"))


def test_retire_proposal_for_stale_state(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "stale", updated="2026-08-03", text="active-tracks remain here")
    path.write_text(path.read_text(encoding="utf-8").replace("type: reference", "type: project"), encoding="utf-8")
    state_with(tmp_path, {})
    report = tmp_path / "report.md"
    result = run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory))
    assert result.returncode == 0
    assert "retire-stale" in report.read_text(encoding="utf-8")


def test_apply_proposal_requires_answer(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    for index in range(15):
        name = f"item-{index:02d}"
        body(memory, name, tier="L0")
    body(memory, "one", tier="L0")
    state_with(
        tmp_path,
        {f"item-{index:02d}": "[L0] A short rule." for index in range(15)} | {"one": "[L0] A short rule."},
        owned=[*(f"item-{index:02d}" for index in range(15)), "one"],
    )
    report = tmp_path / "report.md"
    assert run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory)).returncode == 0
    assert (memory / ".curate/proposals/demote-one.patch").is_file()
    before = (memory / "one.md").read_bytes()
    result = run_curate(tmp_path, "--apply-proposal", "demote-one", "--memory-dir", str(memory), "--host-dir", str(tmp_path / "host"))
    assert result.returncode == 2
    assert (memory / "one.md").read_bytes() == before


def test_apply_proposal_records_answer_in_source(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "one", tier="L1", updated="2026-08-03", text="active-tracks remain here")
    path.write_text(path.read_text(encoding="utf-8").replace("type: reference", "type: project"), encoding="utf-8")
    state_with(tmp_path, {})
    report = tmp_path / "report.md"
    assert run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory)).returncode == 0
    result = run_curate(
        tmp_path,
        "--apply-proposal",
        "retire-one",
        "--answer",
        "Owner approved demotion",
        "--answered-on",
        "2026-11-30",
        "--memory-dir",
        str(memory),
        "--host-dir",
        str(tmp_path / "host"),
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "Owner answer (2026-11-30): Owner approved demotion" in (memory / "one.md").read_text(encoding="utf-8")
    assert read_state(tmp_path)["memories"].get("one") is None
    repeated = run_curate(
        tmp_path,
        "--apply-proposal",
        "retire-one",
        "--answer",
        "Owner approved demotion",
        "--answered-on",
        "2026-11-30",
        "--memory-dir",
        str(memory),
        "--host-dir",
        str(tmp_path / "host"),
    )
    assert repeated.returncode == 0, repeated.stdout + repeated.stderr
    assert (memory / "one.md").read_text(encoding="utf-8").count("Owner answer (2026-11-30): Owner approved demotion") == 1


def test_patch_outside_memory_dir_refused(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    state_with(tmp_path, {})
    proposals = memory / ".curate/proposals"
    proposals.mkdir(parents=True)
    (proposals / "bad.patch").write_text(
        json.dumps({"id": "bad", "path": "../outside.md", "updates": {"tier": "L2"}}), encoding="utf-8"
    )
    result = run_curate(
        tmp_path,
        "--apply-proposal",
        "bad",
        "--answer",
        "approved",
        "--answered-on",
        "2026-11-30",
        "--memory-dir",
        str(memory),
    )
    assert result.returncode != 0
    assert not (tmp_path / "outside.md").exists()


def test_non_object_patch_is_a_measurement_error(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "one")
    state_with(tmp_path, {})
    proposals = memory / ".curate/proposals"
    proposals.mkdir(parents=True)
    (proposals / "bad.patch").write_text("[]\n", encoding="utf-8")
    result = run_curate(
        tmp_path,
        "--apply-proposal",
        "bad",
        "--answer",
        "approved",
        "--answered-on",
        "2026-11-30",
        "--memory-dir",
        str(memory),
    )
    assert result.returncode == 2
    assert "JSON object" in result.stderr


def test_unicode_body_name_gets_safe_proposal_id(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "규칙 one", tier="L1", updated="2026-08-03", text="active-tracks remain here")
    path = memory / "규칙 one.md"
    path.write_text(path.read_text(encoding="utf-8").replace("type: reference", "type: project"), encoding="utf-8")
    state_with(tmp_path, {})
    report = tmp_path / "report.md"
    result = run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    patch_paths = list((memory / ".curate/proposals").glob("retire-*.patch"))
    assert len(patch_paths) == 1
    stem = patch_paths[0].stem
    assert stem.isascii() and all(char.isalnum() or char in "._-" for char in stem)


def test_apply_proposal_rejects_invalid_target_body(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    target = memory / "one.md"
    target.write_text("broken\n", encoding="utf-8")
    state_with(tmp_path, {})
    proposals = memory / ".curate/proposals"
    proposals.mkdir(parents=True)
    (proposals / "bad.patch").write_text(
        json.dumps({"id": "bad", "path": "one.md", "updates": {"tier": "L2"}}), encoding="utf-8"
    )
    result = run_curate(
        tmp_path,
        "--apply-proposal",
        "bad",
        "--answer",
        "approved",
        "--answered-on",
        "2026-11-30",
        "--memory-dir",
        str(memory),
        "--host-dir",
        str(tmp_path / "host"),
    )
    assert result.returncode == 1
    assert target.read_text(encoding="utf-8") == "broken\n"


def test_report_uses_configured_memory_cap(tmp_path: Path):
    memory = tmp_path / "memory"
    memory.mkdir()
    body(memory, "item-00", tier="L0")
    body(memory, "item-01", tier="L0")
    (tmp_path / "bd-state.json").write_text(
        json.dumps({
            "memories": {"item-00": "[L0] first", "item-01": "[L0] second"},
            "kv": {"memory-curator.keys": json.dumps(["item-00", "item-01"])},
            "audit": {},
            "config": {"prime.max-memories": "1", "prime.max-memory-chars": "12000"},
        }),
        encoding="utf-8",
    )
    report = tmp_path / "report.md"
    result = run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "demote-item-01" in report.read_text(encoding="utf-8")


def test_apply_proposal_reads_fresh_body_under_lock(tmp_path: Path, monkeypatch):
    memory = tmp_path / "memory"
    memory.mkdir()
    path = body(memory, "one", tier="L1", updated="2026-08-03", text="old owner text with active-tracks")
    path.write_text(path.read_text(encoding="utf-8").replace("type: reference", "type: project"), encoding="utf-8")
    state_with(tmp_path, {})
    report = tmp_path / "report.md"
    assert run_curate(tmp_path, "--report", str(report), "--memory-dir", str(memory)).returncode == 0
    stale_bodies = import_module().load_bodies(memory)
    path.write_text(path.read_text(encoding="utf-8").replace("old owner text with active-tracks", "fresh owner text with active-tracks"), encoding="utf-8")
    monkeypatch.setenv("FAKE_BD_STATE", str(tmp_path / "bd-state.json"))
    monkeypatch.setenv("BD_BIN", str(FAKE_BD))
    module = import_module()
    module.apply_proposal(
        "retire-one",
        "Owner approved",
        "2026-11-30",
        stale_bodies,
        module.BdClient(str(FAKE_BD)),
        memory,
        tmp_path / "host",
    )
    text = path.read_text(encoding="utf-8")
    assert "fresh owner text" in text
    assert "Owner answer (2026-11-30): Owner approved" in text
