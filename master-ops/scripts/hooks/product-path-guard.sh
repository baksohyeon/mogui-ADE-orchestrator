#!/bin/bash
# Entry point for the accident guard: pick the interpreter, run the one Python file beside this script.
# The hook contract is unchanged: a PreToolUse payload on stdin, exit 2 to refuse, 0 to admit.
# The fire log line is unchanged too, so the coverage report and the interpreter floor keep reading it.
set -u

PY="${MOGUI_PYTHON:-python3}"
HOOK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
GUARD="$HOOK_DIR/product_path_guard.py"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
VERDICT="pass"

derive_session_kind() {
  if [ -n "${ORCA_TASK_ID:-}" ] || [ -n "${ORCA_DISPATCH_ID:-}" ] || [[ "$PWD" == *".orca/worktrees"* ]]; then
    printf 'worker'
  elif [ -f "$PWD/docs/MASTER-OPERATIONS.md" ]; then
    printf 'master'
  else
    printf 'unknown'
  fi
}

json_str() {
  local value="${1-}"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=$(printf '%s' "$value" | tr -d '\000-\037\177')
  printf '%s' "$value"
}

# One line per call, written after the verdict so the record can name it. A logging failure never changes a verdict.
# A broken interpreter still gets a record, with "unresolved" where the interpreter would be named.
log_fire() {
  local python
  python=$("$PY" -c 'import sys; print(sys.executable)' 2>/dev/null) || python="unresolved"
  mkdir -p "$(dirname "$FIRE_LOG")" 2>/dev/null || return 0
  printf '{"ts":%s,"hook":"product-path-guard","event":"PreToolUse","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s","python":"%s"}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" \
    "$(derive_session_kind "$PWD")" "$(json_str "$VERDICT")" "$(json_str "$python")" \
    >>"$FIRE_LOG" 2>/dev/null || true
}

blocked() {
  VERDICT="block"
  printf '[product-path-guard] BLOCKED: %s\n' "$1" >&2
  log_fire
  exit 2
}

# A guard that cannot start must not admit the call, for the same reason a guard that cannot decide must not.
command -v "$PY" >/dev/null 2>&1 || blocked "interpreter not found: $PY"
[ -r "$GUARD" ] || blocked "guard file missing or unreadable: $GUARD"

"$PY" -I "$GUARD"
status=$?
# Claude Code refuses a call only on exit 2 and admits it on 1, so a guard file that crashes (a syntax error, an
# import failure) must not pass its own status through.
[ "$status" -eq 0 ] || [ "$status" -eq 2 ] || blocked "guard failed with exit $status: $GUARD"
[ "$status" -eq 0 ] || VERDICT="block"
log_fire
exit "$status"
