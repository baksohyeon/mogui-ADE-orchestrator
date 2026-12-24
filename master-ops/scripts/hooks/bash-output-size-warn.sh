#!/usr/bin/env bash
# PostToolUse(Bash): measure what actually came back, warn once when it is large.
#
# A retired command-text hook looked at the command string before it ran and went quiet the moment
# any filter token appeared, so it never fired while one session spent 24% of its context on Bash
# results (measured on a seat). This hook reads the tool result after the fact and speaks only about size.
# It never blocks (exit 0 always) and prints one line, because the line itself costs context.
#
#   MOGUI_BASH_OUTPUT_WARN_CHARS   threshold in characters, default 6000 (about 1.5k tokens)
#
# The result JSON is read into a variable first: a heredoc program on `python3 -` would take
# python's stdin for itself and the piped result would never reach json.load. Measured 2026-09-14
# when the first version passed its own small-result test for exactly that reason.
set -u
PY="${MOGUI_PYTHON:-python3}"
VERDICT="pass"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
RULE="output-size"
TARGET=""
# shellcheck source=../lib/hook-fire-keys.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hook-fire-keys.sh" 2>/dev/null || { hook_keys_capture() { :; }; hook_keys_tail() { :; }; hook_ladder_shadow() { :; }; }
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
  printf '{"ts":%d,"hook":"bash-output-size-warn","event":"PostToolUse","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"%s}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$session_kind")" "$(json_str "$VERDICT")" "$(hook_keys_tail "$RULE" "$TARGET")" >> "$FIRE_LOG" 2>/dev/null || true
  hook_ladder_shadow "bash-output-size-warn" "PostToolUse" "$VERDICT" "$RULE" "$TARGET"
}
trap log_fire EXIT
# The threshold is checked before any stdin read, as before unit 1: a bad setting never waits on a held writer.
THRESH="${MOGUI_BASH_OUTPUT_WARN_CHARS:-6000}"
if ! [[ "$THRESH" =~ ^[0-9]+$ ]]; then
  VERDICT="skip"
  exit 0
fi
hook_keys_capture whole  # the verdict reads the payload, so read it to the end as before
INPUT="${HOOK_PAYLOAD:-}"
[ -n "$INPUT" ] || INPUT=$(cat)
if ! out=$(printf '%s' "$INPUT" | "$PY" -c '
import json, sys
sys.stdout.reconfigure(errors="replace")  # a lone surrogate in the command must not make print() raise
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(2)
if not isinstance(d, dict):
    sys.exit(2)
r = d.get("tool_response")
if isinstance(r, dict):
    text = "".join(str(r.get(k, "")) for k in ("stdout", "stderr", "output", "content")) or json.dumps(r, ensure_ascii=False)
else:
    text = "" if r is None else str(r)
n = len(text)
thresh = int(sys.argv[1])
if n > thresh:
    print(f"[output-size] this Bash result was {n} chars (~{n//4} tokens), over the {thresh}-char line. Next call: ask one question, filter every sub-command, grep instead of cat.")
    ti = d.get("tool_input")
    words = str(ti.get("command", "") if isinstance(ti, dict) else "").split()
    first = words[0] if words else ""
    # VAR=value first word: record a fixed word, never the value (it can be a token).
    first = first.replace(chr(0), "")  # a NUL would make bash warn on stderr when it reads this output
    print(chr(30) + ("env-assignment" if "=" in first else first))
' "$THRESH"); then
  VERDICT="skip"
  exit 0
fi
if [[ "$out" == *$'\x1e'* ]]; then
  TARGET="${out#*$'\x1e'}"
  out="${out%%$'\n'$'\x1e'*}"
fi
[ -n "$out" ] && VERDICT="warn"
[ -n "$out" ] && printf '%s\n' "$out"
exit 0
