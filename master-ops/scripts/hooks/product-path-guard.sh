#!/bin/bash
# PreToolUse(Edit|Write|NotebookEdit|Bash): product repository guard.
# Bash command parsing is best effort. It blocks observed direct write shapes
# (redirections, known write-capable commands, and selected mutating git
# subcommands) but does not parse opaque script bodies, shell expansions, or
# every command-specific path flag.
# Legacy mode admits opaque interpreter -c commands outside product root, while fail-closed mode denies unallowlisted interpreter commands regardless of cwd.
# Worker mode (MOGUI_WORKER_WRITE_ROOT set to an absolute path, wired by
# dispatch through a per-task --settings file) flips the guarded territory:
# everything outside that one root is guarded, and product_repositories is not
# read. See docs/runbooks/product-path-guard.md "Worker mode".
set -u

PY="${MOGUI_PYTHON:-python3}"
VERDICT="pass"
resolve_hook_path() {
  local source="$1" dir target
  if target=$(readlink -f "$source" 2>/dev/null); then
    printf '%s\n' "$target"
    return 0
  fi
  source=$(cd -P "$(dirname "$source")" && pwd)/$(basename "$source") || return 1
  while [ -L "$source" ]; do
    dir=$(cd -P "$(dirname "$source")" && pwd) || return 1
    target=$(readlink "$source") || return 1
    case "$target" in
      /*) source="$target" ;;
      *) source="$dir/$target" ;;
    esac
  done
  dir=$(cd -P "$(dirname "$source")" && pwd) || return 1
  printf '%s/%s\n' "$dir" "$(basename "$source")"
}

HOOK_PATH=$(resolve_hook_path "$0") || HOOK_PATH="$0"
if [ -n "${MOGUI_INSTANCE_RUNTIME_CONFIG:-}" ]; then
  INSTANCE_RUNTIME_CONFIG="$MOGUI_INSTANCE_RUNTIME_CONFIG"
else
  INSTANCE_RUNTIME_CONFIG="{{OPS_REPO}}/config/instance-runtime.json"
fi
HOOK_DIR=$(cd "$(dirname "$HOOK_PATH")" && pwd)
PY_GUARD="$HOOK_DIR/product_path_guard.py"
PY_EXTRA="$HOOK_DIR/product_path_guard_extra.py"
ALLOWLIST="${MOGUI_PRODUCT_GUARD_ALLOWLIST:-$HOOK_DIR/product-path-guard-readonly-allowlist.txt}"
FIRE_LOG="${MOGUI_HOOK_FIRE_LOG:-${HOME:-$(cd ~ && pwd)}/.mogui/hook-fire-log.jsonl}"
FAIL_CLOSED="${MOGUI_PRODUCT_GUARD_FAIL_CLOSED:-0}"

json_str() {
  local value="${1-}"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=$(printf '%s' "$value" | tr -d '\000-\037\177')
  printf '%s' "$value"
}

mg_emit() {
  local level="$1" event="$2" outcome="$3" reason="$4"
  local command_class="${5:-}" target_scope="${6:-}"
  local tool_kind="${7:-bash}"
  local event_log="${MOGUI_EVENT_LOG:-$HOME/.mogui/event-log.jsonl}"
  EVENT_LOG="$event_log" MG_LEVEL="$level" MG_EVENT="$event" MG_OUTCOME="$outcome" \
    MG_REASON="$reason" MG_COMMAND_CLASS="$command_class" MG_TARGET_SCOPE="$target_scope" MG_TOOL_KIND="$tool_kind" \
    "$PY" -I - <<'PY' 2>/dev/null || true
import json, os, time
path = os.environ["EVENT_LOG"]
record = {
    "ts": int(time.time()), "level": os.environ["MG_LEVEL"],
    "event": os.environ["MG_EVENT"], "component": "tool-impl",
    "session_kind": "worker" if os.environ.get("ORCA_TASK_ID") else "unknown",
    "runtime_hint": os.environ.get("MOGUI_RUNTIME_HINT", "unknown"),
    "outcome": os.environ["MG_OUTCOME"], "evidence": "observed",
    "reason": os.environ["MG_REASON"],
    "command_class": os.environ["MG_COMMAND_CLASS"],
    "target_scope": os.environ["MG_TARGET_SCOPE"],
    "tool_kind": os.environ["MG_TOOL_KIND"],
}
os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
with open(path, "a", encoding="utf-8") as stream:
    stream.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
}

record_fire() {
  mkdir -p "$(dirname "$FIRE_LOG")"
  # A broken MOGUI_PYTHON must not drop this invocation from the fire log
  # silently: a degraded, bash-only line still lands when the python write
  # itself cannot run.
  if ! VERDICT="$VERDICT" "$PY" -I - "$FIRE_LOG" <<'PY' 2>/dev/null
import json, os, sys, time
path = sys.argv[1]
record = {
    "ts": int(time.time()),
    "hook": "product-path-guard",
    "event": "PreToolUse",
    "cwd": os.getcwd(),
    "runtime_hint": os.environ.get("MOGUI_RUNTIME_HINT", "unknown"),
    "session_kind": (
        "worker"
        if (os.environ.get("ORCA_TASK_ID") or os.environ.get("ORCA_DISPATCH_ID") or ".orca/worktrees" in os.getcwd())
        else (
            "master" if os.path.exists(os.path.join(os.getcwd(), "docs", "MASTER-OPERATIONS.md")) else "unknown"
        )
    ),
    "verdict": os.environ.get("VERDICT", "pass"),
    "python": sys.executable,
}
with open(path, "a", encoding="utf-8") as fh:
    fh.write(json.dumps(record, ensure_ascii=False) + "\n")
PY
  then
    printf '{"ts":%d,"hook":"product-path-guard","event":"PreToolUse","cwd":"%s","runtime_hint":"%s","session_kind":"unknown","verdict":"%s","python":"unresolved"}\n' \
      "$(date +%s)" "$(json_str "$PWD")" "$(json_str "${MOGUI_RUNTIME_HINT:-unknown}")" "$(json_str "$VERDICT")" >> "$FIRE_LOG" 2>/dev/null || true
  fi
}

# Preserve the legacy hook-fire schema and coverage signal; decision details go
# exclusively to event-log.jsonl through mg_emit.
trap record_fire EXIT

WORKER_ROOT=""
if [ -n "${MOGUI_WORKER_WRITE_ROOT:-}" ]; then
  case "$MOGUI_WORKER_WRITE_ROOT" in
    /*) WORKER_ROOT=$("$PY" -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$MOGUI_WORKER_WRITE_ROOT") ;;
  esac
  if [ -z "$WORKER_ROOT" ]; then
    VERDICT="block"
    printf '[product-path-guard] BLOCKED: MOGUI_WORKER_WRITE_ROOT must be an absolute path; got %s\n' "$MOGUI_WORKER_WRITE_ROOT" >&2
    exit 2
  fi
  # Worker mode never reads the runtime config, so an unsubstituted path in
  # it (this template checkout) must not block a worker.
  INSTANCE_RUNTIME_CONFIG="unused in worker mode"
fi

ops_repo_token="{""{OPS_REPO}}"
if [[ "$INSTANCE_RUNTIME_CONFIG" == *"$ops_repo_token"* ]]; then
  VERDICT="block"
  printf '[product-path-guard] BLOCKED: unsubstituted %s token in INSTANCE_RUNTIME_CONFIG; set MOGUI_INSTANCE_RUNTIME_CONFIG to a real runtime config path\n' "$ops_repo_token" >&2
  exit 2
fi

load_product_repositories() {
  CONFIG_PATH="$INSTANCE_RUNTIME_CONFIG" "$PY" -I -c '
import json, os, sys
path = os.environ["CONFIG_PATH"]
try:
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
except Exception as exc:
    print(f"configuration missing or unreadable: {path}: {exc}", file=sys.stderr)
    raise SystemExit(1)

def absolute(value, field):
    if not isinstance(value, str) or not value.strip() or not os.path.isabs(os.path.expanduser(value)):
        print(f"configuration malformed: {field} must be an absolute path", file=sys.stderr)
        raise SystemExit(1)
    return os.path.realpath(os.path.expanduser(value))

repos_value = data.get("product_repositories")
repo_value = data.get("product_repo")
if repos_value is not None:
    if not isinstance(repos_value, list) or not repos_value:
        print("configuration malformed: product_repositories must be a non-empty array", file=sys.stderr)
        raise SystemExit(1)
    repos = [absolute(entry, "product_repositories") for entry in repos_value]
    if repo_value is not None:
        if not isinstance(repo_value, str):
            print("configuration malformed: product_repo must be a string or null", file=sys.stderr)
            raise SystemExit(1)
        if repo_value.strip():
            absolute(repo_value, "product_repo")
            print("configuration warning: product_repositories and product_repo are both set; product_repositories wins", file=sys.stderr)
elif repo_value is not None:
    repos = [absolute(repo_value, "product_repo")]
else:
    print("configuration malformed: product_repositories (or product_repo) is required", file=sys.stderr)
    raise SystemExit(1)

for repo in repos:
    print(repo)
'
}

is_under_any() {
  local target="$1"
  shift
  "$PY" -I - "$target" "$@" <<'PY'
import os, sys
target = os.path.realpath(os.path.expanduser(sys.argv[1]))
for root in sys.argv[2:]:
    root = os.path.realpath(os.path.expanduser(root))
    if target == root or target.startswith(root + os.sep):
        print("yes")
        raise SystemExit
print("no")
PY
}

blocked() {
  local reason="$1" command_class="${2:-}" reason_code="${3:-guarded_target}"
  VERDICT="block"
  if [ "$command_class" = "file-tool" ] || [ "$command_class" = "file_tool" ]; then
    mg_emit error product_path_guard finding "$reason_code" "$command_class" guarded file
  else
    mg_emit error product_path_guard finding "$reason_code" "$command_class" guarded bash
  fi
  echo "[product-path-guard] BLOCKED: $reason" >&2
  exit 2
}

run_parser_with_timeout() {
  local parser="$1"
  EXTRA_PARSER_NAME="${PY_EXTRA##*/}" "$PY" -I -c '
