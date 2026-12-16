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
DISPATCH_WRAPPER="$HOOK_DIR/../dispatch"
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

# Profile-wide harness settings (master mode only): a write to
# $CLAUDE_CONFIG_DIR/settings.json or ~/.claude/settings.json, compared after
# realpath, is denied with a reason that sends the agent to the owner. Project
# .claude/settings.json and settings.local.json are different paths and pass.
# The hooks reference says only "deny" is enforced in every permission mode,
# including --dangerously-skip-permissions, and does not say a hook "ask"
# prompts there, so this answers "deny". Bash matching reuses the Python
# parser with the settings file(s) as the only guarded roots, so it compares
# resolved path tokens (redirections, cp/sed -i/tee operands, cd, ~) and
# reads such as cat or jq without redirection pass. See
# docs/runbooks/product-path-guard.md "Profile settings.json (master mode)".
settings_json_targets() {
  "$PY" -I -c '
import os
seen = []
config_dir = os.environ.get("CLAUDE_CONFIG_DIR")
candidates = []
if config_dir:
    candidates.append(os.path.join(os.path.expanduser(config_dir), "settings.json"))
candidates.append(os.path.join(os.path.expanduser("~"), ".claude", "settings.json"))
for candidate in candidates:
    real = os.path.realpath(candidate)
    if real not in seen:
        seen.append(real)
        print(real)
'
}

settings_json_deny() {
  local tool_kind="$1" command_class="$2" reason
  if [ "${MOGUI_SETTINGS_JSON_EDIT_OVERRIDE:-0}" = 1 ]; then
    VERDICT="override"
    mg_emit notice product_path_guard pass override "$command_class" guarded "$tool_kind"
    return 0
  fi
  VERDICT="block"
  mg_emit error product_path_guard finding settings_json "$command_class" guarded "$tool_kind"
  reason="This writes the Claude profile settings.json, which changes every session on this machine. Ask the owner in AskUserQuestion first and show the exact change; retry only after the owner approves."
  "$PY" -I -c 'import json,sys; print(json.dumps({"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":sys.argv[1]}}))' "$reason"
  exit 0
}

