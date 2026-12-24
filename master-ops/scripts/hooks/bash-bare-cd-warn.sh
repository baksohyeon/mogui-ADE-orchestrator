#!/bin/bash
# PreToolUse(Bash) hook: warn when command starts with bare `cd`.
# This hook is warning-only and never blocks execution.

PY="${MOGUI_PYTHON:-python3}"
VERDICT="pass"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
RULE="bare-cd"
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
  mkdir -p "$(dirname "$FIRE_LOG")" 2>/dev/null || return 0
  local session_kind
  session_kind="$(derive_session_kind)"
  printf '{"ts":%d,"hook":"bash-bare-cd-warn","event":"PreToolUse(Bash)","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"%s}\n' \
    "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$session_kind")" "$(json_str "$VERDICT")" "$(hook_keys_tail "$RULE" "$TARGET")" >> "$FIRE_LOG" 2>/dev/null || true
  hook_ladder_shadow "bash-bare-cd-warn" "PreToolUse(Bash)" "$VERDICT" "$RULE" "$TARGET"
}
trap log_fire EXIT
hook_keys_capture whole  # the verdict reads the payload, so read it to the end as before

INPUT="${HOOK_PAYLOAD:-}"
[ -n "$INPUT" ] || INPUT=$(cat)
if ! WARN=$(
  printf '%s' "$INPUT" | "$PY" -c '
import json
import re
import shlex
import sys

# A lone surrogate in the command must not make print() raise and change the output of this hook.
sys.stdout.reconfigure(errors="replace")
try:
    payload = json.load(sys.stdin)
    raw = payload.get("tool_input", {}).get("command", "")
except (ValueError, AttributeError, TypeError):
    # ValueError includes JSONDecodeError; all malformed/shape inputs should stay silent.
    print("skip")
    raise SystemExit(0)

# Some runtimes may encode command as a list of lines.
if isinstance(raw, list):
    command = "\n".join(str(part) for part in raw)
elif isinstance(raw, str):
    command = raw
else:
    command = str(raw or "")

if not command.strip():
    print("pass")
    raise SystemExit(0)

try:
    lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|()")
    lexer.whitespace_split = True
    tokens = list(lexer)
except Exception:
    # Parsing failures should never block or warn.
    print("skip")
    raise SystemExit(0)

first = ""
for token in tokens:
    if token:
        first = token
        break

# Subshell-wrapped calls begin with "("; only bare first-token cd should warn.
if first == "cd":
    rest = tokens[tokens.index(first) + 1:]
    stop = next((i for i, t in enumerate(rest) if t in (";", "&", "&&", "|", "||", "(", ")")), len(rest))
    print("warn")
    target, options_done = "", False
    for t in rest[:stop]:
        if not options_done and t == "--":
            options_done = True
        elif options_done or t == "-" or not t.startswith("-"):
            target = t
            break
    # shlex reads a newline as a space, so a bare cd can pick up the first word of the next line; never log a value
    # (NAME=, NAME+=, NAME[i]= and NAME[i]+= are all assignment words).
    target = target.replace(chr(0), "")  # a NUL would make bash warn on stderr when it reads this output
    print("env-assignment" if re.match(r"[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?=", target) else target)
else:
    print("pass")
'
); then
  VERDICT="warn"
  echo "[bash-bare-cd-warn] MOGUI_PYTHON ($PY) failed to execute; cd detection skipped for this call." >&2
elif [ "${WARN%%$'\n'*}" = "warn" ]; then
  VERDICT="warn"
  case "$WARN" in *$'\n'*) TARGET="${WARN#*$'\n'}" ;; esac
  echo "[bash-bare-cd-warn] first token is bare cd; shell state persists between Bash calls; use git -C <dir>, gh --repo, or an absolute path first; outside a product repository, a subshell (cd <dir> && ...) works too." >&2
elif [ "$WARN" = "skip" ]; then
  VERDICT="skip"
fi

exit 0