import os, subprocess, sys
parser = sys.argv[1]
payload = sys.stdin.buffer.read()
try:
    child = subprocess.run(
        [sys.executable, "-I", parser],
        input=payload,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=0.8 if os.path.basename(parser) == os.environ["EXTRA_PARSER_NAME"] else 6.3,
        check=False,
    )
except subprocess.TimeoutExpired:
    raise SystemExit(124)
sys.stdout.buffer.write(child.stdout)
sys.stderr.buffer.write(child.stderr)
raise SystemExit(child.returncode)
' "$parser"
}

if [ ! -f "$PY_GUARD" ] || [ ! -r "$PY_GUARD" ]; then
  blocked "parser file missing or unreadable: $PY_GUARD" "" parser_startup
fi

input=$(cat)
validation_output=$(printf '%s' "$input" | "$PY" -I -c 'import json,sys; payload=json.load(sys.stdin); tool=payload.get("tool_input") if isinstance(payload, dict) else None; raise SystemExit(0 if isinstance(payload, dict) and isinstance(tool, dict) else 1)' 2>&1)
validation_status=$?
if [ "$validation_status" -eq 126 ] || [ "$validation_status" -eq 127 ]; then
  blocked "MOGUI_PYTHON could not start: ${PY}" "" interpreter_startup
