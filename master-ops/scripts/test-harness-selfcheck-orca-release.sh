#!/bin/bash
# Exercise the release-check boot block without requiring a rendered instance.
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
OPS_NAME="master-""ops"
TEMPLATE_ROOT="${ORCA_TEMPLATE_ROOT:-${GITHUB_WORKSPACE:-$ROOT}}"
SELFCHECK_NAME="harness-selfcheck.sh"
SELFCHECK_RELATIVE="$OPS_NAME/scripts/$SELFCHECK_NAME"
SELFCHECK_SOURCE=""
for candidate in "$SCRIPT_DIR/$SELFCHECK_NAME" "$ROOT/$SELFCHECK_RELATIVE" "$TEMPLATE_ROOT/$SELFCHECK_RELATIVE"; do
  if [ -f "$candidate" ]; then
    SELFCHECK_SOURCE="$candidate"
    break
  fi
done
if [ -z "$SELFCHECK_SOURCE" ]; then
  TEMPLATE_COMMON="$SCRIPT_DIR/template_common.py"
  if [ -f "$TEMPLATE_COMMON" ] && grep -Eq '^[[:space:]]*"scripts/harness-selfcheck\.sh",?[[:space:]]*$' "$TEMPLATE_COMMON"; then
    echo "SKIP: $SELFCHECK_NAME is instance-owned according to template_common.py"
    exit 0
  fi
  echo "FAIL: could not find $SELFCHECK_NAME" >&2
  exit 1
fi
TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT
if ! TEST_PYTHON="$(python3 -c 'import sys; print(sys.executable)')" || [ -z "$TEST_PYTHON" ]; then
  echo 'FAIL: python3 is required to run this test' >&2
  exit 1
fi
export PATH="$(dirname "$TEST_PYTHON"):$PATH"
# Each test owns its home, state, and release report paths.
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$TMP/test-home"
export MOGUI_STATE_DIR="$TMP/test-state"
export STATE_DIR="$MOGUI_STATE_DIR"
export ORCA_RELEASE_STATE="$STATE_DIR/orca-release-state.json"
export ORCA_RELEASE_REPORT="$STATE_DIR/orca-release-report.md"
mkdir -p "$HOME" "$STATE_DIR"
# The instance-owned fallback must require an actual ownership entry, not a
# comment or stale string that happens to mention the self-check path.
OWNERSHIP_FIXTURE="$TMP/ownership-check"
mkdir -p "$OWNERSHIP_FIXTURE/ops/scripts" "$OWNERSHIP_FIXTURE/template/$OPS_NAME/scripts"
cp "$0" "$OWNERSHIP_FIXTURE/ops/scripts/test-harness-selfcheck-orca-release.sh"
printf '# comment mentioning "scripts/harness-selfcheck.sh"\n' > "$OWNERSHIP_FIXTURE/ops/scripts/template_common.py"
if ORCA_TEMPLATE_ROOT="$OWNERSHIP_FIXTURE/template" bash "$OWNERSHIP_FIXTURE/ops/scripts/test-harness-selfcheck-orca-release.sh" > "$TMP/ownership-comment.out" 2>&1; then
  echo 'FAIL: stale ownership comment caused a SKIP' >&2
  exit 1
fi
printf 'OWNED = (\n    "scripts/harness-selfcheck.sh",\n)\n' > "$OWNERSHIP_FIXTURE/ops/scripts/template_common.py"
ownership_entry_out=$(ORCA_TEMPLATE_ROOT="$OWNERSHIP_FIXTURE/template" bash "$OWNERSHIP_FIXTURE/ops/scripts/test-harness-selfcheck-orca-release.sh" 2>&1 || true)
echo "$ownership_entry_out" | grep -Fq 'SKIP: harness-selfcheck.sh is instance-owned according to template_common.py' || {
  echo "FAIL: structured ownership entry did not produce SKIP: $ownership_entry_out" >&2
  exit 1
}
echo 'ok   : self-check fallback requires a structured ownership entry'
OPS_DIR="$TMP/ops"
mkdir -p "$OPS_DIR/scripts" "$TMP/home" "$TMP/state"
BLOCK="$TMP/release-block.sh"
sed -n '/^# --- Orca release check ---/,/^# --- Seat'\''s template-adoption check ---$/p' \
  "$SELFCHECK_SOURCE" | sed '$d' > "$BLOCK"

