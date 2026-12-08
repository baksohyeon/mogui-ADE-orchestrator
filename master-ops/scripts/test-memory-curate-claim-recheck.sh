#!/usr/bin/env bash
# An owner edit landing between the ownership re-read and the claim write must
# not stay claimed: apply re-reads Beads after the claim and drops the claim.
# $1 (optional) is the memory-curate binary, so a mutant copy can be measured.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)" || { echo 'FAIL: could not create temporary workspace' >&2; exit 1; }
trap 'rm -rf "${WORK:?}"' EXIT

python3 - "${1:-$ROOT/scripts/memory-curate}" "$ROOT/scripts/fixtures/fake_bd.py" "$WORK" <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path

curate, fake_bd, work = map(Path, sys.argv[1:])
OWNERSHIP_KEY = "memory-curator.keys"
PRESERVED = "same-name unowned Beads memory preserved"

memory = work / "memory"
memory.mkdir()
(memory / "foo.md").write_text(
    "---\nname: foo\ndescription: foo desc\ntype: reference\ntier: L1\nstatus: active\n"
    "superseded_by: \nsuperseded_on: \nupdated: 2026-12-01\nsource: test\n---\nA stable test rule.\n",
    encoding="utf-8",
)
state = work / "state.json"
state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
marker = work / "test-hooks.marker"
marker.write_text("memory-curate test hooks\n", encoding="utf-8")
env = dict(os.environ, FAKE_BD_STATE=str(state), BD_BIN=str(fake_bd), MEMORY_CURATE_TESTING="1",
           MEMORY_CURATE_TEST_MARKER=str(marker),
           MEMORY_CURATE_INJECT_OWNER_AFTER_CLAIM_WRITE="foo=OWNER EDIT")
result = subprocess.run([sys.executable, str(curate), "--apply", "--memory-dir", str(memory)],
                        env=env, text=True, capture_output=True, check=False)
final = json.loads(state.read_text(encoding="utf-8"))
failures = []
if final["memories"].get("foo") != "OWNER EDIT":
    failures.append(f"owner edit was overwritten: {final['memories']}")
if json.loads(final["kv"].get(OWNERSHIP_KEY, "[]")) != []:
    failures.append(f"claim stayed on the edited key: {final['kv']}")
if PRESERVED not in result.stdout:
    failures.append(f"no preserved line: {result.stdout}{result.stderr}")
if failures:
    for failure in failures:
        print(f"FAIL: owner_edit_after_claim_write_is_unclaimed: {failure}")
    sys.exit(1)
print("ok   - owner_edit_after_claim_write_is_unclaimed")
PY
