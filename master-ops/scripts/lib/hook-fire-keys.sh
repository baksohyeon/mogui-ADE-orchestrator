#!/usr/bin/env bash
# Sourced by the warn-only hooks. Gives their fire-log row the keys `rule`, `target` and
# `session_id`, and feeds the row to the shadow guard ladder (scripts/lib/guard_ladder.py).
# Nothing here prints to stdout or stderr, changes an exit code, or blocks: a hook that only needs session_id
# stops reading stdin after HOOK_READ_MAX_S, so a writer that keeps stdin open cannot hold it.
#
#   hook_keys_capture [whole]              read the hook payload once (stdin, only if a pipe, a file or a socket; Claude Code
#                                          gives a socket); `whole` reads to the end, for a hook whose verdict reads the payload
#   hook_keys_tail RULE TARGET             print the row tail: ,"rule":"..","target":"..","session_id":".."
#   hook_ladder_shadow HOOK EVENT VERDICT RULE TARGET
#
#   MOGUI_GUARD_LADDER_SHADOW=0            turns the shadow off (the keys are still written)
#   MOGUI_GUARD_LADDER_STATE               state file, default $HOME/.mogui/guard-ladder-state.json
#   MOGUI_GUARD_LADDER_SYNC=1              run the shadow in the foreground (tests)
HOOK_PAYLOAD="${HOOK_PAYLOAD-}"
HOOK_SESSION_ID=""
HOOK_KEY_MAX=200
HOOK_READ_MAX_S=1

_hk_json() {
  local value="${1-}"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=$(printf '%s' "$value" | tr -d '\000-\037\177')
  printf '%s' "$value"
}

# cat, ended after HOOK_READ_MAX_S; what it read so far is kept. fd 3 carries stdin into the background cat,
# whose own stdin would otherwise be /dev/null. ponytail: the timer's sleep outlives a fast read by up to 1 s.
_hk_read_stdin() {
  local c k
  { cat <&3 & } 3<&0
  c=$!
  { sleep "$HOOK_READ_MAX_S"; kill "$c"; } >/dev/null 2>&1 &
  k=$!
  wait "$c" 2>/dev/null
  kill "$k" 2>/dev/null
  return 0
}

hook_keys_capture() {
  if [ -z "$HOOK_PAYLOAD" ] && { [ -p /dev/stdin ] || [ -f /dev/stdin ] || [ -S /dev/stdin ]; }; then
    if [ "${1-}" = whole ]; then
      HOOK_PAYLOAD=$(cat 2>/dev/null) || HOOK_PAYLOAD=""
    else
      HOOK_PAYLOAD=$(_hk_read_stdin 2>/dev/null)
    fi
  fi
  # One regex match, linear in the payload; prefix stripping on a large payload was quadratic in bash.
  local re='"session_id"[[:space:]]*:[[:space:]]*"([^"]*)"' rest
  [[ $HOOK_PAYLOAD =~ $re ]] || return 0
  rest="${BASH_REMATCH[1]}"
  rest="${rest//[^A-Za-z0-9_-]/}"
  HOOK_SESSION_ID="${rest:0:64}"
}

hook_keys_tail() {
  local target="${2-}"
  target="${target:0:$HOOK_KEY_MAX}"
  target="${target//[[:cntrl:]]/}"
  target="${target//\\/\\\\}"
  target="${target//\"/\\\"}"
  printf ',"rule":"%s","target":"%s","session_id":"%s"' "${1-}" "$target" "$HOOK_SESSION_ID"
}

hook_ladder_shadow() {
  local hook="$1" event="$2" verdict="$3" rule="$4" target="${5-}"
  target="${target:0:$HOOK_KEY_MAX}"
  target="${target//[[:cntrl:]]/}"  # the same target the row logs (hook_keys_tail), so row and state agree
  [ "${MOGUI_GUARD_LADDER_SHADOW:-1}" = "0" ] && return 0
  [ -n "$HOOK_SESSION_ID" ] && [ -n "$rule" ] || return 0
  local state="${MOGUI_GUARD_LADDER_STATE:-${HOME:-$(cd ~ && pwd)}/.mogui/guard-ladder-state.json}"
  case "$verdict" in
    warn) ;;
    pass) # a correction matters only when (session, rule) is already tracked: one grep, no interpreter.
      # The state file is JSON, so the key separator (0x1f) is the six characters \u001f there.
      [ -f "$state" ] && grep -qF -- "$HOOK_SESSION_ID\\u001f$rule\\u001f" "$state" 2>/dev/null || return 0 ;;
    *) return 0 ;;
  esac
  local lib kind="${session_kind:-unknown}"
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # Detached, so the hook never waits for an interpreter start; MOGUI_GUARD_LADDER_SYNC=1 waits (tests).
  if [ "${MOGUI_GUARD_LADDER_SYNC:-0}" = "1" ]; then
    "${MOGUI_PYTHON:-python3}" -S "$lib/guard_ladder.py" "$FIRE_LOG" "$state" "$hook" "$event" "$PWD" "${MOGUI_RUNTIME_HINT:-unknown}" "$kind" "$verdict" "$rule" "$target" "$HOOK_SESSION_ID" >/dev/null 2>&1 </dev/null || true
  else
    ( "${MOGUI_PYTHON:-python3}" -S "$lib/guard_ladder.py" "$FIRE_LOG" "$state" "$hook" "$event" "$PWD" "${MOGUI_RUNTIME_HINT:-unknown}" "$kind" "$verdict" "$rule" "$target" "$HOOK_SESSION_ID" >/dev/null 2>&1 </dev/null & ) 2>/dev/null
  fi
}
