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
