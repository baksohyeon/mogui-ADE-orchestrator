#!/usr/bin/env bash
# PreToolUse(Bash|Write|Edit): deny a bd write or git commit message that holds a
# minute-fuzzed time (exit 2), warn on every other surface. Logic lives in
# time_mask_warn.py beside this file; see docs/runbooks/time-mask-warn.md.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/time_mask_warn.py"
PY="${MOGUI_PYTHON:-python3}"
command -v "$PY" >/dev/null 2>&1 || PY=python3
if ! command -v "$PY" >/dev/null 2>&1; then
  echo "[time-mask-warn] MOGUI_PYTHON (${MOGUI_PYTHON:-python3}) failed to execute; time-mask check skipped for this call." >&2
  exit 0
fi
# python itself exits 2 on a script it cannot open, which would read as a deny of every call.
[ -r "$HOOK" ] || exit 0
"$PY" "$HOOK"
# Exit 2 is the hook's deny; every other status fails open.
[ "$?" -eq 2 ] && exit 2
exit 0
