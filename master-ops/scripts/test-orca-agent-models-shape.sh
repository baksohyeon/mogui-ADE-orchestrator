#!/bin/bash
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FIXTURES="$ROOT/scripts/fixtures/orca-agent-models"
ORCA_BIN=${MOGUI_ORCA_BIN:-orca}
failed=0

for agent in claude codex grok cursor; do
  fixture="$FIXTURES/$agent.json"
  python3 -I - "$fixture" "$agent" "$ORCA_BIN" "${MOGUI_ORCA_SHAPE_SKIP_OK:-0}" <<'PY'
import json
import subprocess
import sys

fixture_path, agent, orca_bin, skip_ok = sys.argv[1:]
# A skip is not a pass: it exits nonzero unless MOGUI_ORCA_SHAPE_SKIP_OK=1 says
# the run is meant to go without a live Orca.
SKIP_EXIT = 0 if skip_ok == "1" else 3
try:
    fixture = json.load(open(fixture_path, encoding="utf-8"))
except (OSError, json.JSONDecodeError) as exc:
    print(f"FAIL {agent}: invalid fixture: {exc}")
    raise SystemExit(1)

try:
    live = subprocess.run(
        [orca_bin, "agent", "models", "--agent", agent, "--json"],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
except (FileNotFoundError, subprocess.TimeoutExpired):
    print(f"SKIP {agent}: orca unreachable")
    raise SystemExit(SKIP_EXIT)

if live.returncode != 0:
    print(f"SKIP {agent}: orca unreachable")
    raise SystemExit(SKIP_EXIT)

try:
    actual = json.loads(live.stdout)
except json.JSONDecodeError as exc:
    print(f"FAIL {agent}: live response is not JSON: {exc}")
    raise SystemExit(1)

fixture_models = fixture.get("result", {}).get("models")
actual_models = actual.get("result", {}).get("models")
if not isinstance(fixture_models, list) or not isinstance(actual_models, list):
    print(f"FAIL {agent}: result.models is not a list")
    raise SystemExit(1)

actual_by_id = {
    item.get("id"): item
    for item in actual_models
    if isinstance(item, dict) and isinstance(item.get("id"), str)
}
for fixture_model in fixture_models:
    if not isinstance(fixture_model, dict) or not isinstance(fixture_model.get("id"), str):
        print(f"FAIL {agent}: fixture model entry has no string id")
        raise SystemExit(1)
    model_id = fixture_model["id"]
    actual_model = actual_by_id.get(model_id)
    if actual_model is None:
        print(f"FAIL {agent}: fixture model missing from live response: {model_id}")
        raise SystemExit(1)
    missing = sorted(set(fixture_model) - set(actual_model))
    if missing:
        print(f"FAIL {agent}: live model {model_id} is missing keys: {', '.join(missing)}")
        raise SystemExit(1)

print(f"PASS {agent}")
PY
  [ "$?" -eq 0 ] || failed=1
done

exit "$failed"
