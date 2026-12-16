#!/bin/bash
# P05 rows: absent descriptor -> SKIP, present and valid -> PASS, present and invalid,
# unparsable or dangling symlink -> FAIL.
# Runs the rehearsal against a scratch workspace root, so no real install is read for P05.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT=${REHEARSAL_SCRIPT:-$ROOT/scripts/onboarding-rehearsal}
PY=${MOGUI_PYTHON:-python3}
SCRATCH_BASE="$ROOT/.review/scratch"
mkdir -p "$SCRATCH_BASE"
TMP=$(mktemp -d "$SCRATCH_BASE/onboarding-rehearsal.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
failed=0

p05_status() {
  "$PY" "$SCRIPT" --workspace-root "$TMP/ws" --ops-repo "$ROOT" --json 2>/dev/null |
    "$PY" -c 'import json,sys; print(next(r["status"] for r in json.load(sys.stdin)["results"] if r["id"]=="P05"))'
}

row() { # name expected
  local got
  got=$(p05_status)
  if [ "$got" = "$2" ]; then echo "ok   $1 ($got)"; else echo "FAIL $1: expected $2, got ${got:-none}"; failed=1; fi
}

mkdir -p "$TMP/ws/config"
DESC="$TMP/ws/config/workspace-descriptor.json"
ROOT_REAL=$(cd "$TMP/ws" && pwd -P)

row "absent descriptor" SKIP

cat > "$DESC" <<JSON
{"workspace_root": "$ROOT_REAL", "workspace_root_is_plain_folder": true, "master_seat": "seat",
 "repositories": [{"name": "ops", "path": "ops", "role": "ops", "prohibited": []}]}
JSON
row "present and valid" PASS

echo '{"workspace_root": "/elsewhere"}' > "$DESC"
row "present and invalid" FAIL

echo "not json" > "$DESC"
row "present and unparsable" FAIL

rm -f "$DESC"
ln -s "$TMP/no-such-descriptor.json" "$DESC"
row "dangling symlink" FAIL

exit "$failed"
