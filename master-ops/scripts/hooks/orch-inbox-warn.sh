#!/bin/bash
# UserPromptSubmit: warn once when unacked orchestration messages exist.

PY="${MOGUI_PYTHON:-python3}"
VERDICT="pass"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
LIB_DIR="$(cd "$(dirname "$0")/.." && pwd)"
json_str() {
  local value="${1-}"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=$(printf '%s' "$value" | tr -d '\000-\037\177')
  printf '%s' "$value"
}
derive_session_kind() {
  if [ -n "${ORCA_TASK_ID:-}" ] || [ -n "${ORCA_DISPATCH_ID:-}" ] || [[ "$PWD" == *".orca/worktrees"* ]]; then
    printf 'worker'
  elif [ -f "$PWD/docs/MASTER-OPERATIONS.md" ]; then
    printf 'master'
  else
    printf 'unknown'
  fi
}
log_fire() {
  mkdir -p "$(dirname "$FIRE_LOG")" 2>/dev/null || true
  local session_kind
  session_kind="$(derive_session_kind)"
  printf '{"ts":%d,"hook":"orch-inbox-warn","event":"UserPromptSubmit","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$session_kind")" "$(json_str "$VERDICT")" >> "$FIRE_LOG" 2>/dev/null || true
}
trap log_fire EXIT

command -v orca >/dev/null 2>&1 || { VERDICT="skip"; exit 0; }
# heartbeat is a liveness signal, not work: it is counted, never listed, and never wakes the master alone.
# Two calls, on purpose: an unbound terminal and a genuinely empty inbox both
# answer `check` with count 0, so run-current is read first to tell them
# apart (card mgm-7oj). The extra round trip costs roughly 250ms per prompt;
# that cost is intended, do not collapse this back to one call.
run_out=$(orca orchestration run-current --json 2>/dev/null)
chk_out=$(orca orchestration check --peek --json 2>/dev/null)
if ! line=$("$PY" - "$LIB_DIR" "$run_out" "$chk_out" <<'PY' 2>/dev/null
import importlib.util
import sys
from pathlib import Path


def load_orca_json(lib_dir):
    path = Path(lib_dir) / "lib" / "orca_json.py"
    spec = importlib.util.spec_from_file_location("orca_json", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def warn(cause):
    print(f"[orch-inbox] {cause}; silence here is not an empty inbox")
    raise SystemExit


try:
    orca_json = load_orca_json(sys.argv[1])
    run_ok, run_result, _ = orca_json.parse_envelope(sys.argv[2])
    if not run_ok:
        warn("run-current failed or returned unparsable output")
    if not orca_json.run_id(run_result):
        warn("no Run is bound to this terminal")
    check_ok, check_result, check_error = orca_json.parse_envelope(sys.argv[3])
    if not check_ok:
        code = check_error.get("code", "unknown") if isinstance(check_error, dict) else (check_error or "unknown")
        warn(f"orchestration check failed (code={code})")
    ms = orca_json.messages(check_result)
    act = [m for m in ms if isinstance(m, dict) and m.get("type") != "heartbeat"]
    hb = len(ms) - len(act)
    if not act:
        print("__PASS__")
        raise SystemExit
    s = [" ".join(str(m.get("subject", "")).split())[:48] for m in act[:3]]
    s = [x for x in s if x]
    print(f"[orch-inbox] unacked={len(act)}" + ((" | " + " ; ".join(s)) if s else "") + (f" | heartbeats={hb}" if hb else ""))
except Exception:
    print("[orch-inbox] could not evaluate inbox status; silence here is not an empty inbox")
PY
); then
  VERDICT="warn"
  echo "[orch-inbox-warn] MOGUI_PYTHON ($PY) failed to execute; inbox check skipped for this call." >&2
else
  case "$line" in
    "__PASS__") ;;
    "") VERDICT="skip" ;;
    *) VERDICT="warn"; echo "$line" ;;
  esac
fi
exit 0
