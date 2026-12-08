#!/usr/bin/env bash
# Focused regression rows for SessionStart bd prime output measurement.
set -u

PY="${MOGUI_PYTHON:-python3}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODULE_PATH="$SCRIPT_DIR/memory-curate"
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "${WORK:?}"' EXIT
MEMORY_DIR="$WORK/memory"
STATE="$WORK/bd-state.json"
CONFIG="$WORK/instance-runtime.json"
FAKE_BD="$WORK/fake-bd.py"
mkdir -p "$MEMORY_DIR"
printf '{}\n' >"$CONFIG"

"$PY" - "$MODULE_PATH" "$MEMORY_DIR" "$STATE" "$FAKE_BD" <<'PY'
import importlib.util
import json
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

module_path, memory_dir, state_path, fake_bd_path = map(Path, sys.argv[1:])
loader = SourceFileLoader("memory_curate_i4_setup", str(module_path))
spec = importlib.util.spec_from_loader(loader.name, loader)
assert spec and spec.loader
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

memory_dir.mkdir(parents=True, exist_ok=True)
names = [f"item-{i:02d}" for i in range(25)]
for name in names:
    (memory_dir / f"{name}.md").write_text(
        "---\n"
        f"name: {name}\n"
        f"description: {name} description\n"
        "type: reference\n"
        "tier: L0\n"
        "status: active\n"
        "superseded_by: \n"
        "superseded_on: \n"
        "updated: 2026-12-07\n"
        "source: I4 shell fixture\n"
        "---\n"
        "x\n",
        encoding="utf-8",
    )
bodies = module.load_bodies(memory_dir)
(memory_dir / "MEMORY.md").write_text(module.render_index(bodies), encoding="utf-8")
state_path.write_text(
    json.dumps(
        {
            "memories": {name: "[L0] x" for name in names},
            "kv": {"memory-curator.keys": json.dumps(names)},
            "audit": {},
        }
    ),
    encoding="utf-8",
)
fake_bd_path.write_text(
    '''#!/usr/bin/env python3
import importlib.util
import json
import os
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

state = json.loads(Path(os.environ["FAKE_BD_STATE"]).read_text(encoding="utf-8"))
loader = SourceFileLoader("memory_curate_i4_fake", os.environ["I4_MODULE"])
spec = importlib.util.spec_from_loader(loader.name, loader)
assert spec and spec.loader
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
names = sorted(state["memories"])
budget = module.HOST_INLINE_BUDGET_CHARS
row = os.environ.get("I4_ROW", "complete")

if len(sys.argv) < 2:
    raise SystemExit(2)
command = sys.argv[1]
state_file = Path(os.environ["FAKE_BD_STATE"])
if command == "memories" and "--json" in sys.argv:
    print(json.dumps({"memories": state["memories"]}))
elif command == "remember" and "--key" in sys.argv:
    key_index = sys.argv.index("--key")
    state["memories"][sys.argv[key_index + 1]] = " ".join(sys.argv[2:key_index])
    state_file.write_text(json.dumps(state), encoding="utf-8")
elif command == "forget" and len(sys.argv) >= 3:
    state["memories"].pop(sys.argv[2], None)
    state_file.write_text(json.dumps(state), encoding="utf-8")
elif command == "kv" and len(sys.argv) >= 3 and sys.argv[2] == "get":
    value = state.get("kv", {}).get(sys.argv[3])
    if value is None:
        print(f"{sys.argv[3]} (not set)", file=sys.stderr)
        raise SystemExit(1)
    print(value, end="")
elif command == "kv" and len(sys.argv) >= 5 and sys.argv[2] == "set":
    state.setdefault("kv", {})[sys.argv[3]] = " ".join(sys.argv[4:])
    state_file.write_text(json.dumps(state), encoding="utf-8")
elif command == "config" and len(sys.argv) >= 3 and sys.argv[2] == "get":
    print(f"{sys.argv[3]} (not set in config.yaml)")
elif command == "rules" and len(sys.argv) >= 3 and sys.argv[2] == "audit":
    print("{}")
elif command == "prime":
    selected = names[:15] if "--memories-only" in sys.argv else names
    if row == "missing":
        selected = selected[:-1]
    payload = "x" * budget if row == "over" else "x"
    workflow = "bd workflow text\\n" * 500
    if row == "workflow":
        output = workflow + "".join(f"### {name}\\n{payload}\\n" for name in selected)
    elif row == "compact":
        output = "".join(f"- **{name}**: {payload}\\n" for name in selected)
    else:
        output = "".join(f"### {name}\\n{payload}\\n" for name in selected)
    if row == "exact":
        extra = budget - len(output.strip())
        output = output.replace("x\\n", ("x" * (extra + 1)) + "\\n", 1)
        assert len(output.strip()) == budget
    print(output, end="")
else:
    raise SystemExit(2)
''',
    encoding="utf-8",
)
PY