# Prints "deny" when the command text names a profile settings.json (resolved
# path, ~, $HOME, $CLAUDE_CONFIG_DIR or ${CLAUDE_CONFIG_DIR}, anywhere in the
# text, heredoc and -c/-e bodies included) and is not one read-only shape from
# the allowlist; otherwise "pass". Anything it cannot tell is a deny.
settings_json_unread_target_verdict() {
  "$PY" -I - "$1" "${SETTINGS_TARGET_ARRAY[@]}" <<'PY'
import fnmatch, io, os, re, shlex, sys, tokenize

command, targets = sys.argv[1], sys.argv[2:]
home = os.environ.get("HOME", "")
config_dir = os.environ.get("CLAUDE_CONFIG_DIR", "")
spellings = set(targets)
spellings.update([
    "~/.claude/settings.json", "$HOME/.claude/settings.json", "${HOME}/.claude/settings.json",
    "$CLAUDE_CONFIG_DIR/settings.json", "${CLAUDE_CONFIG_DIR}/settings.json",
])
if home:
    spellings.add(home.rstrip("/") + "/.claude/settings.json")
if config_dir:
    spellings.add(config_dir.rstrip("/") + "/settings.json")
# A name that continues (settings.json.bak, settings.json-old) is another file.
# Quotes are dropped for a second look, so "$CLAUDE_CONFIG_DIR"/settings.json names the target too.
unquoted = command.replace('"', "").replace("'", "")
named = any(
    re.search(re.escape(spelling) + r"(?![\w.-])", candidate)
    for spelling in spellings
    for candidate in (command, unquoted)
)
# The opaque-interpreter fallback widens this to any mention of the file name, for a cd inside the body.
if os.environ.get("SETTINGS_JSON_NAME_ONLY") == "1" and "settings.json" in command:
    named = True

def expand(word):
    for token, value in (("${HOME}", home), ("$HOME", home), ("${CLAUDE_CONFIG_DIR}", config_dir), ("$CLAUDE_CONFIG_DIR", config_dir)):
        if value:
            word = word.replace(token, value)
    return os.path.expanduser(word)

profile_dirs = {os.path.dirname(target) for target in targets}
words = [w for w in re.split(r"[\s;&|<>()=,:]+", unquoted) if w]
GLOB_CHARS = re.compile(r"[*?\[]")
# A cd into the profile directory (any spelling the guard resolves) makes the bare name, or a bare
# glob that can match it, the profile settings.json.
cd_into_profile = any(
    os.path.realpath(expand(match.group(1))) in profile_dirs
    for match in re.finditer(r"(?:^|[\s;&|(])(?:cd|pushd)\s+(?:-[LP]\s+|--\s+)?(\S+?)/*(?=[\s;&|)]|$)", unquoted)
)
bare_words = [w[2:] if w.startswith("./") else w for w in words]
if cd_into_profile and any("/" not in w and fnmatch.fnmatchcase("settings.json", w) for w in bare_words):
    named = True
# A glob that can match the profile settings.json by path (echo x > ~/.claude/set*.json).
candidates = {expand(spelling) for spelling in spellings} | set(targets)
if any(GLOB_CHARS.search(w) and "/" in w and any(fnmatch.fnmatchcase(c, expand(w)) for c in candidates) for w in words):
    named = True

READ_COMMANDS = {"cd", "cat", "head", "tail", "less", "grep", "rg", "jq", "diff", "cmp", "wc", "ls", "stat", "test", "["}
IN_PLACE_FLAG = re.compile(r"^(-[A-Za-z]*i[A-Za-z]*|--in-place.*)$")
PYTHON_MODULES = {"json", "re", "sys", "pathlib", "collections", "itertools"}
PYTHON_WRITE_WORDS = re.compile(
    r"\b(write\w*|dump\w*|replace|rename|remove|unlink|rmtree|copy\w*|move|system|popen|subprocess|"
    r"exec\w*|eval|compile|chmod|chown|truncate|touch|mkdir|symlink|link|utime|fdopen|os|shutil|"
    r"socket|ctypes|getattr|setattr|globals|locals|vars|builtins)\b|__\w+__"
)
READ_ONLY_OPEN = re.compile(r"open\s*\(\s*[^,()]+(,\s*(?:'rb?'|\"rb?\"))?\s*\)")

def has_fstring(body):
    # Token-aware, so f' inside an ordinary string or a comment is not an f-string.
    # A body that does not tokenize cannot be told apart, so it counts as one.
    try:
        for token in tokenize.generate_tokens(io.StringIO(body).readline):
            if token.type == tokenize.STRING and re.match(r"(?i)[rbu]*f", token.string):
                return True
            if tokenize.tok_name.get(token.type) == "FSTRING_START":
                return True
    except (tokenize.TokenError, IndentationError, SyntaxError):
        return True
    return False

def python_body_reads_only(body):
    # The braces of an f-string run code, so the literal-stripping below would hide a write inside one.
    if has_fstring(body):
        return False
    # Words inside string literals (a path such as .../move/...) are data, not calls.
    if PYTHON_WRITE_WORDS.search(re.sub(r"'[^']*'|\"[^\"]*\"", "''", body)):
        return False
    modules = re.findall(r"\bimport\s+([\w., ]+)", body) + re.findall(r"\bfrom\s+(\w+)\s+import\b", body)
    for entry in modules:
        for name in entry.split(","):
            if name.strip().split(".")[0].split(" ")[0] not in PYTHON_MODULES:
                return False
    for match in re.finditer(r"\bopen\s*\(", body):
        call = body[match.start():body.find(")", match.start()) + 1]
        if not READ_ONLY_OPEN.fullmatch(call):
            return False
    return True

def shell_reads_only(text):
    if "\n" in text or "`" in text or "$(" in text:
        return False
    try:
        lexer = shlex.shlex(text, posix=True, punctuation_chars=True)
        lexer.whitespace_split = True
        tokens = list(lexer)
    except ValueError:
        return False
    segment = []
    segments = []
    for token in tokens:
        if token and all(char in "();<>|&" for char in token):
            if token not in {"|", "&&", "||", ";"}:
                return False
            segments.append(segment)
            segment = []
        else:
            segment.append(token)
    segments.append(segment)
    for words in segments:
        if not words or words[0] not in READ_COMMANDS:
            if not (words == [] and segments[-1] is words and len(segments) > 1):
                return False
            continue
        name, args = words[0], words[1:]
        if name == "jq" and any(IN_PLACE_FLAG.match(arg) for arg in args):
            return False
        if name == "rg" and any(arg.split("=")[0] in {"--pre", "--hostname-bin"} for arg in args):
            return False
    return True

def reads_only(text):
    stripped = text.strip()
    inline = re.fullmatch(r"python3?\s+-c\s+(?:'([^']*)'|\"([^\"$`]*)\")", stripped, re.S)
    if inline:
        return python_body_reads_only(inline.group(1) if inline.group(1) is not None else inline.group(2))
    heredoc = re.fullmatch(r"python3?\s+-\s*<<-?\s*(['\"])(\w+)\1\n(.*)\n\2", stripped, re.S)
    if heredoc:
        return python_body_reads_only(heredoc.group(3))
    return shell_reads_only(stripped)

print("deny" if named and not reads_only(command) else "pass")
PY
}

# Only reasons that confirm a write to a guarded root count here; "could not
# decide" reasons (unparseable command, unresolved cd, ...) are not root
# specific and the product pass below already handles them.
settings_json_parse() {  # roots (newline separated) -> parser verdict on stdout
  PRODUCT_ROOTS="$1" WORKER_MODE="" ALLOWLIST="$ALLOWLIST" FAIL_CLOSED="$FAIL_CLOSED" DISPATCH_WRAPPER="$DISPATCH_WRAPPER" run_parser_with_timeout "$PY_GUARD" <<<"$input"
}

