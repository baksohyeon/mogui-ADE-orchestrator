#!/usr/bin/env bash
# PreToolUse(Bash|Write|Edit): warn when newly written text holds a minute-fuzzed time.
# Never blocks. Logic lives in time_mask_warn.py beside this file; see
# docs/runbooks/time-mask-warn.md.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PY="${MOGUI_PYTHON:-python3}"
if command -v "$PY" >/dev/null 2>&1; then
  "$PY" "$SCRIPT_DIR/time_mask_warn.py" || true
elif command -v python3 >/dev/null 2>&1; then
  python3 "$SCRIPT_DIR/time_mask_warn.py" || true
else
  echo "[time-mask-warn] MOGUI_PYTHON ($PY) failed to execute; time-mask check skipped for this call." >&2
fi
exit 0