export I4_MODULE="$MODULE_PATH"
FAILED=0

run_row() {
  local row="$1" expected_rc="$2" needle="$3" output rc
  rc=0
  output="$(I4_ROW="$row" FAKE_BD_STATE="$STATE" "$PY" "$MODULE_PATH" \
    --check --memory-dir "$MEMORY_DIR" --config "$CONFIG" --bd-bin "$FAKE_BD" 2>&1)" || rc=$?
  if [ "$rc" -eq "$expected_rc" ]; then
    echo "  ok:   $row row exits $rc"
  else
    echo "  FAIL: $row row exits $rc, expected $expected_rc"
    printf '%s\n' "$output"
    FAILED=1
  fi
  if [ -n "$needle" ]; then
    if printf '%s\n' "$output" | grep -F -- "$needle" >/dev/null 2>&1; then
      echo "  ok:   $row row reports $needle"
    else
      echo "  FAIL: $row row does not report $needle"
      printf '%s\n' "$output"
      FAILED=1
    fi
  elif printf '%s\n' "$output" | grep -E '^WARN I4 ' >/dev/null 2>&1; then
    echo "  FAIL: $row row reports an unexpected I4 violation"
    printf '%s\n' "$output"
    FAILED=1
  fi
}

run_row complete 0 ""
run_row compact 0 ""
run_row missing 1 "item-24"
run_row over 0 "measured host inline size"
run_row exact 0 ""

WORKFLOW_MEMORY_DIR="$WORK/workflow-memory"
WORKFLOW_STATE="$WORK/workflow-state.json"
"$PY" - "$STATE" "$WORKFLOW_STATE" "$MEMORY_DIR" "$WORKFLOW_MEMORY_DIR" "$MODULE_PATH" <<'PY'
import importlib.util
import json
import shutil
import sys
from importlib.machinery import SourceFileLoader
from pathlib import Path

state_path, workflow_state, source_dir, workflow_dir, module_path = map(Path, sys.argv[1:])
loader = SourceFileLoader("memory_curate_i4_workflow", str(module_path))
spec = importlib.util.spec_from_loader(loader.name, loader)
assert spec and spec.loader
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
data = json.loads(state_path.read_text(encoding="utf-8"))
names = sorted(data["memories"])[:12]
data["memories"] = {name: data["memories"][name] for name in names}
data["kv"]["memory-curator.keys"] = json.dumps(names)
workflow_state.write_text(json.dumps(data), encoding="utf-8")
workflow_dir.mkdir(parents=True, exist_ok=True)
for name in names:
    shutil.copy2(source_dir / f"{name}.md", workflow_dir / f"{name}.md")
workflow_bodies = module.load_bodies(workflow_dir)
(workflow_dir / "MEMORY.md").write_text(module.render_index(workflow_bodies), encoding="utf-8")
PY
workflow_rc=0
workflow_output="$(I4_ROW=workflow FAKE_BD_STATE="$WORKFLOW_STATE" "$PY" "$MODULE_PATH" \
  --check --memory-dir "$WORKFLOW_MEMORY_DIR" --config "$CONFIG" --bd-bin "$FAKE_BD" 2>&1)" || workflow_rc=$?
if [ "${workflow_rc}" -eq 0 ] \
  && printf '%s\n' "$workflow_output" | grep -qF 'will be cut by the host' \
  && printf '%s\n' "$workflow_output" | grep -qF '.beads/PRIME.md' \
  && ! printf '%s\n' "$workflow_output" | grep -qE '^WARN I4 '; then
  echo '  ok:   workflow text plus twelve memories is an informational I4 warning with exit 0'
else
  echo "  FAIL: workflow-size row rc=${workflow_rc} output=${workflow_output}"
  FAILED=1
fi

workflow_apply_rc=0
workflow_apply_output="$(I4_ROW=workflow FAKE_BD_STATE="$WORKFLOW_STATE" "$PY" "$MODULE_PATH" \
  --apply --memory-dir "$WORKFLOW_MEMORY_DIR" --config "$CONFIG" --bd-bin "$FAKE_BD" 2>&1)" || workflow_apply_rc=$?
if [ "${workflow_apply_rc}" -eq 0 ] \
  && printf '%s\n' "$workflow_apply_output" | grep -qF 'INFO I4' \
  && printf '%s\n' "$workflow_apply_output" | grep -qF 'Summary: 1 informational finding(s)'; then
  echo '  ok:   --apply keeps an INFO-only I4 finding at exit 0'
else
  echo "  FAIL: --apply INFO-only I4 row rc=${workflow_apply_rc} output=${workflow_apply_output}"
  FAILED=1
fi

if [ "$FAILED" -eq 0 ]; then
  echo 'test-memory-curate-i4-hook: OK (7 rows through --check and --apply)'
fi
exit "$FAILED"
