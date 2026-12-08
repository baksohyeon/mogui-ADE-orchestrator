#!/bin/bash
# SessionStart: warn when the tracker does not resolve to the ops repository from the
# workspace root (MASTER-OPERATIONS §7 — this failure is otherwise silent).

PY="${MOGUI_PYTHON:-python3}"; PY_ENCODING="utf-8"
VERDICT="pass"
HOOK_CWD="$PWD"
STATE_ROOT="${MOGUI_STATE_DIR:-${HOME:-$(cd ~ && pwd)}/.mogui}"
if [[ "$STATE_ROOT" != /* ]]; then
  STATE_ROOT="$HOOK_CWD/$STATE_ROOT"
fi
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-$STATE_ROOT/hook-fire-log.jsonl}"
if [[ "$FIRE_LOG" != /* ]]; then
  FIRE_LOG="$HOOK_CWD/$FIRE_LOG"
fi
json_str() {
  local value="${1-}"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=$(printf '%s' "$value" | tr -d '\000-\037\177')
  printf '%s' "$value"
}
derive_session_kind() {
  if [ -n "${ORCA_TASK_ID:-}" ] || [ -n "${ORCA_DISPATCH_ID:-}" ] || [[ "$HOOK_CWD" == *".orca/worktrees"* ]]; then
    printf 'worker'
  elif [ -f "$HOOK_CWD/docs/MASTER-OPERATIONS.md" ]; then
    printf 'master'
  else
    printf 'unknown'
  fi
}
HOOK_SESSION_KIND="$(derive_session_kind)"
log_fire() {
  mkdir -p "$(dirname "$FIRE_LOG")" 2>/dev/null || true
  printf '{"ts":%d,"hook":"tracker-check","event":"SessionStart","cwd":"%s","runtime_hint":"%s","session_kind":"%s","verdict":"%s"}\n' \
    "$(date +%s)" "$(json_str "$HOOK_CWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$HOOK_SESSION_KIND")" "$(json_str "$VERDICT")" >> "$FIRE_LOG" 2>/dev/null || true
}
trap log_fire EXIT

# WORKSPACE_ROOT lets a test point the hook at a scratch tree; the install path is the default.
ROOT_DEFAULT='{{WORKSPACE_ROOT}}'
WORKSPACE_ROOT_PATH="${WORKSPACE_ROOT:-$ROOT_DEFAULT}"
skip() {
  VERDICT="skip"
  printf '[tracker] SKIP: %s\n' "$1"
  exit 0
}
case "$WORKSPACE_ROOT_PATH" in
  /*) ;;
  *)
    skip "WORKSPACE_ROOT is not absolute"
    ;;
esac
if [ ! -d "$WORKSPACE_ROOT_PATH" ]; then
  skip "WORKSPACE_ROOT is not a directory"
fi
if ! cd "$WORKSPACE_ROOT_PATH"; then
  skip "WORKSPACE_ROOT is not accessible"
fi
OPS_BASENAME="$(basename "{{OPS_REPO}}")"
out=$(bd where 2>&1)
case "$out" in
  *"$OPS_BASENAME"/.beads*) echo "[tracker] bd resolves to $OPS_BASENAME/.beads (OK)" ;;
  *) VERDICT="warn"; echo "[tracker] WARNING: bd where did not resolve to the ops repository from the workspace root. First line: $(printf '%s' "$out" | head -1)" ;;
esac
if [ -n "$BEADS_DIR" ] && [ "$BEADS_DIR" != "{{OPS_REPO}}/.beads" ]; then
  VERDICT="warn"
  echo "[tracker] WARNING: BEADS_DIR points outside the workspace ops repo: $BEADS_DIR"
fi

# Boot briefing: one line naming which shipped protections are actually wired. Measured
# 2026-09-14: the previous fixed string called two unwired guards "active" on a peer
# seat while the same boot's self-check listed them as UNWIRED. Wiring is read from the
# settings file; a shipped hook that no command references prints as NOT WIRED. Warn only.
# An install may record a deliberate omission in its instance config with the
# intentionally_unwired_hooks map. Those entries are reported for context without warning.
SUPPRESSIONS="$STATE_ROOT/guard-suppressions.jsonl"
supp=0
if [ -f "$SUPPRESSIONS" ]; then
  supp=$(wc -l "$SUPPRESSIONS" 2>/dev/null | awk '{print $1}')
  supp=${supp:-0}
fi
# Count only ledger rows that name this install's policy path (basename-scoped).
# No bare filename fallback — a shared ledger must not import other installs.
LEDGER="$STATE_ROOT/dispatch-ledger.jsonl"
decisions=0
if [ -f "$LEDGER" ]; then
  decisions=$(grep -cF -- "$OPS_BASENAME/model-tier-policy.json" "$LEDGER" 2>/dev/null || true)
fi
HOOKS_DIR="${MOGUI_HOOKS_DIR:-$(cd "$(dirname "$0")" && pwd)}"
# Seat settings live under the same root that passed the workspace-root gate.
SEAT_ROOT="$WORKSPACE_ROOT_PATH"
SETTINGS="${MOGUI_SETTINGS_FILE:-$SEAT_ROOT/.claude/settings.json}"
# Intentional omissions are install facts. Keep them in the instance config,
# which is separate from the host's settings file.
INSTANCE_CONFIG="${MOGUI_INSTANCE_RUNTIME_CONFIG:-${INSTANCE_RUNTIME_CONFIG:-$(cd "$(dirname "$0")/../.." && pwd)/config/instance-runtime.json}}"
SETTINGS_PARSE_PREFIX="settings wiring parse failed:"
INSTANCE_PARSE_PREFIX="instance config parse failed:"
# Parse settings strictly enough to explain malformed input, then keep the
# inventory below running so a broken settings file cannot hide shipped hooks.
wired_status=0
wired_blob=$(PYTHONIOENCODING="$PY_ENCODING" "$PY" -c '
import json,sys
try:
    try:
        with open(sys.argv[1], encoding="utf-8") as stream:
            data=json.load(stream)
    except FileNotFoundError:
        data={}
    hooks=data.get("hooks", {})
    if not isinstance(hooks, dict):
        raise ValueError("hooks must be an object")
    commands=[]
    for group in hooks.values():
        if not isinstance(group, list):
            raise ValueError("hook groups must be arrays")
        for matcher in group:
            if not isinstance(matcher, dict):
                raise ValueError("hook matcher must be an object")
            entries=matcher.get("hooks", [])
            if not isinstance(entries, list):
                raise ValueError("hook entries must be arrays")
            for entry in entries:
                if not isinstance(entry, dict):
                    raise ValueError("hook entry must be an object")
                command=entry.get("command", "")
                if not isinstance(command, str):
                    raise ValueError("hook command must be a string")
                commands.append(command)
    print("\n".join(commands))
except Exception as exc:
    print(f"{sys.argv[2]} {exc}", file=sys.stderr)
    raise SystemExit(2)' "$SETTINGS" "$SETTINGS_PARSE_PREFIX" 2>&1) || wired_status=$?
if [ "$wired_status" -ne 0 ]; then
  VERDICT="warn"
  if [ "$wired_status" -eq 2 ] && [[ "$wired_blob" == *"$SETTINGS_PARSE_PREFIX"* ]]; then
    echo "[protections] settings config could not be read ($SETTINGS): ${wired_blob:-unknown parser error}"
  else
    echo "[protections] undecided: MOGUI_PYTHON ($PY) failed to execute; hook-wiring check skipped"
    exit 0
  fi
  wired_blob=""
fi
intentional_status=0
intentional_blob=$(PYTHONIOENCODING="$PY_ENCODING" "$PY" -c '
import json,sys
try:
    try:
        with open(sys.argv[1], encoding="utf-8") as stream:
            data=json.load(stream)
    except FileNotFoundError:
        raise SystemExit(0)
    if not isinstance(data, dict):
        raise ValueError("instance config must be an object")
    entries=data.get("intentionally_unwired_hooks")
    if entries is None:
        raise SystemExit(0)
    if not isinstance(entries, dict):
        raise ValueError("intentionally_unwired_hooks must be an object")
    for name, reason in entries.items():
        if not isinstance(name, str) or not isinstance(reason, str):
            continue
        name = name.strip()
        reason = " ".join(reason.split())
        if "/" not in name and reason:
            if not name.endswith(".sh"):
                name += ".sh"
            print(f"{name}\t{reason}")
except SystemExit:
    raise
except Exception as exc:
    print(f"{sys.argv[2]} {exc}", file=sys.stderr)
    raise SystemExit(2)' "$INSTANCE_CONFIG" "$INSTANCE_PARSE_PREFIX" 2>&1) || intentional_status=$?
if [ "$intentional_status" -ne 0 ]; then
  VERDICT="warn"
  if [ "$intentional_status" -eq 2 ] && [[ "$intentional_blob" == *"$INSTANCE_PARSE_PREFIX"* ]]; then
    echo "[protections] instance config could not be read ($INSTANCE_CONFIG): ${intentional_blob:-unknown parser error}"
    intentional_blob=""
  else
    echo "[protections] undecided: MOGUI_PYTHON ($PY) failed to execute; hook-wiring check skipped"
    exit 0
  fi
fi
intentional_reason() {
    local hook_name="$1" entry_name reason
    while IFS=$'\t' read -r entry_name reason; do
      if [ "$entry_name" = "$hook_name" ]; then
        printf '%s' "$reason"
        return 0
      fi
    done <<< "$intentional_blob"
    return 1
}
active=""; unwired=""; by_choice=""
for f in "$HOOKS_DIR"/*.sh; do
  n=$(basename "$f"); [ "$n" = "tracker-check.sh" ] && continue
  # A hook counts as wired only when a command names it as a path token: /<name> followed by a quote, a space, or the end.
  if printf '%s\n' "$wired_blob" | grep -qE "/$(printf '%s' "$n" | sed 's/\./\\./g')([\"' ]|\$)"; then
    active="$active ${n%.sh}"
  elif reason=$(intentional_reason "$n"); then
    by_choice="$by_choice ${n%.sh}: $reason"
  else
    unwired="$unwired ${n%.sh}"
  fi
done
[ -n "$unwired" ] && VERDICT="warn"
details=""
[ -n "$by_choice" ] && details="$details | unwired by choice:$by_choice"
[ -n "$unwired" ] && details="$details | NOT WIRED:$unwired"
echo "[protections] wired:${active:- none} (overrides logged: ${supp:-0}, ops-policy decisions: ${decisions:-0})$details"
