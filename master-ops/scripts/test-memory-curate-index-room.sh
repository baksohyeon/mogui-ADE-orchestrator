#!/usr/bin/env bash
# The memory index leaves room for new owner rules: it lists only active memories, and memory-curate caps a description
# at MAX_DESCRIPTION_BYTES (I9). MEMORY_CURATE overrides the script under test, so origin/main's copy can be run to see
# each row fail.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CURATE="${MEMORY_CURATE:-$ROOT/scripts/memory-curate}"
WORK="$(mktemp -d)" || { echo 'FAIL: could not create temporary workspace' >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

if python3 -I - "$CURATE" "$ROOT/scripts/fixtures/fake_bd.py" "$WORK" <<'PY'
import importlib.util
import json
import os
import subprocess
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

curate_path, fake_bd_path, work_root = map(Path, sys.argv[1:])
loader = SourceFileLoader("memory_curate_index_room", str(curate_path))
spec = importlib.util.spec_from_loader(loader.name, loader)
module = importlib.util.module_from_spec(spec)
sys.modules[loader.name] = module
spec.loader.exec_module(module)

failed = 0


def case(name, callback):
    global failed
    try:
        callback()
    except Exception as exc:
        failed += 1
        print(f"  FAIL: {name}: {exc!r}")
    else:
        print(f"  ok:   {name}")


def write_body(memory_dir: Path, name: str, description: str = "a hook", status: str = "active", superseded_by: str = ""):
    memory_dir.mkdir(parents=True, exist_ok=True)
    on = "2026-12-01" if status == "superseded" else ""
    (memory_dir / f"{name}.md").write_text(
        "---\n"
        f"name: {name}\n"
        f"description: {json.dumps(description, ensure_ascii=False)}\n"
        "type: reference\n"
        "tier: L1\n"
        f"status: {status}\n"
        f"superseded_by: {superseded_by}\n"
        f"superseded_on: {on}\n"
        "updated: 2026-12-01\n"
        "source: test\n"
        "---\n"
        "A stable test rule.\n",
        encoding="utf-8",
    )


def apply_cli(root: Path):
    state = root / "state.json"
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    env = os.environ.copy()
    env.update({"FAKE_BD_STATE": str(state), "BD_BIN": str(fake_bd_path)})
    return subprocess.run(
        [sys.executable, str(curate_path), "--apply", "--memory-dir", str(root / "memory")],
        cwd=root, env=env, text=True, encoding="utf-8", capture_output=True, check=False,
    )


def superseded_memory_is_absent_from_index():
    memory = work_root / "superseded" / "memory"
    write_body(memory, "keeper")
    write_body(memory, "retired", status="superseded", superseded_by="keeper")
    index = module.render_index(module.load_bodies(memory))
    assert "[keeper]" in index, index
    assert "retired" not in index, index
    assert "Superseded" not in index, index


def superseded_by_must_name_an_active_memory():
    root = work_root / "dangling"
    write_body(root / "memory", "retired", status="superseded", superseded_by="nobody")
    result = apply_cli(root)
    output = result.stdout + result.stderr
    assert result.returncode == 1 and "superseded_by does not name an active body" in output, output


def description_over_cap_fails_naming_the_file():
    cap = module.MAX_DESCRIPTION_BYTES
    root = work_root / "over"
    write_body(root / "memory", "wordy", description="가" * (cap // 3 + 1))
    result = apply_cli(root)
    output = result.stdout + result.stderr
    assert result.returncode == 1, output
    assert "I9" in output and "wordy.md" in output and str(cap) in output, output


def description_at_cap_passes():
    cap = module.MAX_DESCRIPTION_BYTES
    root = work_root / "at"
    write_body(root / "memory", "snug", description="가" * (cap // 3) + "a" * (cap % 3))
    result = apply_cli(root)
    assert result.returncode == 0, result.stdout + result.stderr


def migrated_korean_description_fits_the_cap_and_checks_clean():
    cap = module.MAX_DESCRIPTION_BYTES
    root = work_root / "migrated"
    memory = root / "memory"
    memory.mkdir(parents=True)
    path = memory / "korean.md"
    migrated = module._migrated_body(path, "korean", "본문\n", "host:korean.md", description="가" * 160)
    size = len(migrated.description.encode("utf-8"))
    assert 0 < size <= cap, f"migrated description has {size} bytes; cap is {cap}"
    assert set(migrated.description) == {"가"}, "the cut split a character"
    path.write_text(module.render_body(migrated), encoding="utf-8")
    result = apply_cli(root)
    assert result.returncode == 0 and "I9" not in result.stdout + result.stderr, result.stdout + result.stderr


case("superseded memory is absent from the index", superseded_memory_is_absent_from_index)
case("superseded_by naming no active memory still fails the check", superseded_by_must_name_an_active_memory)
case("description over the cap fails and names the file", description_over_cap_fails_naming_the_file)
case("description exactly at the cap passes", description_at_cap_passes)
case("migrated long Korean description fits the cap and checks clean", migrated_korean_description_fits_the_cap_and_checks_clean)

if failed:
    print(f"test-memory-curate-index-room: FAILED ({failed} case(s))")
    raise SystemExit(1)
print("test-memory-curate-index-room: OK")
PY
then
  exit 0
else
  exit 1
fi