cat > "$OPS_DIR/scripts/orca-release-check" <<'EOF'
#!/bin/bash
case "${MODE:-r2}" in
  r2) echo "Orca release: R2 (3 changed, 0 broken)"; exit 0 ;;
  r3) echo "Orca release: R3 (3 changed, 1 broken)"; echo "WARN: broken commands: terminal create"; exit 1 ;;
  r5) echo "Orca release: R5 (0 changed, 0 broken)"; echo "WARN: unmeasurable"; exit 2 ;;
esac
EOF
chmod +x "$OPS_DIR/scripts/orca-release-check"

run_block() {
  local mode="$1" output status
  set +e
  output=$(MODE="$mode" HOME="$TMP/home" OPS_DIR="$OPS_DIR" STATE_DIR="$TMP/state" \
    ORCA_RELEASE_CHECK="$OPS_DIR/scripts/orca-release-check" bash -eu "$BLOCK" 2>&1)
  status=$?
  set -e
  [ "$status" -eq 0 ] || { echo "FAIL: release block exited $status for $mode" >&2; return 1; }
  printf '%s\n' "$output"
}

r2=$(run_block r2)
echo "$r2" | grep -Fq 'Orca release: R2 (3 changed, 0 broken)' || { echo 'FAIL: R2 summary missing' >&2; exit 1; }
r3=$(run_block r3)
echo "$r3" | grep -Fq 'Orca release: R3 (3 changed, 1 broken)' || { echo 'FAIL: R3 summary missing' >&2; exit 1; }
echo "$r3" | grep -Fq 'WARN: Orca release check found a measured break' || { echo 'FAIL: R3 warning missing' >&2; exit 1; }
r5=$(run_block r5)
echo "$r5" | grep -Fq 'Orca release: R5' || { echo 'FAIL: R5 summary missing' >&2; exit 1; }
echo "$r5" | grep -Fq 'INFO: Orca release check is unmeasurable' || { echo 'FAIL: R5 informational line missing' >&2; exit 1; }
grep -Fq 'echo "$orca_line"' "$SELFCHECK_SOURCE" || { echo 'FAIL: existing Orca version line changed' >&2; exit 1; }
echo 'ok   : harness self-check runs Orca release response with R2, R3 and R5 grading'

# An id-requiring read-only show is a known measurement gap. The fake Orca
# rejects each show unless its identifier flag is present, so removing the
# release check's identifier map turns this case into a measured break.
ID_CHECK_BASELINE="$TMP/id-check-baseline.json"
ID_CHECK_CONTEXT="$TMP/id-check-context.json"
ID_FAKE_ORCA="$TMP/id-check-orca"
ID_CHECK_STATE="$TMP/id-check-state.json"
ID_CHECK_ROOT="$TMP/id-check-root"
mkdir -p "$ID_CHECK_ROOT"
cat > "$ID_CHECK_BASELINE" <<'EOF'
{
  "appVersion": "1.0.0",
  "minimumAppVersion": "1.0.0",
  "commandCount": 3,
  "commandDigests": {
    "orchestration dispatch-show": "baseline-dispatch",
    "orchestration worker-show": "baseline-worker",
    "terminal show": "baseline-terminal"
  },
  "watchedCommands": [
    "orchestration dispatch-show",
    "orchestration worker-show",
    "terminal show"
  ],
  "acknowledgedNotices": []
}
EOF
cat > "$ID_CHECK_CONTEXT" <<'EOF'
{
  "schemaVersion": 1,
  "commandCount": 3,
  "commands": [
    {"command": "orchestration dispatch-show", "flags": ["--task"], "usage": ""},
    {"command": "orchestration worker-show", "flags": ["--dispatch"], "usage": ""},
    {"command": "terminal show", "flags": ["--terminal"], "usage": ""}
  ]
}
EOF
cat > "$ID_FAKE_ORCA" <<'EOF'
#!/bin/bash
set -u
if [ "$*" = "status --json" ]; then
  printf '%s\n' '{"result":{"runtime":{"appVersion":"1.0.1"}}}'
  exit 0
fi
if [ "$*" = "agent-context --json" ]; then
  cat "$ID_CHECK_CONTEXT"
  exit 0
fi
if [ "${3:-}" = "--help" ]; then
  case "$1 $2" in
    "orchestration dispatch-show") printf '%s\n' '--task' ;;
    "orchestration worker-show") printf '%s\n' '--dispatch' ;;
    "terminal show") printf '%s\n' '--terminal' ;;
    *) exit 1 ;;
  esac
  exit 0
