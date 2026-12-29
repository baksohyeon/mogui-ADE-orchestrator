#!/bin/bash
# PreToolUse(Bash) hook: detect hand-rolled poll loops and warn
# Detects while+sleep, chained sleep patterns, and loop state checks.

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
  mkdir -p "$(dirname "$FIRE_LOG")" 2>/dev/null || return 0
  local session_kind
  session_kind="$(derive_session_kind)"
  printf '{"ts":%d,"hook":"bash-poll-warn","event":"PreToolUse(Bash)","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$session_kind")" "$(json_str "$VERDICT")" >> "$FIRE_LOG" 2>/dev/null || true
}
trap log_fire EXIT

INPUT=$(cat)
if ! CMD=$(printf '%s' "$INPUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('tool_input',{}).get('command',''))" 2>/dev/null); then
  VERDICT="skip"
  exit 0
fi

# Detect hand-rolled poll patterns:
# 1. while true combined with sleep
# 2. sleep chained with state-check commands (orca check, git rev-parse, gh pr view, curl)

POLL_DETECTED=0
INBOX_POLL=0
GIT_POLL=0
PR_POLL=0
HTTP_POLL=0
CHAINED_STATE_CHECK_PATTERN='(orca[[:space:]]+orchestration[[:space:]]+check|git[[:space:]]+rev-parse|gh[[:space:]]+pr[[:space:]]+view|curl)'
LOOP_STATE_CHECK_PATTERN='(orca[[:space:]]+orchestration[[:space:]]+check|git[[:space:]]+rev-parse|gh[[:space:]]+pr|curl)'

# Pattern 1: while true with sleep
if [[ "$CMD" =~ while[[:space:]]+true ]] && [[ "$CMD" =~ sleep ]]; then
  POLL_DETECTED=1
fi

# Pattern 2a: sleep chained with state check via &&, ;, or pipe
if [[ "$CMD" =~ sleep[[:space:]]+[0-9] ]] && \
   [[ "$CMD" =~ (&&|;|[|])[[:space:]]*$CHAINED_STATE_CHECK_PATTERN ]]; then
  POLL_DETECTED=1
fi

# Pattern 2b: while loop with sleep and curl/check
if [[ "$CMD" =~ while ]]; then
  if [[ "$CMD" =~ sleep ]] && [[ "$CMD" =~ $LOOP_STATE_CHECK_PATTERN ]]; then
    POLL_DETECTED=1
  fi
fi

if [[ $POLL_DETECTED -eq 1 ]]; then
  VERDICT="warn"
  [[ "$CMD" =~ orca[[:space:]]+orchestration[[:space:]]+check ]] && INBOX_POLL=1
  [[ "$CMD" =~ git[[:space:]]+rev-parse ]] && GIT_POLL=1
  [[ "$CMD" =~ gh[[:space:]]+pr ]] && PR_POLL=1
  [[ "$CMD" =~ curl ]] && HTTP_POLL=1

  if [[ $INBOX_POLL -eq 1 ]]; then
    echo "[bash-poll-warn] inbox poll detected - use scripts/inbox-monitor for peek monitoring and one consuming orca orchestration check for consuming reads (charter section 8)"
  fi
  if [[ $GIT_POLL -eq 1 ]]; then
    echo "[bash-poll-warn] git poll detected - use a bounded wait"
  fi
  if [[ $PR_POLL -eq 1 ]]; then
    echo "[bash-poll-warn] PR poll detected - use orca automations watch-pr or a bounded wait"
  fi
  if [[ $HTTP_POLL -eq 1 ]]; then
    echo "[bash-poll-warn] HTTP poll detected - use a bounded wait"
  fi
  if [[ $INBOX_POLL -eq 0 && $GIT_POLL -eq 0 && $PR_POLL -eq 0 && $HTTP_POLL -eq 0 ]]; then
    echo "[bash-poll-warn] hand-rolled poll loop detected - use a bounded wait"
  fi
fi

exit 0
