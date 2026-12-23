#!/usr/bin/env bash
# UserPromptSubmit: print one fact line per other `claude` process sitting at this seat's root.
#
# Logic lives in seat_peer_warn.py beside this file; see docs/runbooks/seat-peer-warn.md. Silence means
# "measured, no peer"; a failed ps or lsof prints one line saying the seat was not measured. Alert only:
# always exits 0, and the line carries facts, never an instruction.
set -u

OPS_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
PY="${MOGUI_PYTHON:-python3}"
DEFAULT_MOGUI_ROOT="${HOME:-$(cd ~ && pwd)}/.mogui"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-$DEFAULT_MOGUI_ROOT/hook-fire-log.jsonl}"
RULE="seat-peer"
TARGET=""
# shellcheck source=../lib/hook-fire-keys.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hook-fire-keys.sh" 2>/dev/null || { hook_keys_capture() { :; }; hook_keys_tail() { :; }; hook_ladder_shadow() { :; }; }
VERDICT="pass"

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
  printf '{"ts":%d,"hook":"seat-peer-warn","event":"UserPromptSubmit","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"%s}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$session_kind")" "$(json_str "$VERDICT")" "$(hook_keys_tail "$RULE" "$TARGET")" >> "$FIRE_LOG" 2>/dev/null || true
  hook_ladder_shadow "seat-peer-warn" "UserPromptSubmit" "$VERDICT" "$RULE" "$TARGET"
}
trap log_fire EXIT
hook_keys_capture

out="$("$PY" "$OPS_DIR/scripts/hooks/seat_peer_warn.py" 2>/dev/null)"
rc=$?
if [ "$rc" -ne 0 ] && [ -z "$out" ]; then
  out="[seat-peer] the seat was not measured (the peer check exited $rc); silence here is not an empty seat"
fi
if [ -n "$out" ]; then
  VERDICT="warn"
  case "$out" in *"not measured"*) TARGET="unmeasured" ;; *) TARGET="peer" ;; esac
  printf '%s\n' "$out"
fi
exit 0