fi
case "$1 $2" in
  "orchestration dispatch-show")
    [ "$*" = "orchestration dispatch-show --task fixture --json" ] || { echo 'task identifier required' >&2; exit 1; }
    printf '%s\n' '{"ok":true,"result":{"status":"completed"}}'
    ;;
  "orchestration worker-show")
    [ "$*" = "orchestration worker-show --dispatch fixture --json" ] || { echo 'dispatch identifier required' >&2; exit 1; }
    printf '%s\n' '{"ok":true,"result":{"projection":{"stage":{"activity":"idle"}}}}'
    ;;
  "terminal show")
    [ "$*" = "terminal show --terminal fixture --json" ] || { echo 'terminal identifier required' >&2; exit 1; }
    printf '%s\n' '{"ok":true,"result":{"status":"open"}}'
    ;;
  *)
    echo "unexpected fake Orca command: $*" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$ID_FAKE_ORCA"
export ID_CHECK_CONTEXT
ID_RELEASE_CHECK="${ID_RELEASE_CHECK:-$SCRIPT_DIR/orca-release-check}" \
ID_CHECK_BASELINE="$ID_CHECK_BASELINE" \
ID_CHECK_STATE="$ID_CHECK_STATE" \
ID_FAKE_ORCA="$ID_FAKE_ORCA" \
ID_CHECK_ROOT="$ID_CHECK_ROOT" \
python3 - <<'PY'
import json
import importlib.util
import os
from pathlib import Path
from importlib.machinery import SourceFileLoader

release_check = Path(os.environ["ID_RELEASE_CHECK"])
loader = SourceFileLoader("orca_release_check", str(release_check))
spec = importlib.util.spec_from_loader(loader.name, loader)
if spec is None or spec.loader is None:
    raise SystemExit("could not load orca-release-check")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

baseline_path = Path(os.environ["ID_CHECK_BASELINE"])
baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
commands = [
    "orchestration dispatch-show",
    "orchestration worker-show",
    "terminal show",
]
result = module.run_check(os.environ["ID_FAKE_ORCA"], baseline, [], docs=None)
if result["state"] != "R5" or result["exit_code"] != 2:
    raise SystemExit(f"expected R5 with exit 2, got {result['state']} and {result['exit_code']}: {result['reasons']}")
for command in commands:
    if result["commands"].get(command) != "unmeasured":
        raise SystemExit(f"expected {command} to be unmeasured: {result['commands']}")
    if result["commands"].get(command) == "broken":
        raise SystemExit(f"{command} was reported broken")
try:
    module._refresh_baseline(Path(os.environ["ID_CHECK_STATE"]), baseline, result)
except module.BaselineRefreshRefused as exc:
    expected = "changed watched commands are unmeasured: " + ", ".join(commands)
    if str(exc) != expected:
        raise SystemExit(f"unexpected refresh refusal: {exc}")
else:
    raise SystemExit("baseline refresh unexpectedly succeeded")

os.environ["ORCA_BIN"] = os.environ["ID_FAKE_ORCA"]
os.environ["ORCA_RELEASE_SKIP_DOCS"] = "1"
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO

stdout = StringIO()
stderr = StringIO()
main_status = None
with redirect_stdout(stdout), redirect_stderr(stderr):
    main_status = module.main([
        "--check",
        "--refresh-baseline",
        "--baseline", str(baseline_path),
        "--state", os.environ["ID_CHECK_STATE"],
        "--root", os.environ["ID_CHECK_ROOT"],
    ])
combined = stdout.getvalue() + stderr.getvalue()
if main_status != 1:
    raise SystemExit(f"expected refresh refusal exit 1, got {main_status}: {combined}")
if "Orca release: R5 (3 changed, 0 broken)" not in combined:
    raise SystemExit(f"R5 summary did not count unmeasured commands: {combined}")
expected_refusal = "Refusing baseline refresh: changed watched commands are unmeasured: " + ", ".join(commands)
if expected_refusal not in combined:
    raise SystemExit(f"refresh refusal message missing: {combined}")
state = json.loads(Path(os.environ["ID_CHECK_STATE"]).read_text(encoding="utf-8"))
if state.get("state") != "R5":
    raise SystemExit(f"persisted release state was not R5: {state}")
print("ok   : id-requiring show commands record R5, count as changed, and block refresh")
PY
