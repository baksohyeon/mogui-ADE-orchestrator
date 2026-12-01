#!/usr/bin/env bash
# Focused shell coverage for the memory block in harness-selfcheck.sh.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CURATE="$ROOT/scripts/memory-curate"
FAKE_BD="$ROOT/scripts/fixtures/fake_bd.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILED=0

expect_contains() {
  local haystack="$1" needle="$2" label="$3"
  if printf '%s\n' "$haystack" | grep -F "$needle" >/dev/null 2>&1; then
    echo "  ok:   $label"
  else
    echo "  FAIL: $label missing '$needle'"
    FAILED=1
  fi
}

if [[ -f "$ROOT/scripts/harness-selfcheck.sh" ]]; then
  expect_contains "$(grep -F 'Memory: not migrated (INFO)' "$ROOT/scripts/harness-selfcheck.sh")" \
    'Memory: not migrated (INFO)' 'absent memory is informational'
  expect_contains "$(grep -F 'memory_output=' "$ROOT/scripts/harness-selfcheck.sh")" \
    'memory_output=' 'self-check captures the curator result'
else
  echo '  ok:   harness-selfcheck.sh is instance-owned in this template checkout'
fi

if [[ -f "$ROOT/scripts/harness-selfcheck.sh" ]]; then
  fixture_ops="$WORK/ops"
  fixture_workspace="$WORK/workspace"
  fixture_home="$WORK/home"
  mkdir -p "$fixture_ops/scripts" "$fixture_workspace/.claude" "$fixture_home"
  printf '%s\n' '{}' >"$fixture_workspace/.claude/settings.json"
  cp "$ROOT/scripts/harness-selfcheck.sh" "$fixture_ops/scripts/harness-selfcheck.sh"
  cp "$FAKE_BD" "$fixture_ops/scripts/bd"
  chmod +x "$fixture_ops/scripts/bd"
  printf '%s\n' '{"memories":{},"kv":{},"audit":{}}' >"$WORK/harness-state.json"
  harness_out=""
  harness_rc=0
  harness_out=$(OPS_DIR="$fixture_ops" OPS_REPO="$fixture_ops" WORKSPACE_ROOT="$fixture_workspace" HOME="$fixture_home" \
    FAKE_BD_STATE="$WORK/harness-state.json" PATH="$fixture_ops/scripts:/usr/bin:/opt/homebrew/bin:$PATH" \
    "$fixture_ops/scripts/harness-selfcheck.sh" 2>&1) || harness_rc=$?
  expect_contains "$harness_out" 'Memory: not migrated (INFO)' 'self-check executes the absent-memory branch'
  [[ "$harness_rc" -ne 0 ]] && echo "  ok:   isolated self-check reports other fixture gaps (exit $harness_rc)" || \
    echo '  ok:   isolated self-check completed'
fi

memory="$WORK/memory"
mkdir -p "$memory"
state="$WORK/state.json"
printf '%s\n' '{"memories":{},"kv":{},"audit":{}}' >"$state"
config="$WORK/instance-runtime.json"
printf '%s\n' '{}' >"$config"
cat >"$memory/broken.md" <<'BODY'
not front matter
BODY
out=$(FAKE_BD_STATE="$state" BD_BIN="$FAKE_BD" "$CURATE" --check --memory-dir "$memory" --config "$config" 2>&1); rc=$?
[ "$rc" -eq 1 ] && echo '  ok:   broken body exits 1' || { echo "  FAIL: broken body exit $rc"; FAILED=1; }
expect_contains "$out" 'WARN I1' 'I1 is graded WARN'

printf '%s\n' '{"memories":{"orphan":"manual"},"kv":{"memory-curator.keys":"[\"orphan\"]"},"audit":{}}' >"$state"
out=$(FAKE_BD_STATE="$state" BD_BIN="$FAKE_BD" "$CURATE" --check --memory-dir "$memory" --config "$config" 2>&1)
expect_contains "$out" 'WARN I6' 'I6 is graded WARN'

python3 - "$state" <<'PY'
import json
import sys
path = sys.argv[1]
state = {"memories": {f"item-{index:02d}": "x" for index in range(16)}, "kv": {}, "audit": {}}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(state, handle)
PY
out=$(FAKE_BD_STATE="$state" BD_BIN="$FAKE_BD" "$CURATE" --check --memory-dir "$memory" --config "$config" 2>&1)
expect_contains "$out" 'WARN I4' 'I4 is graded WARN'
expect_contains "$out" 'item-15' 'I4 names the dropped item'

[ "$FAILED" -eq 0 ] && echo 'test-harness-selfcheck-memory: OK' || { echo 'test-harness-selfcheck-memory: FAILED'; exit 1; }
