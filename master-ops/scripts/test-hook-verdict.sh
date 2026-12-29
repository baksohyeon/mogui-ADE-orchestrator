#!/usr/bin/env bash
# Verdict coverage for hooks that previously had no dedicated tests.
set -u

S="$(cd "$(dirname "$0")" && pwd)"
POLL="$S/hooks/bash-poll-warn.sh"
F=0

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
LOG="$T/fire.jsonl"

ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }
last_verdict() {
  python3 - "$LOG" <<'PY'
import json, sys
lines = [ln.strip() for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
print(json.loads(lines[-1]).get("verdict", ""))
PY
}
assert_verdict() {
  expected="$1"; label="$2"; got="$(last_verdict 2>/dev/null || true)"
  [ "$got" = "$expected" ] && ok "$label verdict=$expected" || fail "$label verdict expected=$expected got=${got:-<none>}"
}

# bash-poll-warn: pass/warn/skip. Skipped whole when the hook itself is
# absent — the seat retired it 2026-08-05 by owner decision, and this test
# ran its cases unconditionally, which blocked the seat from adopting this
# file's other cases verbatim.
if [ -f "$POLL" ]; then
  out=$(printf '{"tool_input":{"command":"git status"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  [ -z "$out" ] && ok "poll-warn pass path stays silent" || fail "poll-warn pass path printed: $out"
  assert_verdict pass "poll-warn pass path"
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; orca orchestration check --terminal t --json; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] inbox poll detected' && ok "poll-warn inbox path prints warning" || fail "poll-warn inbox path missing warning"
  printf '%s' "$out" | grep -q 'scripts/inbox-monitor' && ok "poll-warn inbox path names monitor" || fail "poll-warn inbox path missing monitor"
  printf '%s' "$out" | grep -q 'consuming orca orchestration check' && ok "poll-warn inbox path names the consuming read" || fail "poll-warn inbox path missing the consuming read"
  ! printf '%s' "$out" | grep -q 'watch-pr' && ok "poll-warn inbox path omits PR helper" || fail "poll-warn inbox path named PR helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn inbox path emits one message" || fail "poll-warn inbox path emitted multiple messages"
  assert_verdict warn "poll-warn inbox path"
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; git rev-parse --verify HEAD; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] git poll detected' && ok "poll-warn git path prints warning" || fail "poll-warn git path missing warning"
  printf '%s' "$out" | grep -q 'bounded wait' && ok "poll-warn git path names bounded wait" || fail "poll-warn git path missing bounded wait"
  ! printf '%s' "$out" | grep -q 'scripts/inbox-' && ok "poll-warn git path omits inbox helpers" || fail "poll-warn git path named inbox helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn git path emits one message" || fail "poll-warn git path emitted multiple messages"
  assert_verdict warn "poll-warn git path"
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; gh pr view 522; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] PR poll detected' && ok "poll-warn PR path prints warning" || fail "poll-warn PR path missing warning"
  printf '%s' "$out" | grep -q 'orca automations watch-pr' && ok "poll-warn PR path names watch-pr" || fail "poll-warn PR path missing watch-pr"
  printf '%s' "$out" | grep -q 'bounded wait' && ok "poll-warn PR path names bounded wait" || fail "poll-warn PR path missing bounded wait"
  ! printf '%s' "$out" | grep -q 'scripts/inbox-' && ok "poll-warn PR path omits inbox helpers" || fail "poll-warn PR path named inbox helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn PR path emits one message" || fail "poll-warn PR path emitted multiple messages"
  assert_verdict warn "poll-warn PR path"
  out=$(printf '{"tool_input":{"command":"sleep 5 && gh pr view 522"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] PR poll detected' && ok "poll-warn chained PR view path prints warning" || fail "poll-warn chained PR view path missing warning"
  assert_verdict warn "poll-warn chained PR view path"
  for command in 'sleep 5 && gh pr merge 1' 'sleep 3 && gh pr create'; do
    out=$(printf '{"tool_input":{"command":"%s"}}' "$command" | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
    [ -z "$out" ] && ok "poll-warn skips chained mutating PR path: $command" || fail "poll-warn warned on chained mutating PR path: $out"
    assert_verdict pass "poll-warn chained mutating PR path: $command"
  done
  out=$(printf '{"tool_input":{"command":"while true; do sleep 5; curl -fsS https://example.invalid/status; done"}}' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  printf '%s' "$out" | grep -q '\[bash-poll-warn\] HTTP poll detected' && ok "poll-warn HTTP path prints warning" || fail "poll-warn HTTP path missing warning"
  printf '%s' "$out" | grep -q 'bounded wait' && ok "poll-warn HTTP path names bounded wait" || fail "poll-warn HTTP path missing bounded wait"
  ! printf '%s' "$out" | grep -q 'scripts/inbox-' && ok "poll-warn HTTP path omits inbox helpers" || fail "poll-warn HTTP path named inbox helper"
  [ "$(printf '%s\n' "$out" | grep -c '\[bash-poll-warn\]')" -eq 1 ] && ok "poll-warn HTTP path emits one message" || fail "poll-warn HTTP path emitted multiple messages"
  assert_verdict warn "poll-warn HTTP path"
  out=$(printf 'not json' | MOGUI_HOOK_FIRE_LOG="$LOG" bash "$POLL" 2>&1)
  [ -z "$out" ] && ok "poll-warn skip path stays silent" || fail "poll-warn skip path printed: $out"
  assert_verdict skip "poll-warn skip path"
else
  echo "skip: bash-poll-warn.sh absent, poll-warn cases not exercised"
fi

[ "$F" -eq 0 ] && echo "test-hook-verdict: OK" || { echo "test-hook-verdict: FAILED"; exit 1; }