# The parser also refuses some commands whatever root it guards (an unknown
# variable in a write operand, an unresolved cd). A control run against a root
# nothing can resolve into tells those apart: a deny counts only when the
# control run admits the same command, so the verdict rests on the settings
# path and on nothing else.
settings_json_bash_check() {
  local result control command_class reason
  # A command that names a target is denied unless the whole command is on the
  # read allowlist. Listing write forms never converged (rsync, perl -pi,
  # node -e, an unexpanded $CLAUDE_CONFIG_DIR, a python heredoc each slipped
  # past), so the question asked here is "is it provably a read".
  # Anything but an explicit pass (an empty answer after a crash) is a deny.
  if [ "$(settings_json_unread_target_verdict "$command")" != pass ]; then
    settings_json_deny bash settings-json
  fi
  result=$(settings_json_parse "$SETTINGS_TARGETS") || return 0
  [[ "$result" == DENY$'\t'* ]] && [[ "$result" != *$'\n'* ]] || return 0
  command_class=${result#*$'\t'}
  command_class=${command_class%%$'\t'*}
  reason=${result#*$'\t'*$'\t'}
  case "$reason" in
    "write-capable argument is not admitted" \
      | "output option target is a write" \
      | "shell redirection is a write" \
      | "failed or unknown cd state can reach a guarded write" \
      | "function git write uses a guarded path")
      control=$(settings_json_parse "/dev/null/settings-json-guard-control") || return 0
      [[ "$control" == ALLOW$'\t'* ]] && settings_json_deny bash "$command_class"
      ;;
    # An opaque interpreter body is not parsed, and the parser refuses one
    # that merely contains a cd, whatever it writes; it counts here only when
    # the command text names settings.json.
    "opaque interpreter command may contain an unparsed write")
      [ "$(SETTINGS_JSON_NAME_ONLY=1 settings_json_unread_target_verdict "$command")" = deny ] && settings_json_deny bash "$command_class"
      ;;
  esac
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
        timeout=0.8 if os.path.basename(parser) == os.environ["EXTRA_PARSER_NAME"] else 6.0,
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

SETTINGS_TARGETS=""
[ -n "$WORKER_ROOT" ] || SETTINGS_TARGETS=$(settings_json_targets 2>/dev/null) || SETTINGS_TARGETS=""
# One path per line; an array keeps a path with a space (the Orca profile
# directory, "Application Support") whole instead of splitting it into words
# that then name the parent directory as if it were settings.json.
SETTINGS_TARGET_ARRAY=()
while IFS= read -r settings_target_line; do
  [ -n "$settings_target_line" ] && SETTINGS_TARGET_ARRAY+=("$settings_target_line")
done <<<"$SETTINGS_TARGETS"

file_path=$(printf '%s' "$input" | "$PY" -I -c 'import json,sys; tool=json.load(sys.stdin)["tool_input"]; print(tool.get("file_path") or tool.get("notebook_path") or "")' 2>/dev/null) || blocked "invalid hook input" ""
if [ -n "$file_path" ]; then
  target=$("$PY" -I -c 'import os,sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$file_path") || blocked "cannot resolve file target" ""
  if [ -n "$SETTINGS_TARGETS" ] && [ "$(is_under_any "$target" "${SETTINGS_TARGET_ARRAY[@]}")" = yes ]; then
    settings_json_deny file file-tool
  fi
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

[ -z "$SETTINGS_TARGETS" ] || settings_json_bash_check

if [ ! -f "$PY_EXTRA" ] || [ ! -r "$PY_EXTRA" ]; then
  blocked "extra parser file missing or unreadable: $PY_EXTRA" "extra" parser_startup
fi

check_extra_verdict() {
  local extra_result="$1" extra_status="$2" extra_reason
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
}

run_extra_pass() {
  local skip_cd="$1" extra_result extra_status
  extra_result=$(PRODUCT_ROOTS="$repos" WORKER_MODE="${WORKER_ROOT:+1}" MOGUI_EXTRA_SKIP_CD="$skip_cd" ALLOWLIST="$ALLOWLIST" FAIL_CLOSED="$FAIL_CLOSED" DISPATCH_WRAPPER="$DISPATCH_WRAPPER" run_parser_with_timeout "$PY_EXTRA" <<<"$input")
  extra_status=$?
  check_extra_verdict "$extra_result" "$extra_status"
}

run_extra_pass 1

result=$(PRODUCT_ROOTS="$repos" WORKER_MODE="${WORKER_ROOT:+1}" ALLOWLIST="$ALLOWLIST" FAIL_CLOSED="$FAIL_CLOSED" DISPATCH_WRAPPER="$DISPATCH_WRAPPER" run_parser_with_timeout "$PY_GUARD" <<<"$input")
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
  run_extra_pass 0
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
