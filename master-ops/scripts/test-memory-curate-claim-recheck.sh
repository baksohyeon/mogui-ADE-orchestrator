#!/usr/bin/env bash
# An owner edit landing between the ownership re-read and the claim write must
# not stay claimed: apply re-reads Beads after the claim and drops the claim.
# Row 1 covers a rendered key, row 2 an obsolete owned key about to be forgotten.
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
failures = []


def check(name, condition, detail):
    if condition:
        print(f"ok   - {name}")
    else:
        print(f"FAIL - {name}: {detail}")
        failures.append(name)


def scenario(name):
    root = work / name
    (root / "memory").mkdir(parents=True)
    (root / "host").mkdir()
    state = root / "state.json"
    state.write_text(json.dumps({"memories": {}, "kv": {}, "audit": {}}), encoding="utf-8")
    marker = root / "test-hooks.marker"
    marker.write_text("memory-curate test hooks\n", encoding="utf-8")
    return root, state, marker


def write_body(root):
    (root / "memory" / "foo.md").write_text(
        "---\nname: foo\ndescription: foo desc\ntype: reference\ntier: L1\nstatus: active\n"
        "superseded_by: \nsuperseded_on: \nupdated: 2026-12-01\nsource: test\n---\nA stable test rule.\n",
        encoding="utf-8",
    )


def apply(root, state, marker, **extra):
    # --host-dir is always a temporary directory: a run must never reach a configured host copy.
    env = dict(os.environ, FAKE_BD_STATE=str(state), BD_BIN=str(fake_bd), MEMORY_CURATE_TESTING="1",
               MEMORY_CURATE_TEST_MARKER=str(marker), **extra)
    return subprocess.run(
        [sys.executable, str(curate), "--apply", "--memory-dir", str(root / "memory"),
         "--host-dir", str(root / "host")],
        env=env, text=True, capture_output=True, check=False)


def load(state):
    return json.loads(state.read_text(encoding="utf-8"))


# Row 1: a rendered key edited after the claim write.
root, state, marker = scenario("rendered")
write_body(root)
result = apply(root, state, marker, MEMORY_CURATE_INJECT_OWNER_AFTER_CLAIM_WRITE="foo=OWNER EDIT")
final = load(state)
detail = f"rc={result.returncode} state={final} out={result.stdout}{result.stderr}"
check("owner_edit_after_claim_write_is_unclaimed: exit 1 for the I6 warning", result.returncode == 1, detail)
check("owner_edit_after_claim_write_is_unclaimed: owner value kept", final["memories"].get("foo") == "OWNER EDIT", detail)
check("owner_edit_after_claim_write_is_unclaimed: claim dropped",
      json.loads(final["kv"].get(OWNERSHIP_KEY, "[]")) == [], detail)
check("owner_edit_after_claim_write_is_unclaimed: preserved line printed", PRESERVED in result.stdout, detail)

# Row 2: an obsolete owned key (its body removed) edited after the claim write is not forgotten.
root, state, marker = scenario("obsolete")
write_body(root)
first = apply(root, state, marker)
check("obsolete setup: first apply claims foo",
      json.loads(load(state)["kv"].get(OWNERSHIP_KEY, "[]")) == ["foo"], f"{first.stdout}{first.stderr}")
(root / "memory" / "foo.md").unlink()
result = apply(root, state, marker, MEMORY_CURATE_INJECT_OWNER_AFTER_CLAIM_WRITE="foo=OWNER EDIT")
final = load(state)
detail = f"rc={result.returncode} state={final} out={result.stdout}{result.stderr}"
check("obsolete_owner_edit_after_claim_write_is_not_forgotten: owner value kept",
      final["memories"].get("foo") == "OWNER EDIT", detail)
check("obsolete_owner_edit_after_claim_write_is_not_forgotten: claim dropped",
      json.loads(final["kv"].get(OWNERSHIP_KEY, "[]")) == [], detail)

sys.exit(1 if failures else 0)
PY
