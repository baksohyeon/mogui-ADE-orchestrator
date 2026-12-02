#!/bin/bash
# UserPromptSubmit: warn once when unacked orchestration messages exist.

PY="${MOGUI_PYTHON:-python3}"
VERDICT="pass"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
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
out=$(orca orchestration check --peek --json 2>/dev/null) || { VERDICT="skip"; exit 0; }
if ! line=$(printf '%s' "$out" | "$PY" -c 'import json,sys
try:
  payload=json.load(sys.stdin)
  if not isinstance(payload, dict) or "result" not in payload or not isinstance(payload.get("result"), dict):
    print("__SKIP__")
    raise SystemExit
  r=payload.get("result")
  messages=r.get("messages")
  if not isinstance(messages, list) or not all(isinstance(m, dict) for m in messages):
    print("__SKIP__")
    raise SystemExit
  ms=messages
  act=[m for m in ms if m.get("type") != "heartbeat"]
  hb=len(ms)-len(act)
  if not act:
    print("__PASS__")
    raise SystemExit
  s=[" ".join(str(m.get("subject","")).split())[:48] for m in act[:3]]
  s=[x for x in s if x]
  print(f"[orch-inbox] unacked={len(act)}" + ((" | " + " ; ".join(s)) if s else "") + (f" | heartbeats={hb}" if hb else ""))
except Exception:
  print("__SKIP__")' 2>/dev/null); then
  VERDICT="warn"
  echo "[orch-inbox-warn] MOGUI_PYTHON ($PY) failed to execute; inbox check skipped for this call." >&2
else
  case "$line" in
    "__PASS__") ;;
    "__SKIP__"|"") VERDICT="skip" ;;
    *) VERDICT="warn"; echo "$line" ;;
  esac
fi
exit 0
