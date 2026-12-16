#!/usr/bin/env bash
# Lock-handling rows for scripts/memory-curate. MEMORY_CURATE overrides the script under test, so a copy with the fix
# undone can be run to see a row fail.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CURATE="${MEMORY_CURATE:-$ROOT/scripts/memory-curate}"
WORK="$(mktemp -d)" || { echo 'FAIL: could not create temporary workspace' >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

if python3 - "$CURATE" "$ROOT/scripts/fixtures/fake_bd.py" "$WORK" <<'PY'
import contextlib
import fcntl
import importlib.util
import json
import os
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

curate_path, fake_bd_path, work_root = map(Path, sys.argv[1:])
loader = SourceFileLoader("memory_curate_lock", str(curate_path))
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
        print(f"  FAIL: {name}: {exc}")
    else:
        print(f"  ok:   {name}")


def write_body(memory_dir: Path, name: str = "rule"):
    memory_dir.mkdir(parents=True, exist_ok=True)
    (memory_dir / f"{name}.md").write_text(
        f"---\nname: {name}\ndescription: {name}\ntype: reference\ntier: L1\nstatus: active\n"
        "superseded_by: \nsuperseded_on: \nupdated: 2026-12-01\nsource: test\n---\nA stable test rule.\n",
        encoding="utf-8",
    )


def pid_is_truncated_before_unlock():
    # Another process may take the lock the instant it is released and write its pid. Releasing first and truncating
    # afterwards wipes that pid, so the file must already be empty at the moment of LOCK_UN.
    memory = work_root / "unlock-order" / "memory"
    memory.mkdir(parents=True)
    lock_file = memory / ".curate" / "lock"
    sizes = []
    real_flock = fcntl.flock

    def spy(fd, op):
        if op == fcntl.LOCK_UN:
            sizes.append(lock_file.stat().st_size)
        return real_flock(fd, op)

    fcntl.flock = spy
    try:
        with module.curate_lock(memory):
            assert lock_file.read_text(encoding="utf-8") == str(os.getpid()), "holder pid is not recorded"
    finally:
        fcntl.flock = real_flock
    assert sizes == [0], f"lock file held {sizes} bytes at LOCK_UN, want [0]"


def apply_proposal_holds_one_lock():
    # apply_proposal writes the body and then regenerates the views. Releasing the lock in between lets another
    # curator in, leaving the body changed and the views stale, so the whole pair runs under one acquisition.
    root = work_root / "proposal"
    memory = root / "memory"
    state = root / "state.json"
    write_body(memory)
    (memory / ".curate" / "proposals").mkdir(parents=True)
    (memory / ".curate" / "proposals" / "p1.patch").write_text(
        json.dumps({"id": "p1", "path": "rule.md", "updates": {"description": "changed"}}), encoding="utf-8"
    )
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    os.environ.update({"FAKE_BD_STATE": str(state), "BD_BIN": str(fake_bd_path)})
    acquisitions = []
    real_lock = module.curate_lock

    @contextlib.contextmanager
    def counting(memory_dir):
        acquisitions.append(1)
        with real_lock(memory_dir):
            yield

    module.curate_lock = counting
    try:
        bd = module.BdClient()
        bodies = module.load_bodies(memory)
        module.apply_proposal("p1", "ok", "2026-12-11", bodies, bd, memory, None)
    finally:
        module.curate_lock = real_lock
    assert len(acquisitions) == 1, f"apply_proposal took the curate lock {len(acquisitions)} times, want 1"
    text = (memory / "rule.md").read_text(encoding="utf-8")
    assert 'description: "changed"' in text, f"body was not updated: {text!r}"
    assert (memory / "MEMORY.md").is_file(), "views were not regenerated"


case("lock file is truncated before LOCK_UN", pid_is_truncated_before_unlock)
case("apply_proposal holds one curate lock across body write and views", apply_proposal_holds_one_lock)

if failed:
    print(f"test-memory-curate: FAILED ({failed} case(s))")
    raise SystemExit(1)
print("test-memory-curate: OK")
PY
then
  exit 0
else
  exit 1
fi
