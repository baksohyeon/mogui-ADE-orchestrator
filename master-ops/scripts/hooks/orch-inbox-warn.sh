#!/bin/bash
# UserPromptSubmit: warn once when unacked orchestration messages exist.

PY="${MOGUI_PYTHON:-python3}"
VERDICT="pass"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
RULE="orch-inbox"
TARGET=""
# shellcheck source=../lib/hook-fire-keys.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hook-fire-keys.sh" 2>/dev/null || { hook_keys_capture() { :; }; hook_keys_tail() { :; }; hook_ladder_shadow() { :; }; }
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
  printf '{"ts":%d,"hook":"orch-inbox-warn","event":"UserPromptSubmit","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"%s}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$session_kind")" "$(json_str "$VERDICT")" "$(hook_keys_tail "$RULE" "$TARGET")" >> "$FIRE_LOG" 2>/dev/null || true
  hook_ladder_shadow "orch-inbox-warn" "UserPromptSubmit" "$VERDICT" "$RULE" "$TARGET"
}
PAYLOAD_DIR=""
cleanup() {
  [ -n "$PAYLOAD_DIR" ] && rm -rf "$PAYLOAD_DIR"
  log_fire
}
trap cleanup EXIT
hook_keys_capture

command -v orca >/dev/null 2>&1 || { VERDICT="skip"; exit 0; }
# heartbeat is a liveness signal, not work: it is counted, never listed, and never wakes the master alone.
# Two calls, on purpose: an unbound terminal and a genuinely empty inbox both
# answer `check` with count 0, so run-current is read first to tell them
# apart (card mgm-7oj). The extra round trip costs roughly 250ms per prompt;
# that cost is intended, do not collapse this back to one call.
run_out=$(orca orchestration run-current --json 2>/dev/null)
chk_out=$(orca orchestration check --peek --json 2>/dev/null)
# Payloads travel in files, not argv: a large inbox must never hit the argument-size limit.
if ! PAYLOAD_DIR=$(mktemp -d 2>/dev/null); then
  PAYLOAD_DIR=""; VERDICT="warn"; TARGET="unmeasured"
  echo "[orch-inbox] no temporary directory for the inbox replies; silence here is not an empty inbox"
  exit 0
fi
printf '%s' "$run_out" > "$PAYLOAD_DIR/run.json"
printf '%s' "$chk_out" > "$PAYLOAD_DIR/check.json"
if ! line=$("$PY" - "$LIB_DIR" "$PAYLOAD_DIR/run.json" "$PAYLOAD_DIR/check.json" <<'PY' 2>/dev/null
import importlib.util
import sys
from pathlib import Path

TAIL = "; silence here is not an empty inbox"


def load_orca_json(lib_dir):
    path = Path(lib_dir) / "lib" / "orca_json.py"
    spec = importlib.util.spec_from_file_location("orca_json", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def warn(*causes):
    print("[orch-inbox] " + "; ".join(causes) + TAIL)
    raise SystemExit


try:
    orca_json = load_orca_json(sys.argv[1])
    run_ok, run_result, _ = orca_json.parse_envelope(Path(sys.argv[2]).read_text(encoding="utf-8"))
    # A run-current problem never hides what check found: it rides along with it.
    run_problem = None
    if not run_ok:
        run_problem = "run-current failed or returned unparsable output"
    elif not orca_json.run_id(run_result):
        run_problem = "no Run is bound to this terminal"
    check_ok, check_result, check_error = orca_json.parse_envelope(Path(sys.argv[3]).read_text(encoding="utf-8"))
    if not check_ok:
        code = check_error.get("code", "unknown") if isinstance(check_error, dict) else (check_error or "unknown")
        warn(*(c for c in (run_problem, f"orchestration check failed (code={code})") if c))
    ms = check_result.get("messages") if isinstance(check_result, dict) else None
    if not isinstance(ms, list):
        warn(*(c for c in (run_problem, "orchestration check reply carried no messages list") if c))
    if not all(isinstance(m, dict) for m in ms):
        warn(*(c for c in (run_problem, "orchestration check reply carried a malformed message") if c))
    act = [m for m in ms if m.get("type") != "heartbeat"]
    hb = len(ms) - len(act)
    if not act:
        if run_problem:
            warn(run_problem)
        print("__PASS__")
        raise SystemExit
    s = [" ".join(str(m.get("subject", "")).split())[:48] for m in act[:3]]
    s = [x for x in s if x]
    print(
        f"[orch-inbox] unacked={len(act)}"
        + ((" | " + " ; ".join(s)) if s else "")
        + (f" | heartbeats={hb}" if hb else "")
        + (f" | {run_problem}" if run_problem else "")
    )
except Exception:
    print("[orch-inbox] could not evaluate inbox status; silence here is not an empty inbox")
PY
); then
  VERDICT="warn"; TARGET="unmeasured"
  echo "[orch-inbox-warn] MOGUI_PYTHON ($PY) failed to execute; inbox check skipped for this call." >&2
else
  case "$line" in
    "__PASS__") ;;
    "") VERDICT="skip" ;;
    *) VERDICT="warn"
       case "$line" in "[orch-inbox] unacked="*) TARGET="unacked" ;; *) TARGET="unmeasured" ;; esac
       echo "$line" ;;
  esac
fi
exit 0