elif [ "$validation_status" -ne 0 ]; then
  blocked "invalid hook input" ""
fi
if [ -n "$WORKER_ROOT" ]; then
  repos="$WORKER_ROOT"
else
  repos=$(load_product_repositories) || blocked "cannot load product_repositories from $INSTANCE_RUNTIME_CONFIG" ""
fi
repo_array=()
while IFS= read -r repo_line; do
  [ -n "$repo_line" ] && repo_array+=("$repo_line")
done <<<"$repos"

file_path=$(printf '%s' "$input" | "$PY" -I -c 'import json,sys; tool=json.load(sys.stdin)["tool_input"]; print(tool.get("file_path") or tool.get("notebook_path") or "")' 2>/dev/null) || blocked "invalid hook input" ""
if [ -n "$file_path" ]; then
  target=$("$PY" -I -c 'import os,sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$file_path") || blocked "cannot resolve file target" ""
  if [ -n "$WORKER_ROOT" ]; then
    [ "$(is_under_any "$target" "$WORKER_ROOT")" = yes ] && { mg_emit info product_path_guard pass file_tool file_tool inside file; exit 0; }
    blocked "$target is outside this worker's write root $WORKER_ROOT; write only inside the worktree" "file-tool" guarded_target
  fi
  containment=""
  if ! containment=$(is_under_any "$target" "${repo_array[@]}"); then
    blocked "cannot determine whether file target is product-repo territory" "file-tool" unresolved_target
  fi
  case "$containment" in
    no) mg_emit info product_path_guard pass file_tool file_tool outside file; exit 0 ;;
    yes) ;;
    *) blocked "cannot determine whether file target is product-repo territory" "file-tool" unresolved_target ;;
  esac
  if [ "${MOGUI_INLINE_EDIT_OVERRIDE:-0}" = 1 ]; then
    VERDICT="override"
    mg_emit notice product_path_guard pass override file_tool guarded file
    exit 0
  fi
  blocked "$target is product-repo territory; dispatch product writes through a contract" "file-tool" guarded_target
fi

command=$(printf '%s' "$input" | "$PY" -I -c 'import json,sys; print(json.load(sys.stdin)["tool_input"].get("command", ""))' 2>/dev/null) || blocked "invalid hook input" ""
[ -n "$command" ] || { mg_emit info product_path_guard pass empty_command; exit 0; }

if [ ! -f "$PY_EXTRA" ] || [ ! -r "$PY_EXTRA" ]; then
  blocked "extra parser file missing or unreadable: $PY_EXTRA" "extra" parser_startup
fi

extra_result=$(PRODUCT_ROOTS="$repos" WORKER_MODE="${WORKER_ROOT:+1}" MOGUI_EXTRA_SKIP_CD=1 ALLOWLIST="$ALLOWLIST" FAIL_CLOSED="$FAIL_CLOSED" DISPATCH_WRAPPER="$HOOK_DIR/../dispatch" run_parser_with_timeout "$PY_EXTRA" <<<"$input")
extra_status=$?
if [ "$extra_status" -ne 0 ]; then
  blocked "cannot safely run extra guard pass" "extra" unresolved_target
fi
if [[ "$extra_result" == *$'\n'* ]] || { [ "$extra_result" != "ABSTAIN" ] && [[ "$extra_result" != DENY\ * ]]; }; then
  blocked "extra guard pass did not return exactly one verdict" "extra" unresolved_target
fi
if [[ "$extra_result" == DENY\ * ]]; then
  extra_reason=${extra_result#DENY }
  [ -n "$extra_reason" ] || blocked "extra guard pass returned an incomplete verdict" "extra" unresolved_target
  blocked "$extra_reason" "extra" guarded_target
fi

result=$(PRODUCT_ROOTS="$repos" WORKER_MODE="${WORKER_ROOT:+1}" ALLOWLIST="$ALLOWLIST" FAIL_CLOSED="$FAIL_CLOSED" DISPATCH_WRAPPER="$HOOK_DIR/../dispatch" run_parser_with_timeout "$PY_GUARD" <<<"$input")
parser_status=$?
if [ "$parser_status" -ne 0 ]; then
  blocked "cannot safely parse Bash command" "" unresolved_target
fi
# Worker mode appends one OUTSIDE<TAB>path line only when the deny rests on a
# path outside the write root, so the denial names that path and no other.
outside_path=""
case "$result" in
  *$'\n'OUTSIDE$'\t'*) outside_path=${result##*$'\n'OUTSIDE$'\t'}; result=${result%%$'\n'OUTSIDE$'\t'*};;
esac
if [[ "$result" == *$'\n'* ]] || [[ "$result" != ALLOW$'\t'* && "$result" != DENY$'\t'* ]]; then
  blocked "parser did not return exactly one verdict" "" unresolved_target
fi
decision=${result%%$'\t'*}
command_class=${result#*$'\t'}
command_class=${command_class%%$'\t'*}
reason=${result#*$'\t'*$'\t'}
if [ "$decision" != ALLOW ] && [ "$decision" != DENY ]; then
  blocked "parser did not return exactly one verdict" "" unresolved_target
fi
if [ "$command_class" = "$result" ] || [ "$reason" = "$result" ] || [ -z "$command_class" ] || [ -z "$reason" ]; then
  blocked "parser returned an incomplete verdict" "$command_class" unresolved_target
fi
if [ "$decision" = ALLOW ]; then
  extra_result=$(PRODUCT_ROOTS="$repos" WORKER_MODE="${WORKER_ROOT:+1}" MOGUI_EXTRA_SKIP_CD=0 ALLOWLIST="$ALLOWLIST" FAIL_CLOSED="$FAIL_CLOSED" DISPATCH_WRAPPER="$HOOK_DIR/../dispatch" run_parser_with_timeout "$PY_EXTRA" <<<"$input")
  extra_status=$?
  if [ "$extra_status" -ne 0 ]; then
    blocked "cannot safely run extra guard pass" "extra" unresolved_target
  fi
  if [[ "$extra_result" == *$'\n'* ]] || { [ "$extra_result" != "ABSTAIN" ] && [[ "$extra_result" != DENY\ * ]]; }; then
    blocked "extra guard pass did not return exactly one verdict" "extra" unresolved_target
  fi
  if [[ "$extra_result" == DENY\ * ]]; then
    extra_reason=${extra_result#DENY }
    [ -n "$extra_reason" ] || blocked "extra guard pass returned an incomplete verdict" "extra" unresolved_target
    blocked "$extra_reason" "extra" guarded_target
  fi
fi
if [ "$decision" = DENY ]; then
  if [ "$reason" = "unparseable command" ] || [ "$reason" = "cd target cannot be resolved" ] || [ "$reason" = "heredoc body expansion" ] || [ "$reason" = "ansi-c quote" ]; then
    blocked "$reason" "$command_class" unresolved_target
  fi
  if [ -n "$WORKER_ROOT" ] && [ -n "$outside_path" ]; then
    reason="$reason: $outside_path is outside this worker's write root $WORKER_ROOT"
  fi
  blocked "$reason" "$command_class" guarded_target
fi
mg_emit info product_path_guard pass read_only_command "$command_class" guarded bash
