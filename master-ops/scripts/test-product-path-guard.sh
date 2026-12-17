#!/bin/bash
# Regression coverage for every product-path guard bypass class.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
HOOK="$ROOT/scripts/hooks/product-path-guard.sh"
PARSER="$ROOT/scripts/hooks/product_path_guard.py"
EXTRA_PARSER="$ROOT/scripts/hooks/product_path_guard_extra.py"
EXTRA_PARSER_NAME=product_path_guard_extra.py
TIMING_GROUP=group_00_timing
DEFAULT_MAX_JOBS=8
TMP_CREATE_FAILED="FAIL: could not create test temporary directory"
# Paths of a group's records, relative to the group's TMP.
FIRE_LOG_REL=logs/fire.jsonl
EVENT_LOG_REL=home/.mogui/event-log.jsonl
# Keep hook subprocesses on the interpreter selected by the caller. Resolving
# the executable before the fixture changes HOME avoids version-manager shims
# trying to install a runtime for each temporary test home.
if [ -z "${MOGUI_PYTHON:-}" ]; then
  MOGUI_PYTHON=$(python3 -c 'import sys; print(sys.executable)')
  export MOGUI_PYTHON
fi
# Bookkeeping starts use the resolved interpreter too: a version-manager shim
# costs about three times as much per start.
python3() { command "$MOGUI_PYTHON" "$@"; }

python3 "$ROOT/scripts/guard-probes/host-resolution.py" "$PARSER" || exit 1

python3 - "$HOOK" <<'PY'
import re
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding="utf-8")
sizes = []
for match in re.finditer(r'\$PY"\s+(?:-I\s+)?-c\s+([\'\"])(.*?)\1', source, re.DOTALL):
    sizes.append(len(match.group(2).encode("utf-8")))
maximum = max(sizes, default=0)
if maximum > 100_000:
    raise SystemExit(f"FAIL: hook -c program is {maximum} bytes, over 100000")
if re.search(r'\$PY"\s+(?!-I(?:\s|$))', source):
    raise SystemExit("FAIL: every embedded Python step must use isolated mode -I")
print(f"PASS: hook -c program size maximum {maximum} bytes")
PY
# The rows run in groups, several at once (see "Scheduler" at the bottom). Each
# group gets its own TMP with these fixtures. Rows that read what an earlier row
# left behind (stderr, the last fire-log line, a file) belong in the same group.
setup_fixtures() {
PRIVATE_FOLDED_SEPARATE=""
TMP_CANONICAL=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$TMP") || {
  echo "FAIL: could not canonicalize test temporary directory" >&2
  exit 1
}
if [ -z "$TMP_CANONICAL" ] || [ ! -d "$TMP_CANONICAL" ]; then
  echo "FAIL: canonical test temporary directory is empty or not a directory" >&2
  exit 1
fi

product="$TMP/workspace/product"
product2="$TMP/workspace/product-two"
# Ends in a digit on purpose: distinguishes a product path whose trailing
# character happens to be a digit from an attached file-descriptor digit.
product_digit="$TMP/workspace/product2"
product_legacy="$TMP/workspace/product-legacy"
# Name carries a space on purpose: a quoted whitespace-tokenization fixture
# needs a root whose own realpath spelling has an internal space.
product_space="$TMP/workspace/product repo"
# Capital S is deliberate: attached env short-option bundles must treat the
# remainder after C as a directory value, not as more option letters.
product_s="$TMP/Support/product"
ops="$TMP/workspace/ops"
workspace="$TMP/workspace"
outside_source="$TMP/source"
outside_target="$TMP/outside"
link="$TMP/workspace/product-link"
mkdir -p "$product" "$product2" "$product_digit" "$product_legacy" "$product_space" "$product_s" "$ops" "$TMP/home" "$TMP/logs"
ALLOWLIST_FILE="$TMP/allowlist.txt"
FAIL_CLOSED_ALLOWLIST="$TMP/fail-closed-allowlist.txt"
printf 'ls\n' >"$FAIL_CLOSED_ALLOWLIST"
ln -s "$product" "$link"
product_real=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$product")
product_space_real=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$product_space")
# HOME is pinned to $TMP/home for every run_bash_hook* call below, so a
# symlink here is what makes ~/product resolve to the product fixture.
ln -s "$product_real" "$TMP/home/product"
printf '{"master_host_runtime":"claude","product_repositories":["%s","%s","%s","%s","%s"]}\n' "$product" "$product2" "$product_digit" "$product_space" "$product_s" >"$TMP/runtime.json"
# Legacy one-entry string form must stay covered by a valid fixture: the
# array fixture above exercises only product_repositories, and the only
# other product_repo fixture (below) is intentionally malformed.
printf '{"master_host_runtime":"claude","product_repo":"%s"}\n' "$product_legacy" >"$TMP/runtime-legacy.json"
NL=$'\n'
LF=$'\n'
SQ="'"
}

# Rows before the first allowlist write in the serial order see no allowlist
# file. A later group starts from the lines written ahead of it.
# Step 1 starts the file; each later step appends. Rows call the step they
# write in the serial order, and seed_allowlist replays the steps before a group.
allowlist_step() {
  case "$1" in
    1) printf 'ls\nrg\n' >"$ALLOWLIST_FILE" ;;
    2) printf 'git apply\ngit checkout\ngit reset\ngit stash\ngit worktree\ncat\nfind\npython3\nsed\n' >>"$ALLOWLIST_FILE" ;;
    3) printf 'touch\n' >>"$ALLOWLIST_FILE" ;;
    4) printf 'grep\n' >>"$ALLOWLIST_FILE" ;;
  esac
}

seed_allowlist() {
  local step=1
  while [ "$step" -le "$1" ]; do
    allowlist_step "$step"
    step=$((step + 1))
  done
}

run_file() {
  local path="$1"
  python3 - "$path" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"file_path": sys.argv[1]}}))
PY
}

run_file_config() {
  local config="$1" path="$2"
  python3 - "$path" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$config" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"file_path": sys.argv[1]}}))
PY
}

run_file_override() {
  local path="$1"
  python3 - "$path" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=1 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"file_path": sys.argv[1]}}))
PY
}

run_bash_mode() {
  local hook="$1"
  local fail_closed="$2"
  local allowlist="$3"
  local command="$4"
  local working_directory="${5:-.}"
  local config="${6:-$TMP/runtime.json}"
  local case_root case_hook hook_dir extra_parser case_extra_parser command_for_case script
  hook_dir=$(dirname "$hook")
  extra_parser="$hook_dir/$EXTRA_PARSER_NAME"
  if [ "$hook" = "$HOOK" ] || [ -f "$hook.parser" ] || [ -f "$hook_dir/product_path_guard.py" ] || [ -f "$hook.extra" ] || [ -f "$extra_parser" ]; then
    # The unmodified hook has no sidecar files, so one copy serves every row.
    if [ "$hook" = "$HOOK" ]; then
      case_root="$TMP/hook-case.main"
    else
      case_root=$(mktemp -d "$TMP/hook-case.XXXXXX") || return 1
    fi
    case_hook="$case_root/scripts/hooks/product-path-guard.sh"
    case_extra_parser="$case_root/scripts/hooks/$EXTRA_PARSER_NAME"
    command_for_case=${command//"$ROOT"/"$case_root"}
    if [ "$hook" != "$HOOK" ] || [ ! -d "$case_root" ]; then
      mkdir -p "$case_root/scripts/hooks" || return 1
      cp "$hook" "$case_hook" || return 1
      if [ -f "$hook.parser" ]; then
        cp "$hook.parser" "$case_root/scripts/hooks/product_path_guard.py" || return 1
      elif [ -f "$hook_dir/product_path_guard.py" ]; then
        cp "$hook_dir/product_path_guard.py" "$case_root/scripts/hooks/product_path_guard.py" || return 1
      fi
      if [ -f "$hook.extra" ]; then
        cp "$hook.extra" "$case_extra_parser" || return 1
      elif [ -f "$extra_parser" ]; then
        cp "$extra_parser" "$case_extra_parser" || return 1
      fi
      for script in dispatch core-dev-sync measure redaction-scan.sh; do
        [ -f "$ROOT/scripts/$script" ] && cp "$ROOT/scripts/$script" "$case_root/scripts/$script" || true
      done
    fi
  else
    case_hook="$hook"
    command_for_case="$command"
  fi
  python3 - "$command_for_case" "$working_directory" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED="$fail_closed" MOGUI_PRODUCT_GUARD_ALLOWLIST="$allowlist" MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$config" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$case_hook" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"command": sys.argv[1], "working_directory": sys.argv[2] if len(sys.argv) > 2 else "."}}))
PY
}

run_bash_direct_hook() {
  local hook="$1"
  local command="$2"
  local event_log="${4:-$TMP/home/.mogui/event-log.jsonl}"
  local fire_log="${5:-$TMP/logs/fire.jsonl}"
  local working_directory="${3:-.}"
  python3 - "$command" "$working_directory" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_PRODUCT_GUARD_ALLOWLIST=/dev/null MOGUI_EVENT_LOG="$event_log" MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$fire_log" "$hook" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"command": sys.argv[1], "working_directory": sys.argv[2] if len(sys.argv) > 2 else "."}}))
PY
}

run_bash() {
  run_bash_mode "$HOOK" 0 /dev/null "$@"
}

run_bash_fail_closed() {
  run_bash_mode "$HOOK" 1 "$FAIL_CLOSED_ALLOWLIST" "$@"
}

# Same shape as run_bash, but against a caller-chosen hook binary; needed by
# the cd-redirection failability check below to re-run one allowed case
# against a mutated copy of the guard.
run_bash_hook() {
  local hook="$1"
  local command="$2"
  local working_directory="${3:-.}"
  run_bash_mode "$hook" 0 /dev/null "$command" "$working_directory"
}

run_bash_hook_config() {
  local hook="$1"
  local config="$2"
  local command="$3"
  local working_directory="${4:-.}"
  run_bash_mode "$hook" 0 /dev/null "$command" "$working_directory" "$config"
}

# Same shape as run_bash_hook, but fail-closed; needed by the cd-redirection-
# into-root failability check below to re-run one denied case against a
# mutated copy of the guard under the mode the bug in question is specific to.
run_bash_hook_strict() {
  local hook="$1"
  local command="$2"
  local working_directory="${3:-.}"
  run_bash_mode "$hook" 1 "$ALLOWLIST_FILE" "$command" "$working_directory"
}

run_bash_strict() {
  run_bash_mode "$HOOK" 1 "$ALLOWLIST_FILE" "$@"
}

run_bash_event_failure() {
  local command="$1"
  local working_directory="${2:-.}"
  python3 - "$command" "$working_directory" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_EVENT_LOG=/dev/null/event-log.jsonl MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"command": sys.argv[1], "working_directory": sys.argv[2] if len(sys.argv) > 2 else "."}}))
PY
}

run_bash_default_config() {
  local command="$1"
  local working_directory="${2:-.}"
  local hook="${3:-$HOOK}"
  python3 - "$command" "$working_directory" <<'PY' 2>/dev/null | HOME="$TMP/home" MOGUI_INSTANCE_RUNTIME_CONFIG= MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$hook" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"command": sys.argv[1], "working_directory": sys.argv[2] if len(sys.argv) > 2 else "."}}))
PY
}

run_raw_payload() {
  local payload="$1"
  local fail_closed="${2:-0}"
  local config="${3:-$TMP/runtime.json}"
  local hook="${4:-$HOOK}"
  printf '%s' "$payload" | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED="$fail_closed" MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$config" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$hook" >/dev/null 2>"$TMP/stderr"
}

expect_blocked() {
  local label="$1" rc
  shift
  local before after
  before=$(fire_count)
  "$@"; rc=$?
  after=$(fire_count)
  [ "$rc" -eq 2 ] || { echo "FAIL: $label rc=$rc" >&2; cat "$TMP/stderr" >&2; exit 1; }
  [ $((after - before)) -eq 1 ] || { echo "FAIL: $label expected exactly one new fire-log record, before=$before after=$after" >&2; exit 1; }
  grep -q BLOCKED "$TMP/stderr" || { echo "FAIL: $label had no BLOCKED" >&2; exit 1; }
  echo "PASS: $label"
}

# The last denial must carry this reason, not a generic fail-safe such as an
# unavailable or timed-out extra parser.
expect_denial_text() {
  grep -qF "BLOCKED: $1" "$TMP/stderr" || { echo "FAIL: denial did not say '$1'" >&2; cat "$TMP/stderr" >&2; exit 1; }
  echo "PASS: denial names: $1"
}

expect_allowed() {
  local label="$1" rc
  shift
  local before after
  before=$(fire_count)
  "$@"; rc=$?
  after=$(fire_count)
  [ "$rc" -eq 0 ] || { echo "FAIL: $label rc=$rc" >&2; cat "$TMP/stderr" >&2; exit 1; }
  [ $((after - before)) -eq 1 ] || { echo "FAIL: $label expected exactly one new fire-log record, before=$before after=$after" >&2; exit 1; }
  echo "PASS: $label"
}

fire_count() {
  if [ -f "$TMP/logs/fire.jsonl" ]; then
    wc -l < "$TMP/logs/fire.jsonl"
  else
    echo 0
  fi
}

# Every record's shape is checked once, in check_logs.
last_verdict() {
  sed -n '$s/.*"verdict": *"\([^"]*\)".*/\1/p' "$TMP/$FIRE_LOG_REL"
}

expect_verdict() {
  local expected="$1" label="$2" got
  got="$(last_verdict 2>/dev/null || true)"
  [ "$got" = "$expected" ] || { echo "FAIL: $label verdict expected $expected got ${got:-<none>}" >&2; exit 1; }
  echo "PASS: $label verdict=$expected"
}

expect_round2_blocked() {
  local label="$1" command="$2"
  expect_blocked "$label-fail-open" run_bash "$command" "$ops"
  expect_verdict block "$label-fail-open"
  expect_blocked "$label-fail-closed" run_bash_fail_closed "$command" "$ops"
  expect_verdict block "$label-fail-closed"
}

expect_round2_allowed() {
  local label="$1" command="$2"
  expect_allowed "$label-fail-open" run_bash "$command" "$ops"
  expect_verdict pass "$label-fail-open"
  expect_allowed "$label-fail-closed" run_bash_fail_closed "$command" "$ops"
  expect_verdict pass "$label-fail-closed"
}

expect_invariant_blocked() {
  local label="$1" variable_command="$2" literal_command="$3"
  local variable_rc literal_rc variable_strict_rc literal_strict_rc
  run_bash "$variable_command" "$ops"; variable_rc=$?
  run_bash "$literal_command" "$ops"; literal_rc=$?
  [ "$variable_rc" -eq "$literal_rc" ] || {
    echo "FAIL: $label fail-open variable rc=$variable_rc literal rc=$literal_rc" >&2
    exit 1
  }
  [ "$variable_rc" -eq 2 ] || {
    echo "FAIL: $label fail-open expected block rc=2 got $variable_rc" >&2
    exit 1
  }
  run_bash_fail_closed "$variable_command" "$ops"; variable_strict_rc=$?
  run_bash_fail_closed "$literal_command" "$ops"; literal_strict_rc=$?
  [ "$variable_strict_rc" -eq "$literal_strict_rc" ] || {
    echo "FAIL: $label fail-closed variable rc=$variable_strict_rc literal rc=$literal_strict_rc" >&2
    exit 1
  }
  [ "$variable_strict_rc" -eq 2 ] || {
    echo "FAIL: $label fail-closed expected block rc=2 got $variable_strict_rc" >&2
    exit 1
  }
  echo "PASS: $label variable and literal forms match in both modes"
}

expect_invalid_input_blocked() {
  local label="$1"
  shift
  expect_blocked "$label" "$@"
  grep -q "invalid hook input" "$TMP/stderr" || { echo "FAIL: $label missing invalid hook input message" >&2; cat "$TMP/stderr" >&2; exit 1; }
  expect_verdict block "$label"
}

expect_composition_matches_bare() {
  local label="$1" composed="$2" bare="$3" composed_rc bare_rc before after composed_stderr bare_stderr
  before=$(fire_count)
  run_bash "$composed" "$ops"; composed_rc=$?
  composed_stderr=$(cat "$TMP/stderr")
  run_bash "$bare" "$ops"; bare_rc=$?
  bare_stderr=$(cat "$TMP/stderr")
  after=$(fire_count)
  [ "$composed_rc" -eq "$bare_rc" ] || {
    echo "FAIL: $label composed rc=$composed_rc bare rc=$bare_rc" >&2
    printf '%s\n%s\n' "$composed_stderr" "$bare_stderr" >&2
    exit 1
  }
  [ "$composed_rc" -eq 2 ] || {
    echo "FAIL: $label expected both forms to block rc=2 got $composed_rc" >&2
    printf '%s\n%s\n' "$composed_stderr" "$bare_stderr" >&2
    exit 1
  }
  [ $((after - before)) -eq 2 ] || {
    echo "FAIL: $label expected two fire-log records, before=$before after=$after" >&2
    exit 1
  }
  grep -q BLOCKED <<<"$composed_stderr" || { echo "FAIL: $label composed form had no BLOCKED" >&2; exit 1; }
  grep -q BLOCKED <<<"$bare_stderr" || { echo "FAIL: $label bare form had no BLOCKED" >&2; exit 1; }
  echo "PASS: $label composed and bare forms both block"
}

worker_env() {
worker_root="$product/.orca/worktrees/worker-one"
mkdir -p "$worker_root"

run_worker() {  # kind(file|bash) value [working_directory]
  python3 - "$1" "$2" "${3:-$worker_root}" <<'PY' | HOME="$TMP/home" MOGUI_WORKER_WRITE_ROOT="$worker_root" MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/missing-runtime.json" MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr"
import json, sys
kind, value, cwd = sys.argv[1:]
tool = {"file_path": value} if kind == "file" else {"command": value}
print(json.dumps({"tool_input": tool, "cwd": cwd}))
PY
}
}

# Rows with a wall-clock bound. The scheduler runs this group alone.
group_00_timing() {
run_timed_hook() {
  local hook="$1" command="$2" working_directory="$3" started finished
  started=$(python3 -c 'import time; print(time.monotonic())')
  run_bash_direct_hook "$hook" "$command" "$working_directory" /dev/null /dev/null
  TIMED_RC=$?
  finished=$(python3 -c 'import time; print(time.monotonic())')
  TIMED_SECONDS=$(python3 - "$started" "$finished" <<'PY'
import sys
print(f"{float(sys.argv[2]) - float(sys.argv[1]):.3f}")
PY
  )
  return "$TIMED_RC"
}

make_timing_case() {
  local label="$1" main_delay="$2" extra_delay="$3" case_root="$TMP/timing-$1" hook_dir hook
  hook_dir="$case_root/scripts/hooks"
  hook="$hook_dir/product-path-guard.sh"
  mkdir -p "$hook_dir"
  cp "$HOOK" "$hook"
  cp "$ROOT/scripts/dispatch" "$case_root/scripts/dispatch"
  printf '%s\n' "import time; time.sleep($main_delay); print(\"ALLOW\\tstub\\tallow\")" >"$hook_dir/product_path_guard.py"
  printf '%s\n' "import time; time.sleep($extra_delay); print(\"ABSTAIN\")" >"$hook_dir/$EXTRA_PARSER_NAME"
  chmod +x "$hook"
  printf '%s\n' "$hook"
}

TIMING_MAIN_HOOK=$(make_timing_case main-timeout 6.2 0.01)
run_timed_hook "$TIMING_MAIN_HOOK" "touch $product/timing-main" "$ops"
timing_main_rc=$?
[ "$timing_main_rc" -eq 2 ] || { echo "FAIL: main parser timeout rc=$timing_main_rc" >&2; exit 1; }

TIMING_EXTRA_HOOK=$(make_timing_case extra-timeout 0.01 0.95)
run_timed_hook "$TIMING_EXTRA_HOOK" "touch $product/timing-extra" "$ops"
timing_extra_rc=$?
[ "$timing_extra_rc" -eq 2 ] || { echo "FAIL: extra parser timeout rc=$timing_extra_rc" >&2; exit 1; }

TIMING_FAST_HOOK=$(make_timing_case fast-path 0 0)
timing_fast_seconds=999
for timing_fast_attempt in 1 2 3; do
  run_timed_hook "$TIMING_FAST_HOOK" "touch $product/timing-fast-$timing_fast_attempt" "$ops"
  timing_fast_rc=$?
  [ "$timing_fast_rc" -eq 0 ] || { echo "FAIL: fast-path timing rc=$timing_fast_rc" >&2; exit 1; }
  if python3 - "$TIMED_SECONDS" "$timing_fast_seconds" <<'PY'
import sys
raise SystemExit(0 if float(sys.argv[1]) < float(sys.argv[2]) else 1)
PY
  then
    timing_fast_seconds="$TIMED_SECONDS"
  fi
done

read_hook_caps() {
  python3 - "$1" <<'PY'
import re
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding="utf-8")
match = re.search(r'timeout=([0-9.]+) if os\.path\.basename\(parser\) == os\.environ\["EXTRA_PARSER_NAME"\] else ([0-9.]+)', source)
if not match:
    raise SystemExit("hook timeout caps not found")
print(match.group(2), match.group(1))
PY
}

TIMING_CAP_BUDGET_SECONDS=7.6

check_timing_budget() {
  local hook="$1" fast_seconds="$2" label="$3" caps main_cap extra_cap cap_total
  caps=$(read_hook_caps "$hook") || {
    echo "FAIL: $label could not read hook timeout caps" >&2
    return 1
  }
  read -r main_cap extra_cap <<<"$caps"
  cap_total=$(python3 - "$main_cap" "$extra_cap" <<'PY'
import sys
print(f"{float(sys.argv[1]) + 2 * float(sys.argv[2]):.3f}")
PY
  )
  python3 - "$label" "$main_cap" "$extra_cap" "$fast_seconds" "$cap_total" "$TIMING_CAP_BUDGET_SECONDS" <<'PY'
import sys

label, main_cap, extra_cap, fast_seconds, cap_total, cap_budget = sys.argv[1:]
if float(cap_total) > float(cap_budget):
    raise SystemExit(f"FAIL: {label} cap total {cap_total}s exceeds {cap_budget}s (main={main_cap}s extra={extra_cap}s)")
print(f"PASS: {label} main={main_cap}s extra={extra_cap}s cap-total={cap_total}s budget={cap_budget}s fast={fast_seconds}s (informational)")
PY
}

check_timing_budget "$HOOK" "$timing_fast_seconds" parser-timeout-budget || exit 1
RAISED_CAP_HOOK="$TMP/product-path-guard-raised-caps.sh"
python3 - "$HOOK" "$RAISED_CAP_HOOK" <<'PY'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = 'timeout=0.8 if os.path.basename(parser) == os.environ["EXTRA_PARSER_NAME"] else 6.0'
replacement = 'timeout=0.9 if os.path.basename(parser) == os.environ["EXTRA_PARSER_NAME"] else 6.15'
if source.count(needle) != 1:
    raise SystemExit("raised-cap mutant anchor not found exactly once")
pathlib.Path(sys.argv[2]).write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
chmod +x "$RAISED_CAP_HOOK"
raised_cap_log="$TMP/raised-cap-mutant.log"
( check_timing_budget "$RAISED_CAP_HOOK" "$timing_fast_seconds" raised-parser-timeout-budget ) >"$raised_cap_log" 2>&1
raised_cap_exit=$?
raised_cap_fail_line=$(grep -m1 '^FAIL:' "$raised_cap_log" || true)
[ "$raised_cap_exit" -eq 1 ] && [ -n "$raised_cap_fail_line" ] || {
  echo "FAIL: raised-cap mutant did not fail timing budget" >&2
  cat "$raised_cap_log" >&2
  exit 1
}
echo "PASS: raised-cap mutant fails timing budget: $raised_cap_fail_line"

deep_nested="date"
for deep_index in $(seq 1 19); do
  deep_nested="printf '%s' \"\$($deep_nested)\""
done
deep_command="printf '%s' \"\$($deep_nested)\""
deep_started=$(python3 -c 'import time; print(time.monotonic_ns())')
expect_allowed command-substitution-depth-20 run_bash "$deep_command" "$ops"
expect_verdict pass command-substitution-depth-20
deep_elapsed_ms=$(python3 - "$deep_started" <<'PY'
import sys, time
print((time.monotonic_ns() - int(sys.argv[1])) // 1_000_000)
PY
)
[ "$deep_elapsed_ms" -lt 2000 ] || { echo "FAIL: command-substitution-depth-20 took ${deep_elapsed_ms}ms" >&2; exit 1; }
echo "PASS: command-substitution-depth-20 timing ${deep_elapsed_ms}ms"
# Rows tied to name resolution and the network route: the scheduler runs this
# group alone, so a loaded machine does not stretch their one-second lookups.
worker_env
this_machine_address=$(python3 -c 'import socket; s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect(("192.0.2.1", 9)); print(s.getsockname()[0])' 2>/dev/null || true)
if [ -n "$this_machine_address" ]; then
  expect_blocked "worker mode: ssh to one of this machine's network addresses" run_worker bash "ssh $this_machine_address cp ./a $ops/x"
else
  echo "SKIP: this-machine-address (no IPv4 route on this runner)"
fi
mdns_domain=local
expect_blocked "worker mode: ssh to two unresolved names is refused" run_worker bash "ssh u@guard-unresolved-a.$mdns_domain true; ssh u@guard-unresolved-b.$mdns_domain true"
unresolved_host=guard-unresolved-c.$mdns_domain
if python3 -c 'import socket, sys, threading; lookup = threading.Thread(target=socket.getaddrinfo, args=(sys.argv[1], 0), daemon=True); lookup.start(); lookup.join(1); sys.exit(0 if lookup.is_alive() else 1)' "$unresolved_host" 2>/dev/null; then
  expect_blocked "worker mode: ssh after a cd that fails, to a name that does not resolve within the extra pass limit" run_worker bash "cd ./missing-dir; ssh u@$unresolved_host true"
else
  echo "SKIP: ssh-after-failed-cd-to-slow-name (the resolver answers $unresolved_host within a second on this runner)"
fi
}

group_01_parser_verdicts() {
# The shared fail-closed runner admits one plain product read. Every
# fail-closed assertion below therefore exercises the parser's verdict instead
# of passing solely because the allowlist rejects all product-touching commands.
expect_allowed fail-closed-product-read-proof run_bash_fail_closed "ls $product" "$ops"
expect_verdict pass fail-closed-product-read-proof

expect_blocked file-path run_file "$product/file.txt"
expect_verdict block file-path
expect_allowed file-path-override run_file_override "$product/file.txt"
expect_verdict override file-path-override
expect_blocked bash-redirection run_bash "echo bad > $product/file.txt"
expect_verdict block bash-redirection
expect_blocked bash-cd-and-write run_bash "cd $product && echo bad > file.txt"
expect_verdict block bash-cd-and-write
expect_blocked bash-cp run_bash "cp /dev/null $product/file.txt"
expect_verdict block bash-cp
expect_blocked bash-mv run_bash "mv $ops/file.txt $product/file.txt"
expect_verdict block bash-mv
expect_blocked bash-tee run_bash "tee $product/file.txt"
expect_verdict block bash-tee
expect_blocked bash-dd-of-equals run_bash "dd if=/dev/null of=$product/file.txt"
expect_verdict block bash-dd-of-equals
expect_blocked bash-opaque-wrapper run_bash "bash -c 'echo bad > $product/file.txt'"
expect_verdict block bash-opaque-wrapper
expect_blocked bash-hidden-relative-wrapper run_bash "sh -c 'cd $product_real && cp /dev/null file.txt'"
expect_verdict block bash-hidden-relative-wrapper
expect_blocked bash-combined-redirection run_bash "echo bad >& $product/file.txt"
expect_verdict block bash-combined-redirection
expect_blocked bash-relative-working-directory run_bash "echo bad > file.txt" "$product"
expect_verdict block bash-relative-working-directory
expect_allowed legacy-python3-c-outside-root run_bash "python3 -c 'print(1)'" "$ops"
expect_verdict pass legacy-python3-c-outside-root
expect_blocked strict-unparseable-input-block run_raw_payload "not json" 1
expect_verdict block strict-unparseable-input-block
expect_invalid_input_blocked strict-json-array-input-block run_raw_payload "[]" 1
expect_invalid_input_blocked strict-json-string-input-block run_raw_payload '"str"' 1
expect_invalid_input_blocked strict-json-null-input-block run_raw_payload "null" 1
expect_invalid_input_blocked strict-tool-input-null-block run_raw_payload '{"tool_input": null}' 1

missing_python_stderr=$(printf '%s' '{"tool_input":{"command":"ls"}}' | MOGUI_PYTHON=/nonexistent/interpreter MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" 2>&1 >/dev/null || true)
printf '%s' "$missing_python_stderr" | grep -q 'MOGUI_PYTHON could not start' || {
  echo "FAIL: missing-python-startup did not identify the interpreter failure" >&2
  exit 1
}
echo "PASS: missing-python-startup is distinct from invalid hook input"

MISSING_PARSER_HOOK="$TMP/product-path-guard-missing-parser.sh"
cp "$HOOK" "$MISSING_PARSER_HOOK"
chmod +x "$MISSING_PARSER_HOOK"
missing_parser_stderr=$(printf '%s' '{"tool_input":{"command":"ls"}}' | MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$MISSING_PARSER_HOOK" 2>&1 >/dev/null || true)
printf '%s' "$missing_parser_stderr" | grep -q 'parser file missing or unreadable' || {
  echo "FAIL: missing-parser-startup did not refuse a missing parser" >&2
  exit 1
}
echo "PASS: missing-parser-startup fails closed"

parser_verdict_mutant() {
  local label="$1" hook_dir="$TMP/parser-mutant-$1" hook command
  hook="$hook_dir/product-path-guard.sh"
  mkdir -p "$hook_dir"
  cp "$HOOK" "$hook"
  chmod +x "$hook"
  case "$label" in
    empty)
      : >"$hook.parser"
      ;;
    truncated)
      python3 - "$PARSER" "$hook.parser" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[2]).write_bytes(pathlib.Path(sys.argv[1]).read_bytes()[:1000])
PY
      ;;
    system-exit-zero)
      printf '%s\n' 'raise SystemExit(0)' >"$hook.parser"
      ;;
    junk-output)
      printf '%s\n' 'print("junk")' >"$hook.parser"
      ;;
    two-verdicts)
      printf '%s\n' 'print("ALLOW\tmutant\tone")' 'print("ALLOW\tmutant\ttwo")' >"$hook.parser"
      ;;
    *)
      echo "FAIL: unknown parser verdict mutant $label" >&2
      exit 1
      ;;
  esac
  command="touch $product/parser-$label"
  expect_blocked "parser-$label-fail-open" run_bash_hook "$hook" "$command" "$ops"
  expect_verdict block "parser-$label-fail-open"
  expect_blocked "parser-$label-fail-closed" run_bash_hook_strict "$hook" "$command" "$ops"
  expect_verdict block "parser-$label-fail-closed"
}

parser_verdict_mutant empty
parser_verdict_mutant truncated
parser_verdict_mutant system-exit-zero
parser_verdict_mutant junk-output
parser_verdict_mutant two-verdicts

write_allow_stub() {
  local path="$1"
  printf '%s\n' 'print("ALLOW\tstub\tallow")' >"$path"
}

write_extra_verdict_stub() {
  local output="$1" path="$2"
  case "$output" in
    empty)
      printf '%s\n' 'import os' 'if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1":' '    print("ABSTAIN")' 'else:' '    print("")' >"$path"
      ;;
    junk)
      printf '%s\n' 'import os' 'print("ABSTAIN" if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1" else "junk")' >"$path"
      ;;
    two-lines)
      printf '%s\n' 'import os' 'print("ABSTAIN" if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1" else "ABSTAIN\nABSTAIN")' >"$path"
      ;;
    deny-no-reason)
      printf '%s\n' 'import os' 'print("ABSTAIN" if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1" else "DENY ")' >"$path"
      ;;
    allow)
      printf '%s\n' 'import os' 'print("ABSTAIN" if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1" else "ALLOW")' >"$path"
      ;;
    trailing-space)
      printf '%s\n' 'import os' 'print("ABSTAIN" if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1" else "ABSTAIN", end=" \n")' >"$path"
      ;;
    exit-3)
      printf '%s\n' 'import os' 'if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1":' '    print("ABSTAIN", flush=True)' 'else:' '    print("ABSTAIN", flush=True)' '    raise SystemExit(3)' >"$path"
      ;;
    crash)
      printf '%s\n' 'import os' 'if os.environ.get("MOGUI_EXTRA_SKIP_CD") == "1":' '    print("ABSTAIN", flush=True)' 'else:' '    print("ABSTAIN", flush=True)' '    raise RuntimeError("stub crash")' >"$path"
      ;;
    *)
      echo "FAIL: unknown extra verdict case $output" >&2
      exit 1
      ;;
  esac
}

EXTRA_VERDICT_OUTPUTS=(empty junk two-lines deny-no-reason allow trailing-space exit-3 crash)

extra_verdict_case() {
  local label="$1" output="$2" hook_dir hook
  hook_dir="$TMP/extra-verdict-$label"
  hook="$hook_dir/product-path-guard.sh"
  mkdir -p "$hook_dir"
  cp "$HOOK" "$hook"
  chmod +x "$hook"
  write_allow_stub "$hook.parser"
  write_extra_verdict_stub "$output" "$hook.extra"
  expect_blocked "extra-verdict-$label" run_bash_hook "$hook" "touch $product/extra-$label" "$ops"
  expect_verdict block "extra-verdict-$label"
  expect_blocked "extra-verdict-$label-fail-closed" run_bash_hook_strict "$hook" "touch $product/extra-$label-strict" "$ops"
  expect_verdict block "extra-verdict-$label-fail-closed"
}

for extra_verdict_output in "${EXTRA_VERDICT_OUTPUTS[@]}"; do
  extra_verdict_case "$extra_verdict_output" "$extra_verdict_output"
done

EXTRA_VERDICT_CONTROL_HOOK="$TMP/extra-verdict-control.sh"
cp "$HOOK" "$EXTRA_VERDICT_CONTROL_HOOK"
chmod +x "$EXTRA_VERDICT_CONTROL_HOOK"
write_allow_stub "$EXTRA_VERDICT_CONTROL_HOOK.parser"
printf '%s\n' 'print("ABSTAIN")' >"$EXTRA_VERDICT_CONTROL_HOOK.extra"
expect_allowed extra-verdict-abstain-control run_bash_hook "$EXTRA_VERDICT_CONTROL_HOOK" "touch $product/extra-control" "$ops"
expect_verdict pass extra-verdict-abstain-control

make_delayed_extra_hook() {
  local hook="$1" source="$2" extra="$3"
  [ -e "$hook" ] || cp "$HOOK" "$hook"
  chmod +x "$hook"
  write_allow_stub "$hook.parser"
  python3 - "$source" "$extra" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
needle = "_budget_candidate = bool(re.search("
replacement = "time.sleep(0.9)\n\n_budget_candidate = bool(re.search("
if source.count(needle) != 1:
    raise SystemExit("pre-classification timeout delay anchor not found exactly once")
Path(sys.argv[2]).write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
}

EXTRA_PRECLASSIFICATION_TIMEOUT_HOOK="$TMP/extra-preclassification-timeout.sh"
make_delayed_extra_hook "$EXTRA_PRECLASSIFICATION_TIMEOUT_HOOK" "$ROOT/scripts/hooks/$EXTRA_PARSER_NAME" "$EXTRA_PRECLASSIFICATION_TIMEOUT_HOOK.extra"
expect_blocked extra-timeout-before-classification run_bash_hook "$EXTRA_PRECLASSIFICATION_TIMEOUT_HOOK" "touch $product/extra-timeout-before-classification" "$ops"
expect_verdict block extra-timeout-before-classification

private_folded_fixture_is_safe() {
  local candidate="$1"
  if [ -z "$candidate" ]; then
    echo "FAIL: private-folded fixture path is empty" >&2
    return 1
  fi
  if [ ! -d "$candidate" ]; then
    echo "FAIL: private-folded fixture path is not a directory: $candidate" >&2
    return 1
  fi
  case "$candidate/" in
    "$TMP_CANONICAL"/*)
      return 0
      ;;
    *)
      echo "FAIL: private-folded fixture path is outside the test temporary directory: $candidate" >&2
      return 1
      ;;
  esac
}

expect_private_folded_fixture_rejection() {
  if private_folded_fixture_is_safe "" >/dev/null 2>&1; then
    echo "FAIL: private-folded fixture accepted an empty path" >&2
    exit 1
  fi
  if private_folded_fixture_is_safe "$ROOT" >/dev/null 2>&1; then
    echo "FAIL: private-folded fixture accepted a path outside the test temporary directory" >&2
    exit 1
  fi
  echo "PASS: private-folded fixture rejects empty and out-of-root paths"
}

expect_private_folded_fixture_rejection

# The configured root is "/private" + a real directory D, so its folded spelling
# is D itself: a separate directory that is not the root (template #449 item 2).
private_folded_candidate=$(mktemp -d "$TMP/private-folded.XXXXXX") || {
  echo "FAIL: private-folded fixture directory creation failed" >&2
  exit 1
}
# Canonicalize D so the configured root "/private" + D folds back to D;
# this test directory remains separate from the root and is not its realpath alias.
private_folded_canonical=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$private_folded_candidate") || {
  echo "FAIL: private-folded fixture canonicalization failed" >&2
  exit 1
}
if ! private_folded_fixture_is_safe "$private_folded_canonical"; then
  exit 1
fi
PRIVATE_FOLDED_SEPARATE="$private_folded_canonical"
PRIVATE_ROOT_TARGET="/private$PRIVATE_FOLDED_SEPARATE"
PRIVATE_FOLDED_RUNTIME_CONFIG="$TMP/runtime-private-folded.json"
printf '{"product_repositories":["%s"]}\n' "$PRIVATE_ROOT_TARGET" >"$PRIVATE_FOLDED_RUNTIME_CONFIG"
PRIVATE_FOLDED_COMMAND='touch "'$PRIVATE_FOLDED_SEPARATE'/$UNSET"'
expect_allowed private-folded-separate-directory run_bash_hook_config "$HOOK" "$PRIVATE_FOLDED_RUNTIME_CONFIG" "$PRIVATE_FOLDED_COMMAND" "$TMP"
expect_verdict pass private-folded-separate-directory
expect_blocked leading-expansion-before-root run_bash_hook "$HOOK" 'touch "$p'"$product"'/leading-expansion"' "$ops"
expect_verdict block leading-expansion-before-root
expect_blocked expansion-before-root-with-suffix run_bash_hook "$HOOK" 'touch $p'"$product"'x/y' "$ops"
expect_verdict block expansion-before-root-with-suffix

WINDOWS_SIGNAL_HOOK="$TMP/windows-signal-timer-absent.sh"
cp "$HOOK" "$WINDOWS_SIGNAL_HOOK"
chmod +x "$WINDOWS_SIGNAL_HOOK"
write_allow_stub "$WINDOWS_SIGNAL_HOOK.parser"
python3 - "$EXTRA_PARSER" "$WINDOWS_SIGNAL_HOOK.extra" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
needle = "import signal\n"
replacement = (
    "import signal\n"
    "for _name in (\"SIGALRM\", \"ITIMER_REAL\"):\n"
    "    if hasattr(signal, _name):\n"
    "        delattr(signal, _name)\n"
)
if source.count(needle) != 1:
    raise SystemExit("windows timer mutant anchor not found exactly once")
Path(sys.argv[2]).write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
expect_allowed windows-signal-timer-absent run_bash_hook "$WINDOWS_SIGNAL_HOOK" "touch $product/windows-signal-timer-absent" "$ops"
expect_verdict pass windows-signal-timer-absent

EXTRA_VERDICT_MUTANT_HOOK="$TMP/extra-verdict-loosened-mutant.sh"
python3 - "$HOOK" "$EXTRA_VERDICT_MUTANT_HOOK" <<'PY'
import pathlib
import re
import shutil
import sys

source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
pattern = re.compile(r"check_extra_verdict\(\) \{.*?\n\}\n\nrun_extra_pass", re.DOTALL)
replacement = "check_extra_verdict() {\n  :\n}\n\nrun_extra_pass"
mutated, count = pattern.subn(replacement, source, count=1)
if count != 1:
    raise SystemExit("extra verdict mutant anchor not found exactly once")
pathlib.Path(sys.argv[2]).write_text(mutated, encoding="utf-8")
PY
chmod +x "$EXTRA_VERDICT_MUTANT_HOOK"
if [ ! -s "$EXTRA_VERDICT_MUTANT_HOOK" ] || cmp -s "$HOOK" "$EXTRA_VERDICT_MUTANT_HOOK"; then
  echo "FAIL: extra verdict mutant build did not produce a changed hook" >&2
  exit 1
fi
write_allow_stub "$EXTRA_VERDICT_MUTANT_HOOK.parser"
for extra_verdict_output in "${EXTRA_VERDICT_OUTPUTS[@]}"; do
  write_extra_verdict_stub "$extra_verdict_output" "$EXTRA_VERDICT_MUTANT_HOOK.extra"
  run_bash_hook "$EXTRA_VERDICT_MUTANT_HOOK" "touch $product/extra-$extra_verdict_output-mutant-admitted" "$ops"
  extra_verdict_mutant_admit_rc=$?
  [ "$extra_verdict_mutant_admit_rc" -eq 0 ] || {
    echo "FAIL: extra-verdict-$extra_verdict_output mutant did not admit bad output rc=$extra_verdict_mutant_admit_rc" >&2
    exit 1
  }
  (
    expect_blocked "extra-verdict-$extra_verdict_output-mutant" run_bash_hook "$EXTRA_VERDICT_MUTANT_HOOK" "touch $product/extra-$extra_verdict_output-mutant" "$ops"
  ) >/dev/null 2>&1
  extra_verdict_mutant_exit=$?
  [ "$extra_verdict_mutant_exit" -eq 1 ] || {
    echo "FAIL: extra-verdict-$extra_verdict_output mutant exit expected 1 got $extra_verdict_mutant_exit" >&2
    exit 1
  }
  echo "PASS: extra-verdict-$extra_verdict_output fails on loosened verdict mutant (exit 1)"
done

STATUS_MUTANT_HOOK="$TMP/product-path-guard-status-mutant.sh"
python3 - "$HOOK" "$STATUS_MUTANT_HOOK" <<'PY'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = '  if [ "$extra_status" -ne 0 ]; then'
if source.count(needle) != 1:
    raise SystemExit("status mutant anchor not found exactly once")
mutated = source.replace(needle, "  if false; then", 1)
pathlib.Path(sys.argv[2]).write_text(mutated, encoding="utf-8")
PY
chmod +x "$STATUS_MUTANT_HOOK"
write_allow_stub "$STATUS_MUTANT_HOOK.parser"
for extra_verdict_output in exit-3 crash; do
  write_extra_verdict_stub "$extra_verdict_output" "$STATUS_MUTANT_HOOK.extra"
  run_bash_hook "$STATUS_MUTANT_HOOK" "touch $product/extra-status-$extra_verdict_output" "$ops"
  status_mutant_admit_rc=$?
  [ "$status_mutant_admit_rc" -eq 0 ] || {
    echo "FAIL: status mutant did not admit $extra_verdict_output output rc=$status_mutant_admit_rc" >&2
    exit 1
  }
  status_mutant_log="$TMP/status-mutant-$extra_verdict_output.log"
  (
    expect_blocked "extra-status-$extra_verdict_output-mutant" run_bash_hook "$STATUS_MUTANT_HOOK" "touch $product/extra-status-$extra_verdict_output-caught" "$ops"
  ) >"$status_mutant_log" 2>&1
  status_mutant_exit=$?
  status_mutant_fail_line=$(grep -m1 '^FAIL:' "$status_mutant_log" || true)
  [ "$status_mutant_exit" -eq 1 ] && [ -n "$status_mutant_fail_line" ] || {
    echo "FAIL: status mutant did not fail $extra_verdict_output row" >&2
    cat "$status_mutant_log" >&2
    exit 1
  }
  echo "PASS: status mutant fails $extra_verdict_output row: $status_mutant_fail_line"
done
}

group_02_legacy() {
SYMLINK_HOOK_DIR="$TMP/symlink-hook"
SYMLINK_HOOK="$SYMLINK_HOOK_DIR/product-path-guard.sh"
mkdir -p "$SYMLINK_HOOK_DIR"
ln -s "$HOOK" "$SYMLINK_HOOK"
expect_blocked symlinked-hook-resolves-target run_bash_direct_hook "$SYMLINK_HOOK" "touch $product/symlinked-hook" "$ops"
expect_verdict block symlinked-hook-resolves-target

# A sidecar parser must never remain visible to a later hook case. The first
# invocation uses a parser next to its hook, while the second has no parser at
# all and must still report parser_startup.
STALE_PARSER_HOOK_DIR="$TMP/stale-parser-hook"
STALE_PARSER_HOOK="$STALE_PARSER_HOOK_DIR/product-path-guard.sh"
MISSING_AFTER_STALE_HOOK_DIR="$TMP/missing-after-stale-hook"
MISSING_AFTER_STALE_HOOK="$MISSING_AFTER_STALE_HOOK_DIR/product-path-guard.sh"
mkdir -p "$STALE_PARSER_HOOK_DIR" "$MISSING_AFTER_STALE_HOOK_DIR"
cp "$HOOK" "$STALE_PARSER_HOOK"
printf '%s\n' 'print("DENY\tstale-parser\tstale parser")' >"$STALE_PARSER_HOOK.parser"
cp "$HOOK" "$MISSING_AFTER_STALE_HOOK"
expect_blocked stale-parser-sidecar run_bash_hook "$STALE_PARSER_HOOK" "touch $product/stale-parser" "$ops"
expect_verdict block stale-parser-sidecar
expect_blocked missing-parser-after-sidecar run_bash_hook "$MISSING_AFTER_STALE_HOOK" "touch $product/missing-after-stale" "$ops"
expect_verdict block missing-parser-after-sidecar
grep -q 'parser file missing or unreadable' "$TMP/stderr" || {
  echo "FAIL: missing-parser-after-sidecar did not report parser_startup" >&2
  exit 1
}

printf '%s\n' 'def load(stream):' '    return {"tool_input": {"command": ""}}' >"$ops/json.py"
printf '%s\n' 'raise RuntimeError("cwd re.py must not be imported")' >"$ops/re.py"
planted_module_payload=$(printf '{"tool_input":{"command":"touch %s/planted-module","working_directory":"%s"}}' "$product" "$ops")
saved_pythonpath="${PYTHONPATH-}"
export PYTHONPATH="$ops"
expect_blocked planted-json-and-re-fail-open run_raw_payload "$planted_module_payload" 0
expect_blocked planted-json-and-re-fail-closed run_raw_payload "$planted_module_payload" 1
if [ -n "$saved_pythonpath" ]; then
  export PYTHONPATH="$saved_pythonpath"
else
  unset PYTHONPATH
fi
expect_verdict block planted-json-and-re-fail-open
expect_verdict block planted-json-and-re-fail-closed

MUTANT_HOOK="$TMP/product-path-guard-mutant.sh"
python3 - "$HOOK" "$MUTANT_HOOK" <<'PY'
import pathlib, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = (
    "validation_output=$(printf '%s' \"$input\" | \"$PY\" -I -c 'import json,sys; "
    "payload=json.load(sys.stdin); tool=payload.get(\"tool_input\") if isinstance(payload, dict) else None; "
    "raise SystemExit(0 if isinstance(payload, dict) and isinstance(tool, dict) else 1)' 2>&1)"
)
replacement = (
    "validation_output=$(printf '%s' \"$input\" | \"$PY\" -I -c 'import json,sys; json.load(sys.stdin); "
    "raise SystemExit(0)' 2>&1)"
)
if needle not in source:
    raise SystemExit("mutant patch anchor not found")
pathlib.Path(sys.argv[2]).write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
if [ ! -f "$MUTANT_HOOK" ] || cmp -s "$HOOK" "$MUTANT_HOOK"; then
  echo "FAIL: mutant not generated" >&2
  exit 1
fi
chmod +x "$MUTANT_HOOK"

(
  expect_invalid_input_blocked failability-invalid-shape-load-order run_raw_payload "[]" 1 "$TMP/missing.json" "$MUTANT_HOOK"
) >/dev/null 2>&1
mutant_exit=$?
(
  expect_invalid_input_blocked failability-invalid-shape-load-order run_raw_payload "[]" 1 "$TMP/missing.json" "$HOOK"
)
restored_exit=$?
[ "$mutant_exit" -eq 1 ] || { echo "FAIL: failability mutant exit expected 1 got $mutant_exit" >&2; exit 1; }
[ "$restored_exit" -eq 0 ] || { echo "FAIL: failability restored exit expected 0 got $restored_exit" >&2; exit 1; }
echo "PASS: failability mutant exit code $mutant_exit"
echo "PASS: failability restored exit code $restored_exit"

expect_allowed legacy-bash-c-outside-root run_bash "bash -c 'echo ok'" "$ops"
expect_verdict pass legacy-bash-c-outside-root
expect_allowed legacy-python3-plain-arg-in-root-is-read run_bash "python3 $product_real/probe.py" "$ops"
expect_verdict pass legacy-python3-plain-arg-in-root-is-read
expect_blocked legacy-bash-c-relative-cd-into-root run_bash "bash -c 'cd ../product && cp /dev/null x.txt'" "$ops"
expect_verdict block legacy-bash-c-relative-cd-into-root
expect_blocked legacy-bash-c-relative-redirect-into-root run_bash "bash -c 'echo bad > ../product/x.txt'" "$ops"
expect_verdict block legacy-bash-c-relative-redirect-into-root
expect_blocked legacy-bash-c-relative-clobber-redirect-into-root run_bash "bash -c 'echo bad >| ../product/x2.txt'" "$ops"
expect_verdict block legacy-bash-c-relative-clobber-redirect-into-root
expect_blocked legacy-python3-c-inside-root run_bash "python3 -c 'print(1)'" "$product"
expect_verdict block legacy-python3-c-inside-root
expect_blocked strict-python3-c-outside-root run_bash_strict "python3 -c 'print(1)'" "$ops"
expect_verdict block strict-python3-c-outside-root
expect_allowed legacy-python3-c-redirection-outside-root run_bash "python3 -c 'print(1)' > /tmp/guard-probe.txt" "$ops"
expect_verdict pass legacy-python3-c-redirection-outside-root
expect_allowed legacy-read-only run_bash "ls" "$product"
expect_verdict pass legacy-read-only
allowlist_step 1
expect_allowed measured-read-only run_bash_strict "ls" "$product"
expect_verdict pass measured-read-only
expect_blocked strict-unmeasured-read-only run_bash_strict "cat" "$product"
expect_verdict block strict-unmeasured-read-only
expect_blocked strict-write-capable-argument run_bash_strict "find . -exec touch file.txt \\;" "$product"
expect_verdict block strict-write-capable-argument
expect_allowed strict-read-search-flag run_bash_strict "rg -i needle" "$product"
expect_verdict pass strict-read-search-flag
allowlist_step 2
expect_allowed strict-allowlisted-git-apply-check run_bash_strict "git -C $product apply --check patch.diff"
expect_verdict pass strict-allowlisted-git-apply-check
expect_blocked strict-apply-double-dash-check-bypass run_bash_strict "git -C $product apply -- --check"
expect_verdict block strict-apply-double-dash-check-bypass
expect_allowed strict-allowlisted-git-worktree-list run_bash_strict "git -C $product worktree list"
expect_verdict pass strict-allowlisted-git-worktree-list
expect_blocked strict-stash-message-list-bypass run_bash_strict "git -C $product stash --message list"
expect_verdict block strict-stash-message-list-bypass
expect_blocked strict-stash-show-output-flag run_bash_strict "git -C $product stash show --output result.patch"
expect_verdict block strict-stash-show-output-flag
expect_blocked strict-stash-show-output-equals run_bash_strict "git -C $product stash show --output=result.patch"
expect_verdict block strict-stash-show-output-equals
expect_blocked strict-git-dir-product-metadata-bypass run_bash_strict "git --git-dir=$product/.git --work-tree=$ops checkout -- ."
expect_verdict block strict-git-dir-product-metadata-bypass
expect_blocked git-remote-mutation run_bash "git -C $product remote set-url origin https://example.invalid/repo"
expect_verdict block git-remote-mutation
expect_blocked git-diff-output run_bash "git -C $product diff --output=result.txt"
expect_verdict block git-diff-output
expect_blocked strict-git-reset-hard run_bash_strict "git -C $product reset --hard"
expect_verdict block strict-git-reset-hard
expect_blocked sed-relative-product-target run_bash "sed -i $product/file.txt"
expect_verdict block sed-relative-product-target
expect_allowed git-push-public-readonly run_bash "git -C $product push public" "$ops"
expect_verdict pass git-push-public-readonly
expect_blocked git-push-public-delete-main run_bash "git -C $product push public --delete main" "$ops"
expect_verdict block git-push-public-delete-main
expect_blocked git-push-public-force-main run_bash "git -C $product push public +HEAD:main --force" "$ops"
expect_verdict block git-push-public-force-main
expect_blocked git-push-origin-delete-main run_bash "git -C $product push origin --delete main" "$ops"
expect_verdict block git-push-origin-delete-main
expect_blocked git-push-origin-force-main run_bash "git -C $product push origin +HEAD:main --force" "$ops"
expect_verdict block git-push-origin-force-main
expect_blocked git-push-origin-branch run_bash "git -C $product push origin feat/x" "$ops"
expect_verdict block git-push-origin-branch
expect_allowed git-remote-show-argument run_bash "git -C $product remote show add"
expect_verdict pass git-remote-show-argument
expect_allowed git-blame-is-measured-reader run_bash "git -C $product blame file.txt"
expect_verdict pass git-blame-is-measured-reader
expect_allowed git-worktree-list-is-measured-reader run_bash "git -C $product worktree list"
expect_verdict pass git-worktree-list-is-measured-reader
}

group_03_shell_forms() {
seed_allowlist 2
expect_round2_blocked git-worktree-add-is-still-a-write "git -C $product worktree add $ops/worktree-add"
expect_allowed git-fetch-is-measured-reader run_bash "git -C $product fetch"
expect_verdict pass git-fetch-is-measured-reader
expect_allowed git-branch-show-current-is-measured-reader run_bash "git -C $product branch --show-current"
expect_verdict pass git-branch-show-current-is-measured-reader
expect_blocked git-branch-create-is-still-a-write run_bash "git -C $product branch newbranch"
expect_verdict block git-branch-create-is-still-a-write
expect_blocked find-exec-shell-wrapper run_bash "find . -exec sh -c 'touch $product/nested.txt' \\;" "$ops"
expect_verdict block find-exec-shell-wrapper
expect_round2_blocked function-body-redirection "f(){ echo x > $product/a; }; f"
expect_round2_blocked function-body-rm "f() { rm -rf $product/a; }; f"
expect_round2_blocked function-keyword-body-touch "function f { touch $product/a; }; f"
expect_round2_blocked function-body-definition-only "f(){ touch $product/a; }"
expect_round2_blocked function-body-nested-call "f(){ touch $product/a; }; g(){ f; }; g"
expect_round2_allowed function-readonly-body-product-path "f(){ git -C $product log -1; }; f"
expect_round2_blocked function-body-command-substitution "f(){ echo \$(touch $product/function-substitution.txt); }; f"
expect_round2_blocked function-body-assignment-substitution-definition "f(){ x=\$(touch $product/function-assignment-definition.txt); }"
expect_round2_blocked function-body-assignment-substitution-call "f(){ x=\$(touch $product/function-assignment-call.txt); }; f"
expect_round2_blocked function-body-local-assignment-substitution "f(){ local x=\$(touch $product/function-local-assignment.txt); }; f"
expect_round2_blocked function-body-export-assignment-substitution "f(){ export x=\$(touch $product/function-export-assignment.txt); }; f"
expect_round2_blocked function-body-chained-assignment-substitution "f(){ x=\$(touch $product/function-chained-assignment.txt) y=1; }; f"
expect_round2_allowed function-body-assignment-readonly-substitution "f(){ x=\$(date); }; f"
expect_round2_blocked function-body-git-dir-commit "f(){ GIT_DIR=$product/.git git commit --allow-empty -m x; }; f"
expect_round2_blocked function-body-git-dir-reset "f(){ GIT_DIR=$product/.git git reset --hard; }; f"
expect_round2_blocked function-body-git-work-tree-checkout "f(){ GIT_WORK_TREE=$product git -C /tmp checkout .; }; f"
expect_round2_blocked function-body-git-dir-tag "f(){ GIT_DIR=$product/.git git tag x; }; f"
expect_round2_allowed function-body-git-dir-log "f(){ GIT_DIR=$product/.git git log; }; f"
expect_round2_blocked function-body-git-dir-push "f(){ GIT_DIR=$product/.git git push origin HEAD; }; f"
expect_round2_blocked function-body-git-dir-stash "f(){ GIT_DIR=$product/.git git stash; }; f"
expect_round2_blocked function-body-git-dir-branch-delete "f(){ GIT_DIR=$product/.git git branch -D x; }; f"
expect_round2_blocked function-body-git-dir-unexpanded-variable "repo=$product; f(){ GIT_DIR=\$repo/.git git commit --allow-empty -m x; }; f"
expect_round2_blocked function-body-git-dir-unexpanded-braced-variable "repo=$product; f(){ GIT_DIR=\${repo}/.git git commit --allow-empty -m x; }; f"
expect_round2_blocked function-body-git-index-file-add "f(){ GIT_INDEX_FILE=$product/index git add x; }; f"
expect_round2_blocked function-shadowing-plain-path "ls() { rm \"\$@\"; }; ls $product/x"
expect_round2_blocked function-shadowing "ls() { rm \"\$@\"; }; ls <$product/x"
expect_round2_blocked function-keyword-shadowing "function ls { rm \"\$@\"; }; ls <$product/x"
expect_round2_blocked function-unanalysable-body "ls() { unknown_command; }; ls <$product/x"
expect_allowed function-readonly-body run_bash "function ls { cat \"\$@\"; }; ls <$product/x" "$ops"
expect_round2_blocked find-delete-action "find $product -name x -delete"
expect_round2_blocked find-fls-write "find $product -fls $product/find-fls.out"
expect_round2_blocked find-xargs-write "find $product | xargs touch"
expect_allowed find-name-value-fail-open run_bash "find $product -name \"-delete\" -print" "$ops"
expect_verdict pass find-name-value-fail-open
expect_blocked find-name-value-fail-closed run_bash_fail_closed "find $product -name \"-delete\" -print" "$ops"
expect_verdict block find-name-value-fail-closed
expect_allowed find-read-only-action run_bash "find $product -name x" "$ops"
expect_allowed find-xargs-read-only run_bash "find $product | xargs ls" "$ops"
expect_round2_blocked git-dir-earlier-segment "GIT_DIR=$product/.git; git tag v"
expect_round2_blocked export-git-dir-earlier-segment "export GIT_DIR=$product/.git; git tag v"
expect_round2_blocked git-index-file-earlier-segment "GIT_INDEX_FILE=$product/i; git add x"
expect_round2_blocked top-level-git-dir-commit "GIT_DIR=$product/.git git commit --allow-empty -m x"
expect_round2_blocked top-level-git-dir-reset "GIT_DIR=$product/.git git reset --hard"
expect_round2_blocked top-level-git-work-tree-checkout "GIT_WORK_TREE=$product git -C /tmp checkout ."
expect_round2_blocked top-level-git-dir-push "GIT_DIR=$product/.git git push origin HEAD"
expect_round2_blocked top-level-git-dir-stash "GIT_DIR=$product/.git git stash"
expect_round2_blocked top-level-git-dir-branch-delete "GIT_DIR=$product/.git git branch -D x"
expect_round2_blocked top-level-git-index-file-add "GIT_INDEX_FILE=$product/index git add x"
expect_allowed python3-nonshell-substitution-fail-open run_bash "python3 -c 'print(\"\$(date\")'" "$ops"
expect_verdict pass python3-nonshell-substitution-fail-open
expect_blocked python3-nonshell-substitution-fail-closed run_bash_fail_closed "python3 -c 'print(\"\$(date\")'" "$ops"
expect_verdict block python3-nonshell-substitution-fail-closed
expect_allowed xargs-operand-name-fail-open run_bash "cat $product/list | sed -n \"1p\" xargs" "$ops"
expect_verdict pass xargs-operand-name-fail-open
expect_blocked xargs-operand-name-fail-closed run_bash_fail_closed "cat $product/list | sed -n \"1p\" xargs" "$ops"
expect_verdict block xargs-operand-name-fail-closed
expect_blocked git-remote-verbose-update run_bash "git -C $product remote -v update"
expect_verdict block git-remote-verbose-update
expect_blocked git-diff-output-equals run_bash "git -C $ops diff --output=$product/result.txt"
expect_verdict block git-diff-output-equals

# Standalone assignments are shell state, not command prefixes. Their values
# are expanded in later segments so product reads remain admitted while writes
# through the same variables stay blocked in both guard modes.
expect_allowed var-assignment-git-status run_bash "W=$product; git -C \$W status --porcelain" "$ops"
expect_allowed var-assignment-braced-git-status run_bash "W=$product; git -C \${W} status --porcelain" "$ops"
expect_allowed var-assignment-newline-git-status run_bash "W=$product
git -C \$W status --porcelain" "$ops"
expect_allowed var-assignment-pipeline-read run_bash "W=$product; git -C \$W status --porcelain | head -3; git -C \$W rev-parse --short HEAD" "$ops"
expect_allowed var-assignment-orca-close run_bash "W=$product; orca terminal close --worktree \"path:\$W\" --all" "$ops"
expect_allowed var-assignment-git-log run_bash "A=$product; git -C \$A log --oneline -3" "$ops"
expect_allowed literal-redaction-scan run_bash "REDACTION_REQUIRE_EXTRA=1 \"$ROOT/scripts/redaction-scan.sh\" --repo-root \"$product/.orca/worktrees/x\" --range a..b" "$ops"
expect_blocked redaction-scan-basename-shadow run_bash "/tmp/anywhere/redaction-scan.sh --repo-root $product --range a..b" "$ops"
expect_verdict block redaction-scan-basename-shadow
expect_blocked redaction-scan-nonexistent-absolute run_bash "/tmp/anywhere/redaction-scan.sh --repo-root mogui-ADE-orchestrator --range a..b" "$workspace"
expect_verdict block redaction-scan-nonexistent-absolute
expect_blocked redaction-scan-relative-non-ops-cwd run_bash "./redaction-scan.sh --repo-root mogui-ADE-orchestrator --range a..b" "$ops"
expect_verdict block redaction-scan-relative-non-ops-cwd
# An unknown variable in a command argument is data unless it can reach a path
# operand. The sed program contains $T, while its literal write target is
# outside every product root.
expect_allowed unknown-variable-in-sed-program run_bash "T=\$(date '+%H:%M'); sed -i '' \"s/a/\$T/\" $ops/docs/blame/x.md" "$workspace"
expect_verdict pass unknown-variable-in-sed-program
expect_allowed unknown-variable-in-sed-program-fail-closed run_bash_fail_closed "T=\$(date '+%H:%M'); sed -i '' \"s/a/\$T/\" $ops/docs/blame/x.md" "$workspace"
expect_verdict pass unknown-variable-in-sed-program-fail-closed
expect_allowed literal-sed-non-product-target run_bash "sed -i '' \"s/a/b/\" $ops/docs/blame/x.md" "$workspace"
expect_verdict pass literal-sed-non-product-target
expect_allowed literal-sed-non-product-target-fail-closed run_bash_fail_closed "sed -i '' \"s/a/b/\" $ops/docs/blame/x.md" "$workspace"
expect_verdict pass literal-sed-non-product-target-fail-closed
# A command substitution is still parsed, but prose passed as a quoted
# --description= value is data. The product path here must not make the bd
# tracker call look like a product write.
expect_allowed quoted-description-text-is-data run_bash "ID=\$(bd create --title=x --description=\"example: sed -i '' s/a/b/ $product/docs/x.md\"); orca worktree create --name n --repo path:$ops --setup skip" "$workspace"
expect_verdict pass quoted-description-text-is-data
expect_allowed quoted-description-text-is-data-fail-closed run_bash_fail_closed "ID=\$(bd create --title=x --description=\"example: sed -i '' s/a/b/ $product/docs/x.md\"); orca worktree create --name n --repo path:$ops --setup skip" "$workspace"
expect_verdict pass quoted-description-text-is-data-fail-closed
expect_allowed literal-command-substitution-text run_bash "printf '%s\\n' '\$(rm -rf $product/docs/x.md)'" "$ops"
expect_allowed comment-command-substitution-text run_bash "printf ok # \$(rm -rf $product/docs/x.md)" "$ops"
expect_round2_blocked unknown-variable-write-target "X=\$(echo P); rm \$X/a"
expect_round2_blocked command-substitution-product-write "ID=\$(rm -rf $product/substitution.txt)"
expect_round2_blocked command-substitution-output-write "touch \"\$(printf '%s' '$product/substitution.txt')\""
expect_round2_blocked command-substitution-adjacent-prefix "echo a\$(touch $product/substitution-adjacent-prefix.txt)"
expect_round2_blocked command-substitution-adjacent-suffix "echo \"\$(touch $product/substitution-adjacent-suffix.txt)s\""
expect_round2_blocked command-substitution-adjacent-marker "echo \$(touch $product/substitution-adjacent-marker.txt)\$(true)"
expect_round2_blocked command-substitution-quoted-product-write "echo \"\$(touch $product/substitution-quoted.txt)\""
expect_round2_blocked command-substitution-interpreter-write "printf '%s' \"\$(bash -c 'touch $product/substitution-interpreter.txt')\""
expect_round2_blocked command-substitution-git-grep-open "printf '%s' \"\$(git -C $product grep -Otouch needle)\""
expect_blocked legacy-interpreter-body-product-write run_bash "bash -c 'touch $product/interpreter-body.txt'" "$ops"
expect_verdict block legacy-interpreter-body-product-write
expect_blocked legacy-git-grep-open run_bash "git -C $product grep -Otouch needle" "$ops"
expect_verdict block legacy-git-grep-open
expect_allowed command-substitution-date run_bash "printf '%s' \"\$(date)\"" "$ops"
expect_verdict pass command-substitution-date
expect_allowed command-substitution-date-fail-closed run_bash_fail_closed "printf '%s' \"\$(date)\"" "$ops"
expect_verdict pass command-substitution-date-fail-closed
expect_allowed command-substitution-git-grep-read run_bash "printf '%s' \"\$(git -C $product grep needle)\"" "$ops"
expect_verdict pass command-substitution-git-grep-read
expect_allowed command-substitution-git-grep-read-fail-closed run_bash_fail_closed "printf '%s' \"\$(git -C $product grep needle)\"" "$ops"
expect_verdict pass command-substitution-git-grep-read-fail-closed

# Backticks inside double quotes and process substitutions are executable
# expansions too. Their read controls remain admitted while a product-root
# write in either body is denied.
printf -v backtick_write 'echo "`touch %s/backtick-write.txt`"' "$product"
backtick_read='printf "%s" "`date`"'
expect_round2_blocked backtick-in-double-quote-write "$backtick_write"
expect_allowed backtick-in-double-quote-read run_bash "$backtick_read" "$ops"
expect_verdict pass backtick-in-double-quote-read
expect_allowed backtick-in-double-quote-read-fail-closed run_bash_fail_closed "$backtick_read" "$ops"
expect_verdict pass backtick-in-double-quote-read-fail-closed
process_write="cat <(touch $product/process-substitution-write.txt)"
process_read="cat <(date)"
expect_round2_blocked process-substitution-write "$process_write"
expect_allowed process-substitution-read run_bash "$process_read" "$ops"
expect_verdict pass process-substitution-read
expect_allowed process-substitution-read-fail-closed run_bash_fail_closed "$process_read" "$ops"
expect_verdict pass process-substitution-read-fail-closed
process_output_write="printf x >(touch $product/process-output-substitution-write.txt)"
process_output_read="printf x >(cat)"
expect_round2_blocked process-output-substitution-write "$process_output_write"
expect_allowed process-output-substitution-read run_bash "$process_output_read" "$ops"
expect_verdict pass process-output-substitution-read
}

group_04_variables() {
seed_allowlist 2
expect_round2_blocked redaction-extra-rm "REDACTION_REQUIRE_EXTRA=1 rm $product/a"
expect_round2_blocked var-assignment-rm "X=$product; rm \$X/a"
expect_round2_blocked var-assignment-export-git-work-tree "X=$product; export GIT_WORK_TREE=\$X; git checkout ."
expect_round2_blocked var-assignment-export-literal-git-work-tree "export GIT_WORK_TREE=$product; git checkout ."
expect_allowed var-assignment-export-n-git-work-tree run_bash "export GIT_WORK_TREE=$product; export -n GIT_WORK_TREE; git -C $ops status" "$ops"
expect_verdict pass var-assignment-export-n-git-work-tree
expect_round2_blocked var-assignment-redirection "X=$product; echo hi > \$X/a"
expect_round2_blocked var-assignment-group-taint "X=$product; (X=/tmp; rm \$X/a)"
expect_round2_blocked var-assignment-brace-taint "X=$product; { X=/tmp; rm \$X/a; }"
expect_round2_blocked var-assignment-command-substitution-taint "X=$product; Y=\$(X=/tmp; printf ok); rm \$X/a"
expect_round2_blocked var-assignment-function-taint "X=$product; f() { X=/tmp; }; rm \$X/a"

# Review coverage keeps write-capable path options and script runners aligned
# with their literal-path classification after assignment expansion.
expect_round2_blocked var-review-rsync "X=$product; rsync -a \$X/a \$X/b"
expect_round2_blocked var-review-curl-output "X=$product; curl -o \$X/a https://example.invalid"
expect_round2_blocked var-review-wget-output "X=$product; wget -O \$X/a https://example.invalid"
expect_round2_blocked var-review-tar-directory "X=$product; tar -C \$X -cf /tmp/archive.tar a"
expect_round2_blocked var-review-unzip-directory "X=$product; unzip -d \$X archive.zip"
expect_round2_blocked var-review-make-directory "X=$product; make -C \$X"
expect_round2_blocked var-review-npm-prefix "X=$product; npm --prefix \$X run build"
expect_round2_blocked var-review-source "X=$product; source \$X/script.sh"
expect_round2_blocked var-review-shell-script-runner "X=$product; bash \$X/script.sh"
expect_round2_blocked var-review-git-gc "X=$product; git -C \$X gc"
expect_round2_blocked var-review-git-config "X=$product; git -C \$X config user.name test"
expect_round2_blocked var-review-git-archive-output "X=$product; git -C \$X archive -o \$X/archive.tar HEAD"
expect_round2_blocked var-review-git-format-patch-output "X=$product; git -C \$X format-patch -o \$X/patch HEAD"
expect_round2_blocked var-review-git-clone "X=$product; git -C \$X clone https://example.invalid/repo \$X/clone"
expect_round2_blocked var-review-git-init "X=$product; git -C \$X init"
expect_round2_blocked var-review-git-switch "X=$product; git -C \$X switch -c new"
expect_round2_blocked var-review-git-am "X=$product; git -C \$X am patch.mbox"
expect_round2_blocked var-review-git-checkout-index "X=$product; git -C \$X checkout-index -a"
expect_round2_blocked var-review-git-hash-object-write "X=$product; git -C \$X hash-object -w \$X/a"
expect_round2_blocked var-review-git-notes-add "X=$product; git -C \$X notes add HEAD"
expect_round2_blocked var-review-git-replace "X=$product; git -C \$X replace HEAD HEAD"
expect_round2_blocked var-review-git-reflog-expire "X=$product; git -C \$X reflog expire --all"
expect_round2_blocked var-review-git-prune "X=$product; git -C \$X prune"
expect_round2_blocked var-review-git-repack "X=$product; git -C \$X repack -a"
expect_round2_blocked var-review-git-maintenance "X=$product; git -C \$X maintenance run"
expect_round2_blocked var-review-git-submodule-update "X=$product; git -C \$X submodule update"
expect_round2_blocked var-review-git-update-ref "X=$product; git -C \$X update-ref refs/heads/x HEAD"

# The write-form invariant is checked as a loop so a classifier change cannot
# make a variable spelling safer than the equivalent literal path.
invariant_labels=(
  chmod git-push git-tag conditional-assignment pipeline-assignment
  background-assignment or-assignment
)
invariant_variables=(
  "X=$product; chmod 777 \$X/a"
  "D=$product; git -C \$D push origin HEAD"
  "D=$product; git -C \$D tag x"
  "X=$product; false && X=/tmp; rm \$X/a"
  "X=$product; X=/tmp | true; rm \$X/a"
  "X=$product; X=/tmp & rm \$X/a"
  "X=$product; true || X=/tmp; rm \$X/a"
)
invariant_literals=(
  "chmod 777 $product/a"
  "git -C $product push origin HEAD"
  "git -C $product tag x"
  "false && X=/tmp; rm $product/a"
  "X=$product; X=/tmp | true; rm $product/a"
  "X=$product; X=/tmp & rm $product/a"
  "true || X=/tmp; rm $product/a"
)
for invariant_index in "${!invariant_labels[@]}"; do
  expect_invariant_blocked "var-literal-${invariant_labels[$invariant_index]}" \
    "${invariant_variables[$invariant_index]}" "${invariant_literals[$invariant_index]}"
done
}

group_05_wrappers() {
seed_allowlist 2
# Prefix wrappers and assignments must be normalized repeatedly before the
# product-target policy runs.
expect_round2_blocked env-wrapper-rm "env rm -rf $product/env-wrapper.txt"
expect_round2_blocked env-wrapper-options-rm "env -i --unset=IGNORED rm -rf $product/env-wrapper-options.txt"
expect_round2_blocked env-wrapper-nice-rm "env nice -n 5 rm -rf $product/nice-wrapper.txt"
expect_round2_blocked env-wrapper-nohup-rm "env nohup rm -rf $product/nohup-wrapper.txt"
expect_round2_blocked env-wrapper-time-rm "env time rm -rf $product/time-wrapper.txt"
expect_round2_blocked env-wrapper-command-rm "env command rm -rf $product/command-wrapper.txt"
expect_round2_blocked env-wrapper-builtin-rm "env builtin rm -rf $product/builtin-wrapper.txt"
expect_round2_blocked env-wrapper-exec-rm "env exec rm -rf $product/exec-wrapper.txt"
expect_round2_blocked env-wrapper-xargs-rm "env xargs rm -rf $product/xargs-wrapper.txt"
# xargs remains blocked by the write-capable token rule.
expect_round2_blocked env-unset-bypass "env -u python3 touch $product/env-unset-bypass.txt"
expect_round2_blocked env-unset-attached "env -upython3 touch $product/env-unset-attached.txt"
expect_round2_blocked env-unset-long "env --unset python3 touch $product/env-unset-long.txt"
expect_round2_blocked env-unset-long-equals "env --unset=python3 touch $product/env-unset-long-equals.txt"
expect_allowed env-unset-read-control run_bash "env -u NAME cat $product/env-unset-read-control.txt" "$ops"
expect_round2_blocked env-split-string "env -S 'rm -rf $product/env-split-string.txt'"
expect_round2_blocked env-split-string-attached "env -S\"rm -rf $product/env-split-string-attached.txt\""
expect_round2_blocked env-split-string-long "env --split-string=\"rm -rf $product/env-split-string-long.txt\""
expect_round2_blocked env-split-string-verbose "env -vS 'rm -rf $product/env-split-string-verbose.txt'"
expect_round2_blocked env-chdir-rm "env -C $product rm -rf env-chdir.txt"
expect_round2_blocked env-chdir-equals-rm "env --chdir=$product rm -rf env-chdir-equals.txt"
expect_round2_blocked time-output "time -o $product/time-output.txt true"
for guard_409c_runner in run_bash run_bash_strict; do
  expect_blocked "guard-409c-function-time-output-$guard_409c_runner" "$guard_409c_runner" "f(){ time -o $product/time-function.txt ls; }; f" "$ops"
  expect_blocked "guard-409c-nice-env-chdir-$guard_409c_runner" "$guard_409c_runner" "nice env --chdir=$product touch x" "$ops"
  expect_blocked "guard-409c-timeout-env-chdir-$guard_409c_runner" "$guard_409c_runner" "timeout 5 env -C $product touch x" "$ops"
  expect_blocked "guard-409c-pipeline-taint-$guard_409c_runner" "$guard_409c_runner" "find $product -type f | rg . | xargs rm" "$ops"
done

# xargs remains write-capable when it is hidden behind wrappers that consume
# options or positional arguments before the nested command. An unparseable
# wrapper shape must keep the same conservative verdict.
expect_round2_blocked timeout-xargs-touch "ls $product | timeout 5 xargs touch"
expect_round2_blocked stdbuf-xargs-touch "ls $product | stdbuf -oL xargs touch"
expect_round2_blocked nohup-xargs-touch "ls $product | nohup xargs touch"
expect_round2_blocked time-xargs-touch "ls $product | time xargs touch"
expect_round2_blocked ionice-xargs-touch "ls $product | ionice -c 3 xargs touch"
expect_round2_blocked chrt-xargs-touch "ls $product | chrt 0 xargs touch"
expect_round2_blocked taskset-xargs-touch "ls $product | taskset 1 xargs touch"
expect_round2_blocked sudo-xargs-touch "ls $product | sudo -n xargs touch"
expect_round2_blocked doas-xargs-touch "ls $product | doas -n xargs touch"
expect_round2_blocked xargs-options-touch "ls $product | xargs -0 touch"
expect_round2_blocked timeout-xargs-unknown-option "ls $product | timeout --unknown xargs touch"
expect_round2_blocked sudo-xargs-unknown-option "ls $product | sudo --unknown xargs touch"
expect_round2_blocked xargs-unknown-option "ls $product | xargs --unknown touch"
expect_allowed timeout-xargs-read run_bash "ls $product | timeout 5 xargs ls" "$ops"
expect_allowed sed-xargs-operand-read run_bash "cat $product/list | sed -n 1p xargs" "$ops"

# Wrapper values are metadata for the outer command. They must not become
# positional operands of cp, install, or touch, and sudo edit forms write
# their file operands directly.
expect_round2_blocked timeout-cp "timeout 5 cp $outside_source $product/timeout-cp.txt"
expect_round2_blocked timeout-install "timeout 5 install $outside_source $product/timeout-install.txt"
expect_round2_blocked timeout-mv "timeout 5 mv $outside_source $product/timeout-mv.txt"
expect_round2_blocked timeout-ln "timeout 5 ln -s $outside_source $product/timeout-ln.txt"
expect_round2_blocked stdbuf-cp "stdbuf -oL cp $outside_source $product/stdbuf-cp.txt"
expect_round2_blocked chrt-cp "chrt 1 cp $outside_source $product/chrt-cp.txt"
expect_round2_blocked sudo-user-cp "sudo -u x cp $outside_source $product/sudo-user-cp.txt"
expect_round2_blocked taskset-c-touch "taskset -c 0 touch $product/taskset-c-touch.txt"
expect_round2_blocked sudo-edit-short "sudo -e $product/sudo-edit-short.txt"
expect_round2_blocked sudo-edit-long "sudo --edit $product/sudo-edit-long.txt"
expect_round2_blocked sudoedit-file "sudoedit $product/sudoedit-file.txt"
expect_round2_blocked nice-cp "nice -n 5 cp $outside_source $product/nice-cp.txt"
expect_allowed timeout-echo-xargs-read run_bash "ls $product | timeout 5 echo xargs" "$ops"
expect_verdict pass timeout-echo-xargs-read
expect_blocked timeout-echo-xargs-read-fail-closed run_bash_fail_closed "ls $product | timeout 5 echo xargs" "$ops"
expect_verdict block timeout-echo-xargs-read-fail-closed
}

group_06_braced_destinations() {
seed_allowlist 2
# A braced variable followed by an unquoted path suffix is split by shlex into
# separate tokens. Destination resolution must rejoin that suffix before the
# shared write-target policy classifies cp or install.
braced_destination_cases=(
  "cp $outside_source \${r}/f"
  "cp $outside_source \"\${r}/f\""
  "cp $outside_source \"\$r/f\""
  "cp -t \${r} $outside_source"
  "cp --target-directory=\${r} $outside_source"
  "install $outside_source \${r}/f"
  "install $outside_source \"\${r}/f\""
  "install $outside_source \"\$r/f\""
  "install -t \${r} $outside_source"
  "install --target-directory=\${r} $outside_source"
)
braced_destination_wrappers=(
  'bare|'
  'timeout|timeout 5 '
  'nice|nice -n 5 '
  'sudo|sudo -u x '
  'env|env A=1 '
  'chrt|chrt 1 '
  'stdbuf|stdbuf -oL '
  'xargs|xargs '
)
for wrapper_spec in "${braced_destination_wrappers[@]}"; do
  IFS='|' read -r wrapper_label wrapper_prefix <<<"$wrapper_spec"
  for case_index in "${!braced_destination_cases[@]}"; do
    expect_round2_blocked "braced-destination-${wrapper_label}-${case_index}" \
      "r=$product; ${wrapper_prefix}${braced_destination_cases[$case_index]}"
  done
done
expect_allowed braced-source-read-legacy run_bash "r=$product; cp \${r}/a $outside_target" "$ops"
expect_verdict pass braced-source-read-legacy
}

group_07_composition() {
seed_allowlist 2
expect_round2_blocked git-ssh-command-assignment "GIT_SSH_COMMAND='rm -rf $product/ssh-command.txt' git -C $product fetch"
expect_round2_blocked pager-assignment "PAGER='rm -rf $product/pager.txt' git -C $product log"
expect_round2_blocked git-config-assignment "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0='rm -rf $product/config-value.txt' git -C $product status"
expect_round2_blocked path-assignment "PATH=. ls -rf $product/path-assignment.txt"
expect_round2_blocked git-dir-home-assignment "GIT_DIR=\$HOME/product/.git git tag v"
expect_round2_blocked git-dir-braced-home-assignment "GIT_DIR=\${HOME}/product/.git git tag v"
expect_round2_blocked leading-git-dir-assignment "GIT_DIR=$product/.git git tag v9"
expect_round2_blocked basename-shadowing "ln -s /bin/rm ./ls && ./ls -rf $product/basename-shadow.txt"

# Round four keeps the second pass read-only for commands whose operands are
# dynamic or point at the product checkout only for inspection. The shell
# expansion stays unresolved here on purpose, so the extra pass must decide
# from the command shape rather than inventing a guarded target.
expect_round2_allowed over-refusal-git-diff-tee 'git -C /tmp diff | tee "$TMPDIR/d.txt"'
expect_round2_allowed over-refusal-unzip-list 'unzip -l "$ZIP"'
expect_round2_allowed over-refusal-base64-input 'base64 -i "$F"'
expect_round2_allowed over-refusal-openssl-text 'openssl x509 -in "$CERT" -noout -text'
expect_round2_allowed over-refusal-gzip-stdout 'gzip -dc "$F" | head'
expect_round2_allowed over-refusal-make-dry-run 'make -n -C "$DIR"'
expect_round2_allowed over-refusal-pip-show 'pip show "$PKG"'
expect_round2_blocked wrapper-env-expansion "env touch \${U:-$product}/f"
expect_round2_blocked wrapper-time-expansion "time touch \${U:-$product}/f"
expect_round2_blocked wrapper-command-expansion "command touch \${U:-$product}/f"
expect_round2_blocked git-c-expansion "git -C \${U:-$product} commit --allow-empty -m m"
expect_round2_blocked ditto-expansion "ditto /etc/hosts \${U:-$product}/f"
expect_round2_blocked find-delete-expansion "find \${U:-$product} -delete"
expect_round2_blocked absolute-sudo-shell "/usr/bin/sudo -s \"touch $product/d\""

# Round 3 covers option spellings that GNU env and time accept, every HOME
# path spelling used by the guard's path operands, and eval's quoted body.
expect_round2_blocked env-cluster-short-iC "env -iC $product touch env-cluster-short-iC.txt"
expect_round2_blocked env-cluster-attached-iCP "env -iC$product touch env-cluster-attached-iCP.txt"
expect_round2_blocked env-cluster-attached-CP "env -C$product touch env-cluster-attached-CP.txt"
expect_round2_blocked env-cluster-attached-iCP-capital-s "env -iC$product_s touch env-cluster-attached-iCP-capital-s.txt"
expect_round2_blocked env-cluster-attached-CP-capital-s "env -C$product_s touch env-cluster-attached-CP-capital-s.txt"
expect_round2_blocked env-split-long-abbreviation "env --split='touch $product/env-split-long-abbreviation.txt'"
expect_round2_blocked env-split-short-abbreviation "env --sp='touch $product/env-split-short-abbreviation.txt'"
expect_round2_blocked env-chdir-long-abbreviation "env --chd $product touch env-chdir-long-abbreviation.txt"
expect_round2_blocked env-chdir-attached-abbreviation "env --ch=$product touch env-chdir-attached-abbreviation.txt"
expect_round2_blocked time-output-attached "time -o$product/time-output-attached.txt true"
expect_round2_blocked time-output-cluster "time -ao$product/time-output-cluster.txt true"
expect_round2_blocked time-output-long-abbreviation "time --out=$product/time-output-long-abbreviation.txt true"
expect_round2_blocked time-output-attached-abbreviation "time --o=$product/time-output-attached-abbreviation.txt true"
expect_round2_blocked home-operand "rm \$HOME/product/home-operand.txt"
expect_round2_blocked home-braced-operand "rm \"\${HOME}/product/home-braced-operand.txt\""
expect_round2_blocked home-redirection "echo hi >\$HOME/product/home-redirection.txt"
expect_round2_blocked home-git-work-tree "git --work-tree=\$HOME/product checkout ."
expect_round2_blocked eval-single-quoted-body "eval 'rm $product/eval-single-quoted.txt'"
expect_round2_blocked eval-double-quoted-body "eval \"echo hi > $product/eval-double-quoted.txt\""
expect_round2_blocked env-absolute-split-string "/usr/bin/env -S 'rm -rf $product/absolute-env-split.txt'"
expect_round2_blocked env-absolute-split-string-long "/usr/bin/env --split='rm -rf $product/absolute-env-split-long.txt'"
expect_round2_blocked env-absolute-chdir "/usr/bin/env -C $product touch absolute-env-chdir.txt"

# Product reads retain their existing admission, including commands used by
# the operations surface to inspect product worktrees and their GitHub paths.
expect_allowed read-git-log run_bash "git -C $product log" "$ops"
expect_allowed read-git-show run_bash "git -C $product show" "$ops"
expect_allowed read-git-status run_bash "git -C $product status" "$ops"
expect_allowed read-git-diff run_bash "git -C $product diff" "$ops"
expect_allowed read-git-fetch run_bash "git -C $product fetch" "$ops"
expect_allowed read-git-rev-parse run_bash "git -C $product rev-parse HEAD" "$ops"

# Composition round: a measured command is classified by its argv, safe
# descriptor redirections do not become writes, and read-only command
# substitutions do not become writes merely because they inspect a product
# checkout.
composition_measure_master_succeed="$ROOT/scripts/measure $product/scripts/master-succeed check-duplicates --self-handle H --marker S --json"
composition_rev_list_dev_null="git -C $product rev-list --count origin/main 2>/dev/null"
composition_rev_list_fd_duplicate="git -C $product rev-list --count origin/main 2>&1 | tail -1"
composition_rev_parse_substitution="echo \$(git -C $product rev-parse --short HEAD)"
expect_allowed composition-measure-master-succeed-current run_bash "$composition_measure_master_succeed" "$ops"
expect_allowed composition-rev-list-dev-null-current run_bash "$composition_rev_list_dev_null" "$ops"
expect_allowed composition-rev-list-fd-duplicate-current run_bash "$composition_rev_list_fd_duplicate" "$ops"
expect_allowed composition-rev-parse-substitution-current run_bash "$composition_rev_parse_substitution" "$ops"

# Existing controls retain their verdicts in the same fixture.
expect_allowed composition-direct-master-succeed run_bash "$product/scripts/master-succeed check-duplicates --self-handle H --marker S --json" "$ops"
expect_allowed composition-measured-git-log run_bash "$ROOT/scripts/measure git -C $product log --oneline -1" "$ops"
expect_blocked composition-measured-rm run_bash "$ROOT/scripts/measure rm $product/x" "$ops"
expect_verdict block composition-measured-rm
expect_blocked composition-measured-sed-in-place run_bash "$ROOT/scripts/measure sed -i '' s/a/b/ $product/f" "$ops"
expect_verdict block composition-measured-sed-in-place
expect_blocked composition-direct-log-redirection run_bash "git -C $product log -1 2>$product/err" "$ops"
expect_verdict block composition-direct-log-redirection
expect_blocked composition-substitution-commit run_bash "echo \$(git -C $product commit -m x)" "$ops"
expect_verdict block composition-substitution-commit
}

group_08_position_readers() {
seed_allowlist 2
# Segment-position coverage pins the current policy until a deliberate parser
# change updates these rows. The first three shapes reach the measured-wrapper
# branch at product_path_guard.py:2154-2158 and finish at the ALLOW line at
# product_path_guard.py:2836. The last three lose cwd trust at
# product_path_guard.py:2190-2195, so the same wrapper is refused at
# product_path_guard.py:2833-2835.
POSITION_SEAT="$TMP/position-seat"
POSITION_OPS="$POSITION_SEAT/mogui""-master-ops"
POSITION_PRODUCT="$POSITION_SEAT/mogui-ADE-orchestrator"
POSITION_HOOK_DIR="$POSITION_OPS/scripts/hooks"
POSITION_HOOK="$POSITION_HOOK_DIR/product-path-guard.sh"
POSITION_RUNTIME_CONFIG="$TMP/runtime-position.json"
mkdir -p "$POSITION_HOOK_DIR" "$POSITION_PRODUCT/scripts"
cp "$HOOK" "$POSITION_HOOK"
cp "$ROOT/scripts/hooks/product_path_guard.py" "$POSITION_HOOK_DIR/product_path_guard.py"
cp "$ROOT/scripts/hooks/$EXTRA_PARSER_NAME" "$POSITION_HOOK_DIR/$EXTRA_PARSER_NAME"
cp "$ROOT/scripts/hooks/product-path-guard-readonly-allowlist.txt" "$POSITION_HOOK_DIR/product-path-guard-readonly-allowlist.txt"
cp "$ROOT/scripts/dispatch" "$POSITION_OPS/scripts/dispatch"
cp "$ROOT/scripts/measure" "$POSITION_OPS/scripts/measure"
printf '#!/bin/sh\nexit 0\n' >"$POSITION_PRODUCT/scripts/master-succeed"
chmod +x "$POSITION_HOOK" "$POSITION_PRODUCT/scripts/master-succeed"
printf '{"product_repositories":["%s"]}\n' "$POSITION_PRODUCT" >"$POSITION_RUNTIME_CONFIG"
run_position_command() {
  local command="$1"
  python3 - "$command" "$POSITION_SEAT" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_PRODUCT_GUARD_ALLOWLIST=/dev/null MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$POSITION_RUNTIME_CONFIG" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$POSITION_HOOK" >/dev/null 2>"$TMP/stderr"
import json, sys
print(json.dumps({"tool_input": {"command": sys.argv[1], "working_directory": sys.argv[2]}, "cwd": sys.argv[2]}))
PY
}
POSITION_R='mogui'"-master-ops"'/scripts/measure mogui-ADE-orchestrator/scripts/master-succeed retire --self-handle a --target-handle b --json'
# First segment: product_path_guard.py:2154-2158 accepts the measured wrapper;
# the final verdict comes from product_path_guard.py:2836.
expect_allowed position-first-segment run_position_command "$POSITION_R"
expect_verdict pass position-first-segment
# A modeled cd reaches product_path_guard.py:2198-2228, then the same measured
# wrapper and ALLOW paths at product_path_guard.py:2154-2158 and :2836 apply.
expect_allowed position-after-modeled-cd run_position_command "cd $POSITION_SEAT && $POSITION_R"
expect_verdict pass position-after-modeled-cd
# The first measured segment is admitted at product_path_guard.py:2154-2158;
# the trailing ps is outside the product root and the run closes at :2836.
expect_allowed position-before-read-segment run_position_command "$POSITION_R; ps -o pid= -p 1"
expect_verdict pass position-before-read-segment
# The true segment clears cwd trust at product_path_guard.py:2190-2195, so the
# later measure path fails that gate and reaches the denial at :2833-2835.
expect_blocked position-after-true-segment run_position_command "true; $POSITION_R"
expect_verdict block position-after-true-segment
# date is handled like true: cwd trust is cleared at product_path_guard.py:2190-2195,
# and the measure command is refused at product_path_guard.py:2833-2835.
expect_blocked position-after-date-segment run_position_command "date; $POSITION_R"
expect_verdict block position-after-date-segment
# ps is read-only, then cwd trust is cleared before measure reaches the same
# denial path at product_path_guard.py:2833-2835.
expect_blocked position-after-read-segment run_position_command "ps -o pid= -p 1 && $POSITION_R"
expect_verdict block position-after-read-segment

expect_blocked composition-assignment-rm run_bash "X=\$(echo $product); rm \$X/a" "$ops"
expect_verdict block composition-assignment-rm

# Composition round 2: measure and command substitution must use the same
# write policy as the bare command.
composition_r2_measure_env="$ROOT/scripts/measure env rm $product/composition-r2-env.txt"
composition_r2_measure_env_assign="$ROOT/scripts/measure env FOO=1 rm $product/composition-r2-env-assign.txt"
composition_r2_measure_env_i="$ROOT/scripts/measure env -i rm $product/composition-r2-env-i.txt"
composition_r2_sub_branch_delete="echo \$(git -C $product branch -D x)"
composition_r2_sub_tag="echo \$(git -C $product tag x)"
expect_composition_matches_bare composition-r2-measure-env "$composition_r2_measure_env" "env rm $product/composition-r2-env.txt"
expect_composition_matches_bare composition-r2-measure-env-assign "$composition_r2_measure_env_assign" "env FOO=1 rm $product/composition-r2-env-assign.txt"
expect_composition_matches_bare composition-r2-measure-env-i "$composition_r2_measure_env_i" "env -i rm $product/composition-r2-env-i.txt"
expect_composition_matches_bare composition-r2-sub-branch-delete "$composition_r2_sub_branch_delete" "git -C $product branch -D x"
expect_composition_matches_bare composition-r2-sub-tag "$composition_r2_sub_tag" "git -C $product tag x"

for measured_wrapper in time nice nohup command exec; do
  expect_composition_matches_bare "composition-r2-measure-$measured_wrapper" \
    "$ROOT/scripts/measure $measured_wrapper rm $product/composition-r2-$measured_wrapper.txt" \
    "$measured_wrapper rm $product/composition-r2-$measured_wrapper.txt"
done

expect_composition_matches_bare composition-r2-sub-branch-delete-short \
  "echo \$(git -C $product branch -d x)" "git -C $product branch -d x"
expect_composition_matches_bare composition-r2-sub-branch-move \
  "echo \$(git -C $product branch -m old new)" "git -C $product branch -m old new"
expect_composition_matches_bare composition-r2-sub-update-ref \
  "echo \$(git -C $product update-ref refs/heads/x HEAD)" "git -C $product update-ref refs/heads/x HEAD"
expect_composition_matches_bare composition-r2-sub-config \
  "echo \$(git -C $product config user.name x)" "git -C $product config user.name x"
expect_composition_matches_bare composition-r2-sub-remote-add \
  "echo \$(git -C $product remote add origin https://example.invalid/repo)" "git -C $product remote add origin https://example.invalid/repo"
expect_composition_matches_bare composition-r2-sub-stash \
  "echo \$(git -C $product stash)" "git -C $product stash"
expect_composition_matches_bare composition-r2-sub-gc \
  "echo \$(git -C $product gc)" "git -C $product gc"

expect_allowed read-rg-product-path run_bash "rg needle $product/file.txt" "$ops"
expect_allowed read-cat-product-path run_bash "cat $product/file.txt" "$ops"
expect_allowed read-sed-product-path run_bash "sed -n '1,5p' $product/file.txt" "$ops"
expect_allowed read-ls-product-path run_bash "ls $product" "$ops"
expect_allowed read-orca-product-path run_bash "orca worktree list --repo path:$product" "$ops"
expect_allowed read-gh-product-path run_bash "gh pr view 1 --repo path:$product" "$ops"
expect_allowed read-gh-api-product-path run_bash "gh api repos/example/repo --repo path:$product" "$ops"
expect_allowed read-gh-api-explicit-get run_bash "gh api repos/example/repo --method GET --repo path:$product" "$ops"
expect_blocked write-gh-api-attached-post run_bash "gh api repos/example/repo -XPOST --repo path:$product" "$ops"
expect_blocked write-gh-api-attached-equals-post run_bash "gh api repos/example/repo -X=POST --repo path:$product" "$ops"
expect_allowed read-gh-api-attached-head run_bash "gh api repos/example/repo -XHEAD --repo path:$product" "$ops"
expect_blocked write-gh-api-product-path run_bash "gh api repos/example/repo --method POST --repo path:$product" "$ops"
expect_blocked write-gh-api-field run_bash "gh api repos/example/repo --field query=value --repo path:$product" "$ops"
expect_round2_blocked write-gh-api-attached-field-lower "gh api repos/example/repo -ftitle=x --repo path:$product"
expect_round2_blocked write-gh-api-attached-field-upper "gh api repos/example/repo -Ftitle=x --repo path:$product"
expect_round2_blocked write-gh-api-explicit-post "gh api repos/example/repo -X POST --repo path:$product"
expect_round2_blocked write-gh-api-short-field "gh api repos/example/repo -f title=x --repo path:$product"
expect_round2_blocked write-gh-api-bundled-post "gh api repos/example/repo -iXPOST --repo path:$product"
expect_round2_blocked write-gh-api-bundled-lower-field "gh api repos/example/repo -ifx=1 --repo path:$product"
expect_round2_blocked write-gh-api-bundled-upper-field "gh api repos/example/repo -iFx=1 --repo path:$product"
expect_round2_blocked write-gh-api-bundled-spaced-field "gh api repos/example/repo -if x=1 --repo path:$product"
expect_round2_blocked write-gh-api-bundled-unknown-flag "gh api repos/example/repo -izfoo --repo path:$product"
expect_round2_blocked write-gh-api-template-value-method-shadow "gh api repos/example/repo -X DELETE --template '-XGET' --repo path:$product"
expect_round2_blocked write-gh-api-jq-value-method-shadow "gh api repos/example/repo -X DELETE --jq '-XGET' --repo path:$product"
expect_round2_blocked write-gh-api-header-value-method-shadow "gh api repos/example/repo -X DELETE --header '-XGET' --repo path:$product"
expect_round2_blocked write-gh-api-unknown-long-option "gh api repos/example/repo --unknown-option '-XGET' --repo path:$product"
expect_allowed read-gh-api-include-short run_bash "gh api repos/example/repo -i --repo path:$product" "$ops"
expect_allowed read-gh-api-include-long run_bash "gh api repos/example/repo --include --repo path:$product" "$ops"
expect_allowed read-gh-api-jq-long run_bash "gh api repos/example/repo --jq .x --repo path:$product" "$ops"
expect_allowed read-gh-api-allow-escape-sequences run_bash "gh api repos/example/repo --allow-escape-sequences --repo path:$product" "$ops"
gh_template=$(printf '%s%s%s' '{' '{.x}' '}')
expect_allowed read-gh-api-template-long run_bash "gh api repos/example/repo -X GET --template '$gh_template' --repo path:$product" "$ops"
expect_allowed read-gh-api-jq-short run_bash "gh api repos/example/repo -q .x --repo path:$product" "$ops"
expect_allowed read-gh-api-header-short run_bash "gh api repos/example/repo -H 'Accept: x' --repo path:$product" "$ops"
expect_allowed read-gh-api-paginate run_bash "gh api repos/example/repo --paginate --repo path:$product" "$ops"
expect_allowed lang-assignment-read run_bash "LANG=C git -C $product log" "$ops"
expect_allowed lc-assignment-read run_bash "LC_ALL=C git -C $product status" "$ops"
expect_allowed tz-assignment-read run_bash "TZ=UTC git -C $product show" "$ops"

expect_allowed event-log-failure-does-not-block run_bash_event_failure "ls" "$product"
expect_verdict pass event-log-failure-does-not-block
expect_blocked git-add run_bash "git -C $product add file.txt"
expect_verdict block git-add
expect_blocked git-work-tree run_bash "git --git-dir=$TMP/repo.git --work-tree=$product add file.txt"
expect_verdict block git-work-tree
expect_allowed cp-source-in-product-destination-outside run_bash "cp $product/source.txt $ops/out.txt" "$ops"
expect_verdict pass cp-source-in-product-destination-outside
expect_blocked install-flagged-destination-in-product run_bash "install -b $ops/source.txt $product/out.txt" "$ops"
expect_verdict block install-flagged-destination-in-product
expect_allowed install-source-in-product-destination-outside run_bash "install $product/source.txt $ops/out.txt" "$ops"
expect_verdict pass install-source-in-product-destination-outside
expect_allowed install-double-dash-literal-directory-token run_bash "install -- $product/source.txt --directory" "$ops"
expect_verdict pass install-double-dash-literal-directory-token
expect_allowed install-attached-suffix-value run_bash "install -Sd $product/source.txt $ops/out2.txt" "$ops"
expect_verdict pass install-attached-suffix-value
expect_blocked install-directory-single-target run_bash "install -d $product/newdir" "$ops"
expect_verdict block install-directory-single-target
expect_blocked install-directory-multi-target run_bash "install -d $ops/newdir $product/newdir2" "$ops"
expect_verdict block install-directory-multi-target
expect_blocked ln-source-in-product-destination-outside run_bash "ln $product/source.txt $ops/out.txt" "$ops"
expect_verdict block ln-source-in-product-destination-outside
expect_blocked ln-symbolic-source-in-product-destination-outside run_bash "ln -s $product/source.txt $ops/link.txt" "$ops"
expect_verdict block ln-symbolic-source-in-product-destination-outside
expect_blocked ln-single-source-in-product run_bash "ln $product/source.txt" "$ops"
expect_verdict block ln-single-source-in-product
expect_blocked symlink-path run_file "$link/file.txt"
expect_verdict block symlink-path
expect_allowed outside-read run_bash "printf ok > $ops/file.txt"
expect_verdict pass outside-read
expect_blocked file-path-repo-two run_file "$product2/file.txt"
expect_verdict block file-path-repo-two
expect_blocked bash-repo-two run_bash "cp /dev/null $product2/file.txt"
expect_verdict block bash-repo-two
expect_allowed outside-both-repos run_bash "printf ok > file-two.txt" "$ops"
expect_verdict pass outside-both-repos
expect_blocked legacy-string-config-file-path run_file_config "$TMP/runtime-legacy.json" "$product_legacy/file.txt"
expect_verdict block legacy-string-config-file-path
expect_allowed legacy-string-config-outside run_file_config "$TMP/runtime-legacy.json" "$ops/file.txt"
expect_verdict pass legacy-string-config-outside
}

group_09_heredoc_cd() {
seed_allowlist 2
# Shape 1: heredoc bodies are stripped before tokenizing, so an apostrophe in
# prose does not unbalance the tokenizer, while a redirect into a product root
# on the operator's own line is still parsed and still denied.
expect_allowed heredoc-apostrophe-body-passes run_bash "cat > $ops/out.txt <<'EOF'
the PR's body
EOF" "$ops"
expect_verdict pass heredoc-apostrophe-body-passes
expect_blocked heredoc-operator-line-redirect-into-root-still-blocks run_bash "cat > $product/out.txt <<'EOF'
body text
EOF" "$ops"
expect_verdict block heredoc-operator-line-redirect-into-root-still-blocks
expect_allowed heredoc-quoted-angle-brackets-not-misparsed run_bash 'printf "%s\n" "use <<EOF"' "$ops"
expect_verdict pass heredoc-quoted-angle-brackets-not-misparsed
expect_allowed heredoc-operator-with-no-space-before-it run_bash "cat<<'EOF' > $ops/out.txt
the PR's body
EOF" "$ops"
expect_verdict pass heredoc-operator-with-no-space-before-it
expect_blocked heredoc-fed-interpreter-body-writes-into-root run_bash "bash <<'EOF'
rm -rf $product_real/file
EOF" "$ops"
expect_verdict block heredoc-fed-interpreter-body-writes-into-root
expect_allowed heredoc-fed-interpreter-body-outside-root run_bash "bash <<'EOF'
echo hello
EOF" "$ops"
expect_verdict pass heredoc-fed-interpreter-body-outside-root
expect_blocked heredoc-fed-interpreter-not-first-token-and run_bash "true && bash <<'EOF'
rm -rf $product_real/file
EOF" "$ops"
expect_verdict block heredoc-fed-interpreter-not-first-token-and
expect_blocked heredoc-fed-interpreter-not-first-token-semicolon run_bash "cd /tmp; python3 <<'EOF'
open(\"$product_real/x\", \"w\")
EOF" "$ops"
expect_verdict block heredoc-fed-interpreter-not-first-token-semicolon
expect_blocked heredoc-fed-interpreter-not-first-token-pipe run_bash "echo x | sh <<'EOF'
rm -rf $product_real/file
EOF" "$ops"
expect_verdict block heredoc-fed-interpreter-not-first-token-pipe
expect_allowed heredoc-fed-interpreter-not-first-token-benign-passes run_bash "true && bash <<'EOF'
echo hello
EOF" "$ops"
expect_verdict pass heredoc-fed-interpreter-not-first-token-benign-passes

# Shape 2: a plain argument beside an interpreter's -c body is a read (the
# interpreter is only given the path to open); the -c body itself is still
# fully parsed and a write inside it is still denied.
expect_allowed python3-dash-c-with-product-path-sibling-arg run_bash "python3 -c 'print(1)' $product_real/dispatch-gate" "$ops"
expect_verdict pass python3-dash-c-with-product-path-sibling-arg
expect_blocked python3-dash-c-body-writes-into-root run_bash "python3 -c 'open(\"$product_real/x\", \"w\")'" "$ops"
expect_verdict block python3-dash-c-body-writes-into-root

# Shape 3: `diff` is a measured legacy reader and may touch a product root to
# compare against it; `sed -i` on a product path (test sed-relative-product-target
# above) still blocks since it is write-capable regardless of this addition.
expect_allowed diff-reads-product-blob-passes run_bash "diff $ops/file.txt $product/file.txt" "$ops"
expect_verdict pass diff-reads-product-blob-passes
expect_blocked awk-system-call-not-admitted run_bash "awk 'BEGIN{system(\"touch out\")}' $product/in.txt" "$ops"
expect_verdict block awk-system-call-not-admitted
expect_blocked sed-dash-e-write-command-not-admitted run_bash "sed -e 'w $product/out' $product/in.txt" "$ops"
expect_verdict block sed-dash-e-write-command-not-admitted
expect_blocked sed-dash-f-external-script-not-admitted run_bash "sed -f script.sed $product/in.txt" "$ops"
expect_verdict block sed-dash-f-external-script-not-admitted
expect_blocked sed-long-file-external-script-not-admitted run_bash "sed --file script.sed $product/in.txt" "$ops"
expect_verdict block sed-long-file-external-script-not-admitted
expect_blocked sed-grouped-file-external-script-not-admitted run_bash "sed -nf script.sed $product/in.txt" "$ops"
expect_verdict block sed-grouped-file-external-script-not-admitted
expect_blocked sed-line-length-write-command-not-admitted run_bash "sed -l 5 'w $product/out' $product/in.txt" "$ops"
expect_verdict block sed-line-length-write-command-not-admitted
expect_blocked sed-grouped-expression-write-command-not-admitted run_bash "sed -ne 'w $product/out' -e p $product/in.txt" "$ops"
expect_verdict block sed-grouped-expression-write-command-not-admitted
# A relative target with a matching working directory, not an absolute path under $product: the
# scratch $product directory name is a random mktemp suffix, and the guard's sed/awk unsafe-command
# check scans every non-flag operand (including a file path) for a bare w, W, or e letter between
# non-letters. That suffix occasionally contains one, which once flipped this case to BLOCKED on a
# CI runner (rc 2) though it passed locally and on rerun.
expect_allowed sed-dash-n-print-range-passes run_bash "sed -n '1,5p' in.txt" "$product"
expect_verdict pass sed-dash-n-print-range-passes
# File operands are paths, not sed programs. Keep these names fixed so the
# regression does not depend on a random mktemp suffix containing a bounded
# w, W, or e.
expect_allowed sed-dash-n-print-range-fixed-e8-path run_bash "sed -n '1,5p' $product/tmp.e8x/file.txt" "$ops"
expect_verdict pass sed-dash-n-print-range-fixed-e8-path
expect_allowed sed-dash-n-print-range-fixed-w-path run_bash "sed -n '1,5p' $product/a-w-b/file.txt" "$ops"
expect_verdict pass sed-dash-n-print-range-fixed-w-path
expect_allowed sed-dash-e-print-range-fixed-e8-path run_bash "sed -e '1,5p' $product/tmp.e8x/file.txt" "$ops"
expect_verdict pass sed-dash-e-print-range-fixed-e8-path
expect_allowed sed-long-expression-print-range-fixed-w-path run_bash "sed --expression '1,5p' $product/a-w-b/file.txt" "$ops"
expect_verdict pass sed-long-expression-print-range-fixed-w-path
expect_blocked sed-write-command-in-program run_bash "sed 's/a/b/w out' $product/file.txt" "$ops"
expect_verdict block sed-write-command-in-program
expect_blocked sed-dash-e-write-command-in-program run_bash "sed -e 'w out' $product/file.txt" "$ops"
expect_verdict block sed-dash-e-write-command-in-program
expect_blocked sed-e-command-in-program run_bash "sed '1e date' $product/file.txt" "$ops"
expect_verdict block sed-e-command-in-program
expect_blocked heredoc-comment-not-misparsed-as-operator run_bash "echo hi # see <<EOF below
rm -rf $product_real/file
EOF" "$ops"
expect_verdict block heredoc-comment-not-misparsed-as-operator
expect_blocked sort-dash-o-write-into-root run_bash "sort -o $product/out $product/in" "$ops"
expect_verdict block sort-dash-o-write-into-root
expect_allowed sort-no-output-flag-passes run_bash "sort $product/in" "$ops"
expect_verdict pass sort-no-output-flag-passes
expect_blocked uniq-second-positional-write-into-root run_bash "uniq $product/in $product/out" "$ops"
expect_verdict block uniq-second-positional-write-into-root
expect_allowed uniq-single-operand-passes run_bash "uniq $product/in" "$ops"
expect_verdict pass uniq-single-operand-passes
expect_blocked xxd-second-positional-write-into-root run_bash "xxd $product/in $product/out" "$ops"
expect_verdict block xxd-second-positional-write-into-root
expect_blocked xxd-value-option-shifts-positional-still-blocks run_bash "xxd -s 0x10 $product/in $product/out" "$ops"
expect_verdict block xxd-value-option-shifts-positional-still-blocks
expect_allowed xxd-value-option-single-file-passes run_bash "xxd -s 0x10 $product/in" "$ops"
expect_verdict pass xxd-value-option-single-file-passes
expect_blocked uniq-value-option-shifts-positional-still-blocks run_bash "uniq -s 2 $product/in $product/out" "$ops"
expect_verdict block uniq-value-option-shifts-positional-still-blocks
expect_blocked sed-write-flag-no-space-before-filename run_bash "sed -e 's/a/b/w$product/out' $product/in" "$ops"
expect_verdict block sed-write-flag-no-space-before-filename
expect_blocked sed-e-command-not-admitted run_bash "sed '1e whoami' $product/in" "$ops"
expect_verdict block sed-e-command-not-admitted
expect_blocked sed-combined-short-flags-with-inplace run_bash "sed -ni '1p' $product/in" "$ops"
expect_verdict block sed-combined-short-flags-with-inplace
expect_blocked awk-output-redirect-not-admitted run_bash "awk '{print > \"out\"}' $product/in" "$ops"
expect_verdict block awk-output-redirect-not-admitted
expect_blocked awk-pipe-getline-not-admitted run_bash "awk 'BEGIN{\"id\" | getline}' $product/in" "$ops"
expect_verdict block awk-pipe-getline-not-admitted
expect_allowed awk-safe-program-passes run_bash "awk '{print \$1}' $product/in" "$ops"
expect_verdict pass awk-safe-program-passes

# Shape 4: a cd segment may carry a redirection or sit on its own physical
# line. The operand count ignores a stripped redirection and a newline ends
# a segment the same way ; does, so a later line's cd is checked on its own
# merits by the existing legacy-policy and redirection-target checks.
expect_allowed cd-redirection-then-write run_bash "cd $ops 2>/dev/null && printf ok > $ops/out.txt"
expect_verdict pass cd-redirection-then-write
expect_allowed cd-newline-then-write run_bash "cd $ops
printf ok > $ops/out.txt"
expect_verdict pass cd-newline-then-write
expect_blocked cd-redirection-then-write-into-root run_bash "cd $ops 2>/dev/null && printf bad > $product/out.txt"
expect_verdict block cd-redirection-then-write-into-root
expect_blocked cd-redirection-into-root run_bash "cd $product 2>/dev/null && ls"
expect_verdict block cd-redirection-into-root
expect_blocked cd-newline-second-line-into-root run_bash "cd $ops
cd $product && ls"
expect_verdict block cd-newline-second-line-into-root
expect_blocked cd-redirection-target-into-root run_bash "cd $ops > $product/out.txt"
expect_verdict block cd-redirection-target-into-root

# Round two: a spaced digit before a redirection operator is a second cd
# operand, not a dropped file descriptor, so from a product-root cwd it must
# still deny instead of letting the guard's simulated cwd leave the root
# while the real shell (which rejects this cd for the same reason) stays in
# it.
expect_blocked cd-spaced-digit-operand-bypass run_bash "cd $ops 2 > /dev/null; touch out.txt" "$product"
expect_verdict block cd-spaced-digit-operand-bypass
expect_allowed cd-attached-fd-redirection-allowed run_bash "cd $ops 2>/dev/null && ls"
expect_verdict pass cd-attached-fd-redirection-allowed
expect_allowed cd-attached-fd-duplication-allowed run_bash "cd $ops 2>&1 >/dev/null && ls"
expect_verdict pass cd-attached-fd-duplication-allowed
expect_blocked cd-after-and-then-write-after-the-list run_bash "ls && cd ./ops && true; touch product/x" "$workspace"
expect_verdict block cd-after-and-then-write-after-the-list

# Round three: a backslash-escaped space right before # is a literal
# character inside the word, not an unescaped boundary, so the # that
# follows does not start a comment and the redirection after it still
# reaches the write check. An unescaped boundary space keeps starting a
# real comment, which swallows the redirection along with it.
expect_blocked escaped-space-before-hash-keeps-redirection run_bash "echo foo\ # > $product/x.txt"
expect_verdict block escaped-space-before-hash-keeps-redirection
expect_allowed real-comment-swallows-redirection run_bash "echo foo # > $product/x.txt"
expect_verdict pass real-comment-swallows-redirection

# Round three: a digit stuck to the end of a word is part of that word's
# text, never a dropped file descriptor, so a product path ending in a
# digit keeps its text and its root check across an adjacent redirection.
# A digit separated by a space from its redirection operator is still the
# attached-fd case this guard already classified (and from a product-root
# cwd, any literal redirection operator is already blocked on its own,
# unrelated to the digit analysis, so this stays blocked unchanged).
expect_blocked product-path-trailing-digit-redirect-still-checked run_bash "git -C $product_digit>/dev/null add file"
expect_verdict block product-path-trailing-digit-redirect-still-checked
expect_blocked spaced-fd-digit-redirect-unchanged run_bash "echo x 2>/dev/null" "$product"
expect_verdict block spaced-fd-digit-redirect-unchanged

# Round three: the fd sentinel this guard injects must stay unique in the
# text it marks; a sentinel-shaped literal already present in the command
# is a collision and is denied instead of guessed at.
expect_blocked sentinel-collision-denied run_bash "cd /outside MOGUICDFDSENTINEL2ENDSENTINEL > /dev/null; touch out.txt" "$product"
expect_verdict block sentinel-collision-denied
grep -q "sentinel collision" "$TMP/stderr" || { echo "FAIL: sentinel-collision-denied missing sentinel collision message" >&2; cat "$TMP/stderr" >&2; exit 1; }

# A cd redirection target containing an unexpanded shell expansion reaches
# the guard as literal text; Bash expands it before opening the file, so the
# guard must deny instead of resolving the literal text as the real target.
expect_blocked cd-redirection-target-unexpanded-dollar run_bash "cd $ops > \$DEST/out.txt"
expect_verdict block cd-redirection-target-unexpanded-dollar
expect_allowed cd-redirection-target-expanded-literal run_bash "cd $ops > $ops/out.txt"
expect_verdict pass cd-redirection-target-expanded-literal

# A cd segment's input redirection target reaches the guard as literal text
# too, and bash expands it the same way before opening the file, so the
# expansion refusal applies to an input target exactly as it does to an
# output target.
expect_blocked cd-input-redirection-target-expansion-denied run_bash 'cd /tmp < "$(touch '"$product"'/pwned; printf /dev/null)"' "$ops"
expect_verdict block cd-input-redirection-target-expansion-denied

# An unquoted # comment must still end its line at the newline instead of
# consuming it, or the next physical line's command silently becomes extra
# arguments to the commented line's own command.
expect_allowed cd-comment-then-newline-allowed run_bash "cd $ops # note
ls"
expect_verdict pass cd-comment-then-newline-allowed
expect_blocked comment-swallowed-newline-hides-write run_bash "ls # note
cp a $product/x.txt"
expect_verdict block comment-swallowed-newline-hides-write

# A cd segment's input redirection is a read, not a write, so its target
# skips the product-root write check even though it still goes through the
# operand count and the expansion refusal above.
expect_allowed cd-input-redirection-allowed run_bash "cd $ops < /dev/null && ls"
expect_verdict pass cd-input-redirection-allowed

# The cd operand itself reaches the guard as literal text, same as a
# redirection target; resolve() cannot know where an unexpanded operand
# sends bash, so it is refused the same way, with or without a redirection
# on the same segment.
expect_blocked cd-operand-expansion-with-redirection-denied run_bash 'cd "$PWD/product" >/dev/null; touch pwned.txt' "$TMP/workspace"
expect_verdict block cd-operand-expansion-with-redirection-denied
expect_blocked cd-operand-expansion-plain-denied run_bash 'cd $X/y && ls'
expect_verdict block cd-operand-expansion-plain-denied

# A cd target that is not a directory fails before the following semicolon
# command runs, so nested analysis must retain the product-root cwd and deny
# this relative write.
expect_blocked nested-cd-non-directory-keeps-cwd run_bash 'printf "%s" "$(cd /dev/null; touch notes)"' "$product"
expect_verdict block nested-cd-non-directory-keeps-cwd

# Round four: a cd segment carrying any redirection, output or input, keeps
# the simulated cwd where it was. Bash resolves that redirection before
# running the cd builtin and aborts the cd without moving if the target
# cannot be opened, so advancing current_cwd on that shape assumes a move
# that may never have happened; a later relative write must still resolve
# against the old cwd.
expect_blocked cd-output-redirection-missing-dir-keeps-cwd run_bash "cd /tmp >/no/such/dir/x ; touch pwned.txt" "$product2"
expect_verdict block cd-output-redirection-missing-dir-keeps-cwd
expect_blocked cd-input-redirection-missing-file-keeps-cwd run_bash "cd /tmp </no/such/file ; touch pwned.txt" "$product2"
expect_verdict block cd-input-redirection-missing-file-keeps-cwd
expect_allowed cd-redirection-no-advance-still-allowed run_bash "cd $ops 2>/dev/null && ls" "$ops"
expect_verdict pass cd-redirection-no-advance-still-allowed

CD_NO_ADVANCE_MUTANT_HOOK="$TMP/product-path-guard-cd-no-advance-mutant.sh"
python3 - "$PARSER" "$HOOK" "$CD_NO_ADVANCE_MUTANT_HOOK" <<'PY'
import pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = (
    "        if not had_redirection:\n"
    "            current_cwd=target_cwd\n"
)
replacement = (
    "        current_cwd=target_cwd\n"
)
if needle not in source:
    raise SystemExit("cd no-advance mutant patch anchor not found")
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
if [ ! -f "$CD_NO_ADVANCE_MUTANT_HOOK" ] || cmp -s "$PARSER" "$CD_NO_ADVANCE_MUTANT_HOOK.parser"; then
  echo "FAIL: cd no-advance mutant not generated" >&2
  exit 1
fi
chmod +x "$CD_NO_ADVANCE_MUTANT_HOOK"
python3 - "$EXTRA_PARSER" "$CD_NO_ADVANCE_MUTANT_HOOK.extra" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
needle = "if not SKIP_CD:\n    check_failed_cd(command, {})"
replacement = "if False:\n    check_failed_cd(command, {})"
if needle not in source:
    raise SystemExit("cd extra-pass mutant patch anchor not found")
Path(sys.argv[2]).write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY

(
  expect_blocked cd-no-advance-failability-mutant run_bash_hook "$CD_NO_ADVANCE_MUTANT_HOOK" "cd /tmp >/no/such/dir/x ; touch pwned.txt" "$product2"
) >/dev/null 2>&1
no_advance_mutant_exit=$?
(
  expect_blocked cd-no-advance-failability-restored run_bash_hook "$HOOK" "cd /tmp >/no/such/dir/x ; touch pwned.txt" "$product2"
)
no_advance_restored_exit=$?
[ "$no_advance_mutant_exit" -eq 1 ] || { echo "FAIL: cd no-advance mutant exit expected 1 got $no_advance_mutant_exit" >&2; exit 1; }
[ "$no_advance_restored_exit" -eq 0 ] || { echo "FAIL: cd no-advance restored exit expected 0 got $no_advance_restored_exit" >&2; exit 1; }
echo "PASS: cd no-advance failability mutant exit code $no_advance_mutant_exit"
echo "PASS: cd no-advance failability restored exit code $no_advance_restored_exit"

CD_MUTANT_HOOK="$TMP/product-path-guard-cd-mutant.sh"
python3 - "$PARSER" "$HOOK" "$CD_MUTANT_HOOK" <<'PY'
import pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = (
    "    if name == \"cd\":\n"
    "        operands, output_targets, input_targets, had_redirection = strip_cd_redirections(parts)\n"
    "        if len(operands) != 2:\n"
    "            print(\"DENY\\tcd\\tcd target cannot be resolved\")\n"
    "            raise SystemExit\n"
    "        # resolve() reads a cd operand literally, but bash expands it first, so an operand carrying an expansion character is refused, with or without a redirection.\n"
    "        if CD_REDIRECTION_TARGET_EXPANSION_RE.search(operands[1]):\n"
    "            print(\"DENY\\tcd\\tcd target cannot be resolved\")\n"
    "            raise SystemExit\n"
    "        if any(CD_REDIRECTION_TARGET_EXPANSION_RE.search(target) for target in output_targets + input_targets):\n"
    "            print(\"DENY\\tcd\\tredirection target cannot be resolved\")\n"
    "            raise SystemExit\n"
    "        if any(under(resolve(current_cwd, target)) for target in output_targets):\n"
    "            print(\"DENY\\tcd\\tshell redirection is a write\")\n"
    "            raise SystemExit\n"
    "        target_cwd=resolve(current_cwd, operands[1])\n"
    "        if had_redirection and under(target_cwd):\n"
    "            print(\"DENY\\tcd\\tredirection-bearing cd into a product root cannot be modeled\")\n"
    "            raise SystemExit\n"
    "        if os.environ[\"FAIL_CLOSED\"] != \"1\" and under(target_cwd):\n"
    "            print(\"DENY\\tcd\\tlegacy policy blocks entering product root\")\n"
    "            raise SystemExit\n"
    "        if not had_redirection:\n"
    "            current_cwd=target_cwd\n"
)
replacement = (
    "    if name == \"cd\":\n"
    "        if len(parts) != 2:\n"
    "            print(\"DENY\\tcd\\tcd target cannot be resolved\")\n"
    "            raise SystemExit\n"
    "        current_cwd=resolve(current_cwd, parts[1])\n"
    "        if os.environ[\"FAIL_CLOSED\"] != \"1\" and under(current_cwd):\n"
    "            print(\"DENY\\tcd\\tlegacy policy blocks entering product root\")\n"
    "            raise SystemExit\n"
)
if needle not in source:
    raise SystemExit("cd mutant patch anchor not found")
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
if [ ! -f "$CD_MUTANT_HOOK" ] || cmp -s "$PARSER" "$CD_MUTANT_HOOK.parser"; then
  echo "FAIL: cd mutant not generated" >&2
  exit 1
fi
chmod +x "$CD_MUTANT_HOOK"
cp "$CD_NO_ADVANCE_MUTANT_HOOK.extra" "$CD_MUTANT_HOOK.extra"

(
  expect_allowed cd-redirection-failability-mutant run_bash_hook "$CD_MUTANT_HOOK" "cd $ops 2>/dev/null && printf ok > $ops/out.txt"
) >/dev/null 2>&1
cd_mutant_exit=$?
(
  expect_allowed cd-redirection-failability-restored run_bash_hook "$HOOK" "cd $ops 2>/dev/null && printf ok > $ops/out.txt"
)
cd_restored_exit=$?
[ "$cd_mutant_exit" -eq 1 ] || { echo "FAIL: cd failability mutant exit expected 1 got $cd_mutant_exit" >&2; exit 1; }
[ "$cd_restored_exit" -eq 0 ] || { echo "FAIL: cd failability restored exit expected 0 got $cd_restored_exit" >&2; exit 1; }
echo "PASS: cd failability mutant exit code $cd_mutant_exit"
echo "PASS: cd failability restored exit code $cd_restored_exit"

# Round two: a mutant that reverts just the sentinel check back to a bare
# digit regex reproduces the fd-adjacency bug on its own, independent of the
# rest of the cd-redirection feature the mutant above already covers.
DIGIT_MUTANT_HOOK="$TMP/product-path-guard-digit-mutant.sh"
python3 - "$PARSER" "$HOOK" "$DIGIT_MUTANT_HOOK" <<'PY'
import pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = (
    "        if FD_SENTINEL_RE.match(token) and index + 1 < len(parts) and (\n"
    "            parts[index + 1] in CD_OUTPUT_REDIRECTION_OPERATORS\n"
    "            or parts[index + 1] in CD_INPUT_REDIRECTION_OPERATORS\n"
    "        ):\n"
    "            index += 1\n"
    "            continue\n"
)
replacement = (
    "        if re.match(r\"^[0-9]+$\", token) and index + 1 < len(parts) and (\n"
    "            parts[index + 1] in CD_OUTPUT_REDIRECTION_OPERATORS\n"
    "            or parts[index + 1] in CD_INPUT_REDIRECTION_OPERATORS\n"
    "        ):\n"
    "            index += 1\n"
    "            continue\n"
)
if needle not in source:
    raise SystemExit("digit mutant patch anchor not found")
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
if [ ! -f "$DIGIT_MUTANT_HOOK" ] || cmp -s "$PARSER" "$DIGIT_MUTANT_HOOK.parser"; then
  echo "FAIL: digit mutant not generated" >&2
  exit 1
fi
chmod +x "$DIGIT_MUTANT_HOOK"
cp "$CD_NO_ADVANCE_MUTANT_HOOK.extra" "$DIGIT_MUTANT_HOOK.extra"

(
  expect_blocked cd-fd-adjacency-failability-mutant run_bash_hook "$DIGIT_MUTANT_HOOK" "cd $ops 2 > /dev/null" "$product"
) >/dev/null 2>&1
digit_mutant_exit=$?
(
  expect_blocked cd-fd-adjacency-failability-restored run_bash_hook "$HOOK" "cd $ops 2 > /dev/null" "$product"
)
digit_restored_exit=$?
[ "$digit_mutant_exit" -eq 1 ] || { echo "FAIL: cd fd-adjacency mutant exit expected 1 got $digit_mutant_exit" >&2; exit 1; }
[ "$digit_restored_exit" -eq 0 ] || { echo "FAIL: cd fd-adjacency restored exit expected 0 got $digit_restored_exit" >&2; exit 1; }
echo "PASS: cd fd-adjacency failability mutant exit code $digit_mutant_exit"
echo "PASS: cd fd-adjacency failability restored exit code $digit_restored_exit"

# Round five: legacy mode already denies any cd into a product root, with or
# without a redirection, so a redirection-bearing cd into the root was always
# covered there. Fail-closed mode skips that legacy check, and round four
# left the simulated cwd outside the root on a redirection-bearing cd, so the
# cd itself passed unmodeled while the real shell still moved in; a relative
# write right after then resolved against the stale (outside) simulated cwd
# instead of the real (inside) one. The new check denies that shape in every
# mode, right where target_cwd is computed.
allowlist_step 3
expect_blocked strict-cd-redirection-into-root-blocked run_bash_strict "cd $product >/dev/null ; touch pwned.txt" "$ops"
expect_verdict block strict-cd-redirection-into-root-blocked
grep -q "redirection-bearing cd into a product root cannot be modeled" "$TMP/stderr" || { echo "FAIL: strict-cd-redirection-into-root-blocked missing new denial message" >&2; cat "$TMP/stderr" >&2; exit 1; }
# Same shape without a redirection is unaffected by this round: cd already
# advances the simulated cwd into the root (fail-closed mode has no legacy
# check to stop it), and the touch segment that follows is still denied by
# the pre-existing write-capable check once it lands there.
expect_blocked strict-cd-no-redirection-into-root-write-blocked run_bash_strict "cd $product ; touch pwned.txt" "$ops"
expect_verdict block strict-cd-no-redirection-into-root-write-blocked
expect_blocked legacy-cd-redirection-into-root-blocked run_bash "cd $product >/dev/null ; touch pwned.txt" "$ops"
expect_verdict block legacy-cd-redirection-into-root-blocked

CD_REDIRECTION_ROOT_MUTANT_HOOK="$TMP/product-path-guard-cd-redirection-root-mutant.sh"
python3 - "$PARSER" "$HOOK" "$CD_REDIRECTION_ROOT_MUTANT_HOOK" <<'PY'
import pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = (
    "        target_cwd=resolve(current_cwd, operands[1])\n"
    "        if had_redirection and under(target_cwd):\n"
    "            print(\"DENY\\tcd\\tredirection-bearing cd into a product root cannot be modeled\")\n"
    "            raise SystemExit\n"
    "        if os.environ[\"FAIL_CLOSED\"] != \"1\" and under(target_cwd):\n"
)
replacement = (
    "        target_cwd=resolve(current_cwd, operands[1])\n"
    "        if os.environ[\"FAIL_CLOSED\"] != \"1\" and under(target_cwd):\n"
)
if needle not in source:
    raise SystemExit("cd redirection root mutant patch anchor not found")
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
if [ ! -f "$CD_REDIRECTION_ROOT_MUTANT_HOOK" ] || cmp -s "$PARSER" "$CD_REDIRECTION_ROOT_MUTANT_HOOK.parser"; then
  echo "FAIL: cd redirection root mutant not generated" >&2
  exit 1
fi
chmod +x "$CD_REDIRECTION_ROOT_MUTANT_HOOK"
cp "$CD_NO_ADVANCE_MUTANT_HOOK.extra" "$CD_REDIRECTION_ROOT_MUTANT_HOOK.extra"

(
  expect_blocked cd-redirection-root-failability-mutant run_bash_hook_strict "$CD_REDIRECTION_ROOT_MUTANT_HOOK" "cd $product >/dev/null ; touch pwned.txt" "$ops"
) >/dev/null 2>&1
redirection_root_mutant_exit=$?
(
  expect_blocked cd-redirection-root-failability-restored run_bash_hook_strict "$HOOK" "cd $product >/dev/null ; touch pwned.txt" "$ops"
)
redirection_root_restored_exit=$?
[ "$redirection_root_mutant_exit" -eq 1 ] || { echo "FAIL: cd redirection root mutant exit expected 1 got $redirection_root_mutant_exit" >&2; exit 1; }
[ "$redirection_root_restored_exit" -eq 0 ] || { echo "FAIL: cd redirection root restored exit expected 0 got $redirection_root_restored_exit" >&2; exit 1; }
echo "PASS: cd redirection root failability mutant exit code $redirection_root_mutant_exit"
echo "PASS: cd redirection root failability restored exit code $redirection_root_restored_exit"
}

group_10_newline_config() {
seed_allowlist 3
# Shape 5: only an unquoted, unescaped newline separates commands. shlex
# strips quotes, so a quoted newline argument used to come out as the same
# token as a real separator and split `touch` from its product path; a
# backslash newline is a line continuation bash removes. Each case runs in
# both modes, then against a mutant copy of the guard that must fail it.
make_newline_mutant() {
  local out="$1"
  shift
  python3 - "$PARSER" "$HOOK" "$out" "$@" <<'PY'
import pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
pairs = sys.argv[4:]
for needle, replacement in zip(pairs[0::2], pairs[1::2]):
    if source.count(needle) != 1:
        raise SystemExit("newline mutant anchor not found exactly once: " + needle)
    source = source.replace(needle, replacement, 1)
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source, encoding="utf-8")
PY
  chmod +x "$out"
}
# Mutant: an unquoted newline is treated as whitespace, so only newline
# handling changes and the separated write disappears from classification.
NL_TOKEN_MUTANT_HOOK="$TMP/product-path-guard-newline-token-mutant.sh"
make_newline_mutant "$NL_TOKEN_MUTANT_HOOK" \
  '            out.append(" ; ")' '            out.append(" ")'
# Mutant: quoted newline tokens are changed into separators. This admits both
# quoted rows while leaving unquoted separators and ordinary writes unchanged.
NL_QUOTED_MUTANT_HOOK="$TMP/product-path-guard-newline-quoted-mutant.sh"
make_newline_mutant "$NL_QUOTED_MUTANT_HOOK" \
  '    tokens=join_home_expansion_tokens(list(lexer))' '    tokens=[";" if "\n" in t else t for t in join_home_expansion_tokens(list(lexer))]'
# Mutant: a backslash newline is kept instead of removed as a continuation.
NL_CONT_MUTANT_HOOK="$TMP/product-path-guard-newline-continuation-mutant.sh"
make_newline_mutant "$NL_CONT_MUTANT_HOOK" 'if i + 1 < n and text[i + 1] == "\n":' 'if False:'
# Mutant: an unquoted newline no longer separates.
NL_SEP_MUTANT_HOOK="$TMP/product-path-guard-newline-separator-mutant.sh"
make_newline_mutant "$NL_SEP_MUTANT_HOOK" '            out.append(" ; ")' '            out.append(" ")'
# Mutant: an over-correction that refuses any quoted newline.
NL_DENY_MUTANT_HOOK="$TMP/product-path-guard-newline-deny-mutant.sh"
make_newline_mutant "$NL_DENY_MUTANT_HOOK" '        out.append(ch)
        i += 1
    return "".join(out)
def has_ansi_c_quote_opener' '        if ch == "\n":
            raise ValueError("quoted newline")
        out.append(ch)
        i += 1
    return "".join(out)
def mark_attached_cd_fds'
for newline_mutant in "$NL_TOKEN_MUTANT_HOOK" "$NL_QUOTED_MUTANT_HOOK" "$NL_CONT_MUTANT_HOOK" "$NL_SEP_MUTANT_HOOK" "$NL_DENY_MUTANT_HOOK"; do
  printf '%s\n' 'print("ABSTAIN")' >"$newline_mutant.extra"
done

expect_newline_case() {
  local want="$1" label="$2" command="$3" mutant="$4" mutant_exit
  if [ "$want" = block ]; then
    expect_blocked "$label" run_bash "$command" "$ops"
    expect_verdict block "$label"
    expect_blocked "$label-fail-closed" run_bash_strict "$command" "$ops"
    expect_verdict block "$label-fail-closed"
    ( expect_blocked "$label-mutant" run_bash_hook "$mutant" "$command" "$ops" ) >/dev/null 2>&1
    mutant_exit=$?
  else
    expect_allowed "$label" run_bash "$command" "$ops"
    expect_verdict pass "$label"
    expect_allowed "$label-fail-closed" run_bash_strict "$command" "$ops"
    expect_verdict pass "$label-fail-closed"
    ( expect_allowed "$label-mutant" run_bash_hook "$mutant" "$command" "$ops" ) >/dev/null 2>&1
    mutant_exit=$?
  fi
  [ "$mutant_exit" -eq 1 ] || { echo "FAIL: $label mutant exit expected 1 got $mutant_exit" >&2; exit 1; }
  echo "PASS: $label failability mutant exit code $mutant_exit"
}
expect_newline_real_case() {
  local label="$1" command="$2"
  expect_blocked "$label" run_bash "$command" "$ops"
  expect_verdict block "$label"
  expect_blocked "$label-fail-closed" run_bash_strict "$command" "$ops"
  expect_verdict block "$label-fail-closed"
}
expect_quoted_newline_case() {
  local label="$1" command="$2" mutant_log mutant_exit mutant_fail_line
  expect_newline_real_case "$label" "$command"
  mutant_log="$TMP/$label-mutant.log"
  (
    expect_blocked "$label-mutant" run_bash_hook "$NL_QUOTED_MUTANT_HOOK" "$command" "$ops"
  ) >"$mutant_log" 2>&1
  mutant_exit=$?
  mutant_fail_line=$(grep -m1 '^FAIL:' "$mutant_log" || true)
  [ "$mutant_exit" -eq 1 ] && [ -n "$mutant_fail_line" ] || {
    echo "FAIL: $label quoted-newline mutant did not admit the row" >&2
    cat "$mutant_log" >&2
    exit 1
  }
  echo "PASS: $label fails on quoted-newline mutant: $mutant_fail_line"
}
expect_quoted_newline_case single-quoted-newline-then-product-write "touch '$NL' $product/nl-single"
expect_quoted_newline_case double-quoted-newline-then-product-write "touch \"$NL\" $product/nl-double"
expect_newline_case block backslash-newline-continuation-product-write "touch \\$NL$product/nl-continued" "$NL_CONT_MUTANT_HOOK"
expect_newline_case block unquoted-newline-then-product-write "true${NL}touch $product/nl-separate" "$NL_SEP_MUTANT_HOOK"
expect_newline_case allow quoted-newline-harmless-argument "echo '$NL' done" "$NL_DENY_MUTANT_HOOK"
expect_blocked newline-token-ordinary-product-write run_bash "touch $product/nl-plain" "$ops"
expect_verdict block newline-token-ordinary-product-write
(
  expect_blocked newline-token-ordinary-product-write-mutant run_bash_hook "$NL_TOKEN_MUTANT_HOOK" "touch $product/nl-plain" "$ops"
)
ordinary_newline_mutant_exit=$?
[ "$ordinary_newline_mutant_exit" -eq 0 ] || {
  echo "FAIL: newline-token mutant changed ordinary product-write handling" >&2
  exit 1
}
echo "PASS: newline-token mutant preserves ordinary product-write refusal"

printf '{"product_repo":"relative/product"}\n' >"$TMP/bad-schema.json"
expect_blocked bad-schema run_file_config "$TMP/bad-schema.json" "$ops/file.txt"
expect_verdict block bad-schema
expect_blocked missing-config run_file_config "$TMP/missing.json" "$ops/file.txt"
expect_verdict block missing-config
printf '{"master_host_runtime":"claude","product_repositories":["%s"],"product_repo":"%s"}\n' "$product" "$product_legacy" >"$TMP/runtime-both.json"
expect_allowed both-fields-warning-outside run_file_config "$TMP/runtime-both.json" "$ops/file.txt"
expect_verdict pass both-fields-warning-outside
grep -q "configuration warning: product_repositories and product_repo are both set" "$TMP/stderr" || { echo "FAIL: both-fields-warning-outside missing configuration warning" >&2; cat "$TMP/stderr" >&2; exit 1; }
printf '{"master_host_runtime":"claude","product_repositories":["%s"],"product_repo":"relative/product"}\n' "$product" >"$TMP/runtime-both-malformed.json"
expect_blocked both-fields-malformed-legacy-blocked run_file_config "$TMP/runtime-both-malformed.json" "$ops/file.txt"
expect_verdict block both-fields-malformed-legacy-blocked
grep -q "cannot load product_repositories" "$TMP/stderr" || { echo "FAIL: both-fields-malformed-legacy-blocked missing load failure message" >&2; cat "$TMP/stderr" >&2; exit 1; }

orchestrator_root="$TMP/orchestrator-root"
stamped_ops="$TMP/stamped-ops"
stamped_hook="$TMP/product-path-guard-stamped.sh"
old_template_hook="$TMP/product-path-guard-old-template.sh"
old_template_stamped_hook="$TMP/product-path-guard-old-template-stamped.sh"
stamped_runtime_config="$stamped_ops/config/instance-runtime.json"
mkdir -p "$orchestrator_root" "$stamped_ops/config"
printf '{"master_host_runtime":"claude","product_repositories":["%s"]}\n' "$product" >"$stamped_runtime_config"
ops_repo_token="{""{OPS_REPO}}"
if ! ops_repo_anchor="$(python3 - "$HOOK" "$ops_repo_token" <<'PY'
from pathlib import Path
import re
import sys

text = Path(sys.argv[1]).read_text(encoding="utf-8")
pattern = re.compile(r'^[ \t]*INSTANCE_RUNTIME_CONFIG="(.+)/config/instance-runtime\.json"[ \t]*$')
matches = []
in_default_branch = False
for line in text.splitlines():
    stripped = line.strip()
    if stripped == "else" and not in_default_branch:
        in_default_branch = True
        continue
    if stripped == "fi" and in_default_branch:
        in_default_branch = False
        continue
    if in_default_branch:
        match = pattern.fullmatch(line)
        if match:
            matches.append(line)

if len(matches) != 1:
    raise SystemExit(1)
captured_root = pattern.fullmatch(matches[0]).group(1)
hook_path = Path(sys.argv[1])
rendered_roots = {
    str(hook_path.absolute().parents[2]),
    str(hook_path.resolve().parents[2]),
}
configured_ops = Path(captured_root)
if captured_root not in {sys.argv[2], *rendered_roots} and not (
    configured_ops.is_absolute()
    and (configured_ops / "scripts" / "hooks" / "product-path-guard.sh").is_file()
):
    raise SystemExit(
        f"default INSTANCE_RUNTIME_CONFIG root is {captured_root!r}; "
        f"expected the OPS_REPO token, a rendered ops root, or an installed ops root in {sorted(rendered_roots)!r}"
    )
print(matches[0])
PY
)"; then
  echo "FAIL: expected exactly one default INSTANCE_RUNTIME_CONFIG line in hook" >&2
  exit 1
fi
python3 - "$HOOK" "$stamped_hook" "$ops_repo_anchor" "$stamped_runtime_config" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
anchor = sys.argv[3]
if source.count(anchor) != 1:
    raise SystemExit("stamped hook default anchor not found exactly once")
indent = anchor[: len(anchor) - len(anchor.lstrip())]
replacement = f'{indent}INSTANCE_RUNTIME_CONFIG="{sys.argv[4]}"'
rendered = source.replace(anchor, replacement, 1)
Path(sys.argv[2]).write_text(rendered, encoding="utf-8")
PY
if cmp -s "$HOOK" "$stamped_hook"; then
  echo "FAIL: stamped hook did not replace its placeholder anchor" >&2
  exit 1
fi
chmod +x "$stamped_hook"
cp "$PARSER" "$(dirname "$stamped_hook")/product_path_guard.py"
cp "$EXTRA_PARSER" "$(dirname "$stamped_hook")/$EXTRA_PARSER_NAME"
expect_allowed stamped-ops-root-default-config run_bash_default_config "ls" "$ops" "$stamped_hook"
expect_verdict pass stamped-ops-root-default-config

# The old template sent this lookup to the orchestrator checkout. Keep the
# two roots separate so the old default demonstrably cannot find the ops copy.
python3 - "$HOOK" "$old_template_hook" "$ops_repo_anchor" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
anchor = sys.argv[3]
if source.count(anchor) != 1:
    raise SystemExit("old-template hook default anchor not found exactly once")
indent = anchor[: len(anchor) - len(anchor.lstrip())]
runtime_root_token = "{" + "{RUNTIME_ROOT}" + "}"
replacement = f'{indent}INSTANCE_RUNTIME_CONFIG="{runtime_root_token}/config/instance-runtime.json"'
old = source.replace(anchor, replacement, 1)
Path(sys.argv[2]).write_text(old, encoding="utf-8")
PY
python3 - "$old_template_hook" "$old_template_stamped_hook" "$orchestrator_root" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
runtime_root_token = "{" + "{RUNTIME_ROOT}" + "}"
rendered = source.replace(runtime_root_token, sys.argv[3])
Path(sys.argv[2]).write_text(rendered, encoding="utf-8")
PY
chmod +x "$old_template_stamped_hook"
expect_blocked old-template-runtime-root-default-config run_bash_default_config "ls" "$ops" "$old_template_stamped_hook"
expect_verdict block old-template-runtime-root-default-config
grep -q "$orchestrator_root/config/instance-runtime.json" "$TMP/stderr" || {
  echo "FAIL: old-template fixture did not show its orchestrator-root lookup" >&2
  cat "$TMP/stderr" >&2
  exit 1
}
echo "PASS: old-template runtime-root fixture was rejected with separate ops and orchestrator roots"

mutant_source="$TMP/product-path-guard-mutant-source.sh"
mutant_installed_hook="$TMP/product-path-guard-mutant-installed.sh"
python3 - "$HOOK" "$mutant_source" "$ops_repo_anchor" <<'PY'
from pathlib import Path
import sys
import re

source = Path(sys.argv[1]).read_text(encoding="utf-8")
needle = 'if [[ "$INSTANCE_RUNTIME_CONFIG" == *"$ops_repo_token"* ]]; then'
match = re.fullmatch(r'[ \t]*INSTANCE_RUNTIME_CONFIG="(.+)/config/instance-runtime\.json"[ \t]*', sys.argv[3])
if not match:
    raise SystemExit("FAIL: runtime-root sentinel mutant default anchor is malformed")
replacement = f'if [[ "$INSTANCE_RUNTIME_CONFIG" == *"{match.group(1)}"* ]]; then'
if source.count(needle) != 1:
    raise SystemExit("FAIL: runtime-root sentinel mutant anchor not found exactly once")
Path(sys.argv[2]).write_text(source.replace(needle, replacement, 1), encoding="utf-8")
PY
python3 - "$mutant_source" "$mutant_installed_hook" "$ops_repo_anchor" "$stamped_runtime_config" "$ops_repo_token" <<'PY'
from pathlib import Path
import sys
import re

source = Path(sys.argv[1]).read_text(encoding="utf-8")
anchor = sys.argv[3]
if source.count(anchor) != 1:
    raise SystemExit("mutant installed hook default anchor not found exactly once")
match = re.fullmatch(r'[ \t]*INSTANCE_RUNTIME_CONFIG="(.+)/config/instance-runtime\.json"[ \t]*', anchor)
if not match:
    raise SystemExit("mutant installed hook default anchor is malformed")
indent = anchor[: len(anchor) - len(anchor.lstrip())]
replacement = f'{indent}INSTANCE_RUNTIME_CONFIG="{sys.argv[4]}"'
rendered = source.replace(anchor, replacement, 1)
rendered = rendered.replace(sys.argv[5], sys.argv[4]).replace(match.group(1), sys.argv[4])
Path(sys.argv[2]).write_text(rendered, encoding="utf-8")
PY
if cmp -s "$mutant_source" "$mutant_installed_hook"; then
  echo "FAIL: mutant installed hook did not replace its placeholder anchor" >&2
  exit 1
fi
chmod +x "$mutant_installed_hook"
cp "$PARSER" "$(dirname "$mutant_installed_hook")/product_path_guard.py"
(
  expect_allowed failability-substituted-ops-repo-default-config run_bash_default_config "ls" "$ops" "$mutant_installed_hook"
) >/dev/null 2>&1
mutant_exit=$?
(
  expect_allowed failability-substituted-ops-repo-default-config run_bash_default_config "ls" "$ops" "$stamped_hook"
)
restored_exit=$?
[ "$mutant_exit" -eq 1 ] || { echo "FAIL: failability ops-repo mutant exit expected 1 got $mutant_exit" >&2; exit 1; }
[ "$restored_exit" -eq 0 ] || { echo "FAIL: failability ops-repo restored exit expected 0 got $restored_exit" >&2; exit 1; }
echo "PASS: failability: substituted ops-repo mutant exit $mutant_exit, restored exit $restored_exit"

# The source hook carries the OPS_REPO sentinel, so a default configuration
# must be refused before any command classification. Rendered copies replace
# this source-only sentinel, so the assertion is skipped there.
if grep -q "{""{OPS_REPO}}" "$HOOK"; then
  expect_blocked unsubstituted-runtime-root-token run_bash_default_config "ls" "$ops"
  expect_verdict block unsubstituted-runtime-root-token
  grep -q "{""{OPS_REPO}}" "$TMP/stderr" || { echo "FAIL: unsubstituted-runtime-root-token missing token name" >&2; exit 1; }
  grep -q "MOGUI_INSTANCE_RUNTIME_CONFIG" "$TMP/stderr" || { echo "FAIL: unsubstituted-runtime-root-token missing override name" >&2; exit 1; }
else
  echo "SKIP: unsubstituted-runtime-root-token (OPS_REPO sentinel is substituted in this rendered hook)"
fi
}

group_11_installed_hook() {
INSTALL_TEMPLATE="$TMP/template-apply-parser-template"
INSTALL_OPS="$TMP/template-apply-parser-ops"
INSTALL_HOME="$TMP/template-apply-home"
INSTALL_HOOK="$INSTALL_OPS/scripts/hooks/product-path-guard.sh"
INSTALL_PARSER="$INSTALL_OPS/scripts/hooks/product_path_guard.py"
INSTALL_RUNTIME="$INSTALL_OPS/config/instance-runtime.json"
mkdir -p "$INSTALL_TEMPLATE/scripts/hooks" "$INSTALL_OPS/config" "$INSTALL_HOME"
cp "$HOOK" "$INSTALL_TEMPLATE/scripts/hooks/product-path-guard.sh"
cp "$PARSER" "$INSTALL_TEMPLATE/scripts/hooks/product_path_guard.py"
cp "$EXTRA_PARSER" "$INSTALL_TEMPLATE/scripts/hooks/$EXTRA_PARSER_NAME"
printf '%s\n' '{"template_version":"v0.0.0","files":["scripts/hooks/product-path-guard.sh","scripts/hooks/product_path_guard.py","scripts/hooks/product_path_guard_extra.py"]}' >"$INSTALL_TEMPLATE/MANIFEST.json"
template_apply_output="$TMP/template-apply-parser-install.json"
if ! python3 "$ROOT/scripts/template-apply" \
  --ops "$INSTALL_OPS" \
  --template "$INSTALL_TEMPLATE" \
  --placeholder "OPS_REPO=$INSTALL_OPS" \
  --write \
  --confirm-input apply \
  --json >"$template_apply_output" 2>"$TMP/template-apply-parser-install.stderr"; then
  echo "FAIL: template-apply parser install failed" >&2
  cat "$TMP/template-apply-parser-install.stderr" >&2
  exit 1
fi
python3 - "$INSTALL_HOOK" "$INSTALL_PARSER" <<'PY'
import os
import stat
import sys
for name in sys.argv[1:]:
    if stat.S_IMODE(os.stat(name).st_mode) != 0o755:
        raise SystemExit(f"FAIL: installed hook asset mode is not 755: {name}")
PY
printf '{"master_host_runtime":"claude","product_repositories":["%s"]}\n' "$product" >"$INSTALL_RUNTIME"
run_installed_hook() {
  local command="$1"
  local working_directory="${2:-$ops}"
  python3 - "$command" "$working_directory" <<'PY' | HOME="$INSTALL_HOME" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_PRODUCT_GUARD_ALLOWLIST=/dev/null MOGUI_EVENT_LOG="$INSTALL_HOME/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$INSTALL_RUNTIME" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$INSTALL_HOOK" >/dev/null 2>"$TMP/installed-hook.stderr"
import json, sys
print(json.dumps({"tool_input": {"command": sys.argv[1], "working_directory": sys.argv[2]}}))
PY
}
run_installed_hook "touch $product/installed-template-apply-write" "$ops"
installed_write_rc=$?
[ "$installed_write_rc" -eq 2 ] || { echo "FAIL: installed hook write rc expected 2 got $installed_write_rc" >&2; cat "$TMP/installed-hook.stderr" >&2; exit 1; }
echo "PASS: installed hook refused product write (rc=2)"
run_installed_hook "ls $product" "$ops"
installed_read_rc=$?
[ "$installed_read_rc" -eq 0 ] || { echo "FAIL: installed hook read rc expected 0 got $installed_read_rc" >&2; cat "$TMP/installed-hook.stderr" >&2; exit 1; }
echo "PASS: installed hook admitted product read (rc=0)"
echo "PASS: template-apply installed parser and hook with mode 755"

}

group_12_ansic() {
seed_allowlist 3
# ANSI-C quoting: bash reads $' as an ANSI-C quote opener, where \' is an
# escaped quote, while the pre-lexers and shlex read plain single quoting, so
# `ls $'\''<LF>touch <product>` lexed as one harmless word while bash ran the
# touch. The guard denies an opener outside single quotes, double quotes, and
# comments as unparseable, the same rule as every other unparseable input: in both
# modes and whatever the cwd or target, so even a harmless $'a' is denied.
# Each case runs in both modes, then again against a mutant that must fail it.
allowlist_step 4
ansic_cases() {
  local hook="$1"
  local repro="ls \$${SQ}\\${SQ}${SQ}${LF}touch $product/ansic.txt${LF}#${SQ}"
  local escaped_then_newline="ls \$${SQ}\\${SQ}${SQ}${LF}touch $product/ansic.txt"
  local harmless="ls \$${SQ}a${SQ}"
  local comment_apostrophe="ls # don${SQ}t${LF}${repro}"
  local heredoc_apostrophe="ls <<EOF${LF}don${SQ}t${LF}EOF${LF}${repro}"
  local runner mode
  for runner in run_bash_hook run_bash_hook_strict; do
    mode=${runner#run_bash_hook}; mode=${mode:-_legacy}
    expect_blocked "ansic-repro$mode" "$runner" "$hook" "$repro" "$ops"
    grep -q "ansi-c quote" "$TMP/stderr" || { echo "FAIL: ansic-repro$mode missing ansi-c quote reason" >&2; exit 1; }
    expect_blocked "ansic-escaped-then-newline$mode" "$runner" "$hook" "$escaped_then_newline" "$ops"
    grep -q "ansi-c quote" "$TMP/stderr" || { echo "FAIL: ansic-escaped-then-newline$mode missing ansi-c quote reason" >&2; exit 1; }
    expect_blocked "ansic-harmless-denied$mode" "$runner" "$hook" "$harmless" "$ops"
    grep -q "ansi-c quote" "$TMP/stderr" || { echo "FAIL: ansic-harmless-denied$mode missing ansi-c quote reason" >&2; exit 1; }
    expect_blocked "ansic-comment-apostrophe$mode" "$runner" "$hook" "$comment_apostrophe" "$ops"
    grep -q "ansi-c quote" "$TMP/stderr" || { echo "FAIL: ansic-comment-apostrophe$mode missing ansi-c quote reason" >&2; exit 1; }
    expect_blocked "ansic-heredoc-apostrophe$mode" "$runner" "$hook" "$heredoc_apostrophe" "$ops"
    grep -q "ansi-c quote" "$TMP/stderr" || { echo "FAIL: ansic-heredoc-apostrophe$mode missing ansi-c quote reason" >&2; exit 1; }
    expect_allowed "ansic-single-quoted-dollar-allowed$mode" "$runner" "$hook" "ls ${SQ}\$${SQ}" "$ops"
    expect_allowed "ansic-regex-end-anchor-allowed$mode" "$runner" "$hook" "grep -v ${SQ}^\\s*\$${SQ} $ops/none.txt" "$ops"
    expect_allowed "ansic-double-quoted-allowed$mode" "$runner" "$hook" "ls \"a\$${SQ}b\"" "$ops"
    expect_allowed "ansic-escaped-dollar-allowed$mode" "$runner" "$hook" "ls \\\$${SQ}a${SQ}" "$ops"
    expect_allowed "ansic-heredoc-body-allowed$mode" "$runner" "$hook" "ls <<${SQ}EOF${SQ}${LF}printf \$${SQ}a\\n${SQ}${LF}EOF" "$ops"
  done
}
ansic_cases "$HOOK"
# Each mutant changes one piece of the detector and must fail at least one
# case above: no check at all (repro, escaped-then-newline, harmless), a
# detector that never enters a single-quoted span (single-quoted $ and the
# regex anchor), one that ignores double quotes (double-quoted), one that
# ignores a backslash before the $ (escaped $), one that never enters a
# comment (comment apostrophe), one that checks only the raw text (heredoc
# apostrophe), and one that also checks the raw text (heredoc body).
ansic_mutant() {
  local name="$1" needle="$2" replacement="$3" mutant="$TMP/product-path-guard-ansic-$1-mutant.sh" rc
  NEEDLE="$needle" REPLACEMENT="$replacement" python3 - "$PARSER" "$HOOK" "$mutant" <<'PY'
import os, pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = os.environ["NEEDLE"]
if source.count(needle) != 1:
    raise SystemExit("ansic mutant patch anchor not found")
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source.replace(needle, os.environ["REPLACEMENT"], 1), encoding="utf-8")
PY
  [ -f "$mutant" ] && ! cmp -s "$PARSER" "$mutant.parser" || { echo "FAIL: ansic $name mutant not generated" >&2; exit 1; }
  chmod +x "$mutant"
  # Without its own copy the mutant would fail every row at parser_startup.
  cp "$ROOT/scripts/hooks/$EXTRA_PARSER_NAME" "$mutant.extra"
  ( ansic_cases "$mutant" ) >/dev/null 2>&1
  rc=$?
  [ "$rc" -eq 1 ] || { echo "FAIL: ansic $name mutant exit expected 1 got $rc" >&2; exit 1; }
  echo "PASS: ansic $name mutant fails (exit $rc)"
}
ansic_mutant no-check \
  "if has_ansi_c_quote_opener(heredoc_stripped_command):" \
  "if False:"
ansic_mutant no-single-span \
  "            else:
                in_single=True
        elif ch == chr(34):" \
  "            else:
                pass
        elif ch == chr(34):"
ansic_mutant no-double-quote \
  "            if in_double:
                pass
            elif prev == \"\$\" and not prev_escaped:" \
  "            if False:
                pass
            elif prev == \"\$\" and not prev_escaped:"
ansic_mutant no-escaped-dollar \
  "            elif prev == \"\$\" and not prev_escaped:" \
  "            elif prev == \"\$\":"
ansic_mutant no-comment \
  "\">\") and not prev_escaped:
            in_comment=True" \
  "\">\") and not prev_escaped:
            pass"
ansic_mutant raw-only \
  "if has_ansi_c_quote_opener(heredoc_stripped_command):" \
  "if has_ansi_c_quote_opener(command):"
ansic_mutant raw-too \
  "if has_ansi_c_quote_opener(heredoc_stripped_command):" \
  "if has_ansi_c_quote_opener(command) or has_ansi_c_quote_opener(heredoc_stripped_command):"
}

group_13_heredoc_body() {
seed_allowlist 4
# Three more lexer divergences:
# - a line continuation between $ and its quote ($\<LF>'...'): bash removes
#   the backslash newline before reading quotes, so the opener re-forms;
#   blocked in both modes.
# - an escaped heredoc operator (ls \<<EOF): bash reads a literal < and an
#   input redirection, so the next lines run as ordinary commands instead of
#   a heredoc body; blocked in both modes.
# - an unquoted-delimiter heredoc body with $( or a backtick: bash expands
#   it, so it is denied as unparseable instead of stripped as data. A line
#   continuation inside the body is removed first, matching bash's own
#   removal. A bare ${...} alone runs no code and does not trigger this on
#   its own. Under FAIL_CLOSED the opener denies outright; in legacy mode it
#   is admitted unless the same root/cd/redirect scrutiny applied to an
#   interpreter-fed heredoc body finds a write.
# A quoted delimiter keeps its body literal, and a plain body still passes;
# after an even run of backslashes the operator is real, so its body is data.
heredoc3_cases() {
  local hook="$1"
  local continuation="ls \$\\${LF}${SQ}\\${SQ}${SQ}${LF}touch $product/h3.txt${LF}#${SQ}"
  local escaped_heredoc="ls \\<<EOF${LF}touch $product/h3.txt${LF}EOF"
  local even_backslash_heredoc="ls \\\\<<EOF${LF}touch $product/h3.txt${LF}EOF"
  local body_continuation="\$\\${LF}(touch $product_real/h3.txt)"
  # Distinct from body_continuation: same backslash-newline opener
  # reformation, but naming the symlinked root spelling instead of the
  # realpath one, so the two continuation cases are not the same assertion
  # under two names.
  local body_continuation_symlink="\$\\${LF}(touch $link/h3.txt)"
  local body_no_root="today \$(date)"
  local body_param="\${X:-\$HOME}"
  local root_parent="$TMP/workspace"
  local runner mode kind body spelling root_body root_cwd
  for runner in run_bash_hook run_bash_hook_strict; do
    mode=${runner#run_bash_hook}; mode=${mode:-_legacy}
    expect_blocked "continuation-ansic$mode" "$runner" "$hook" "$continuation" "$ops"
    grep -q "ansi-c quote" "$TMP/stderr" || { echo "FAIL: continuation-ansic$mode missing ansi-c quote reason" >&2; exit 1; }
    expect_blocked "escaped-heredoc-operator$mode" "$runner" "$hook" "$escaped_heredoc" "$ops"
    expect_allowed "even-backslash-heredoc-operator$mode" "$runner" "$hook" "$even_backslash_heredoc" "$ops"
    for kind in cmdsubst backtick paramtransform; do
      case "$kind" in
        cmdsubst) body="\$(touch $product_real/h3.txt)" ;;
        backtick) body="\`touch $product_real/h3.txt\`" ;;
        paramtransform) body="\${x@P} touch $product_real/h3.txt" ;;
      esac
      expect_blocked "unquoted-heredoc-$kind$mode" "$runner" "$hook" "ls <<EOF${LF}${body}${LF}EOF" "$ops"
      grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: unquoted-heredoc-$kind$mode missing heredoc body expansion reason" >&2; exit 1; }
    done
    expect_blocked "unquoted-heredoc-continuation$mode" "$runner" "$hook" "ls <<EOF${LF}${body_continuation}${LF}EOF" "$ops"
    grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: unquoted-heredoc-continuation$mode missing heredoc body expansion reason" >&2; exit 1; }
    expect_blocked "unquoted-heredoc-continuation-abs-root$mode" "$runner" "$hook" "ls <<EOF${LF}${body_continuation_symlink}${LF}EOF" "$ops"
    grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: unquoted-heredoc-continuation-abs-root$mode missing heredoc body expansion reason" >&2; exit 1; }
    expect_blocked "unquoted-heredoc-cmdsubst-cwd-in-root$mode" "$runner" "$hook" "ls <<EOF${LF}\$(touch h3.txt)${LF}EOF" "$product_real"
    grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: unquoted-heredoc-cmdsubst-cwd-in-root$mode missing heredoc body expansion reason" >&2; exit 1; }
    # A root test against the raw body text sees only the config's exact
    # realpath spelling. A symlinked spelling, ~/product, a bare relative
    # product/x with cwd beside the root, and ../product/x from a sibling
    # directory all resolve into the product root without that spelling
    # ever appearing, so each is its own case here. The quoted-space pair
    # covers the opposite failure: a root name with its own internal space
    # does contain the configured spelling, but the plain whitespace
    # tokenization used to split it into two fragments at that space before
    # either check ever saw the whole path.
    for spelling in symlink tilde relative relative-dot dotdot quoted-space-single quoted-space-double; do
      case "$spelling" in
        symlink)             root_body="\$(touch $link/root-spelling.txt)";                        root_cwd="$ops" ;;
        tilde)               root_body="\$(touch ~/product/root-spelling.txt)";                    root_cwd="$ops" ;;
        relative)             root_body="\$(touch product/root-spelling.txt)";                     root_cwd="$root_parent" ;;
        relative-dot)        root_body="\$(touch ./product/root-spelling.txt)";                    root_cwd="$root_parent" ;;
        dotdot)              root_body="\$(touch ../product/root-spelling.txt)";                   root_cwd="$ops" ;;
        quoted-space-single) root_body="\$(touch '$product_space_real/root-spelling.txt')";        root_cwd="$ops" ;;
        quoted-space-double) root_body="\$(touch \"$product_space_real/root-spelling.txt\")";      root_cwd="$ops" ;;
      esac
      expect_blocked "unquoted-heredoc-root-$spelling-spelling$mode" "$runner" "$hook" "ls <<EOF${LF}${root_body}${LF}EOF" "$root_cwd"
      grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: unquoted-heredoc-root-$spelling-spelling$mode missing heredoc body expansion reason" >&2; exit 1; }
    done
    if [ "$mode" = "_legacy" ]; then
      expect_allowed "unquoted-heredoc-no-root$mode" "$runner" "$hook" "ls <<EOF${LF}${body_no_root}${LF}EOF" "$ops"
    else
      expect_blocked "unquoted-heredoc-no-root$mode" "$runner" "$hook" "ls <<EOF${LF}${body_no_root}${LF}EOF" "$ops"
      grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: unquoted-heredoc-no-root$mode missing heredoc body expansion reason" >&2; exit 1; }
    fi
    expect_allowed "unquoted-heredoc-param$mode" "$runner" "$hook" "ls <<EOF${LF}${body_param}${LF}EOF" "$ops"
    expect_allowed "single-quoted-heredoc-cmdsubst$mode" "$runner" "$hook" "ls <<${SQ}EOF${SQ}${LF}\$(touch $product/h3.txt)${LF}EOF" "$ops"
    expect_allowed "double-quoted-heredoc-cmdsubst$mode" "$runner" "$hook" "ls <<\"EOF\"${LF}\$(touch $product/h3.txt)${LF}EOF" "$ops"
    expect_allowed "backslash-heredoc-cmdsubst$mode" "$runner" "$hook" "ls <<\\EOF${LF}\$(touch $product/h3.txt)${LF}EOF" "$ops"
    expect_allowed "plain-unquoted-heredoc$mode" "$runner" "$hook" "ls <<EOF${LF}hello \$HOME${LF}EOF" "$ops"
  done
}
heredoc3_cases "$HOOK"
# A cd earlier on the same line as the heredoc operator changes the directory
# a relative body path resolves against, and that cd token is on the operator
# line itself, not inside the stripped body the root/cd/redirect scrutiny
# above inspects. In legacy mode this is now treated as unresolvable, the
# same denial an unquoted root spelling gets, even though the body alone
# names no product root and the hook's own recorded cwd is not under one.
expect_blocked cd-before-heredoc-operator-cmdsubst run_bash "cd $TMP/workspace && cat <<EOF${LF}\$(touch product/x)${LF}EOF" "$ops"
expect_verdict block cd-before-heredoc-operator-cmdsubst
grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: cd-before-heredoc-operator-cmdsubst missing heredoc body expansion reason" >&2; exit 1; }
expect_blocked cd-before-heredoc-operator-interpreter run_bash "cd $TMP/workspace && python3 <<EOF${LF}open('product/x', 'w')${LF}EOF" "$ops"
expect_verdict block cd-before-heredoc-operator-interpreter
# Accepted cost of the cd-before-operator rule: an unrelated cd denies even a
# body naming no product root at all.
expect_blocked cd-before-heredoc-operator-unrelated-cd run_bash "cd /tmp && cat <<EOF${LF}\$(date)${LF}EOF" "$ops"
expect_verdict block cd-before-heredoc-operator-unrelated-cd
grep -q "heredoc body expansion" "$TMP/stderr" || { echo "FAIL: cd-before-heredoc-operator-unrelated-cd missing heredoc body expansion reason" >&2; exit 1; }
# A heredoc body expansion denial lands in the unresolved_target event-log
# bucket, the same one an unparseable command lands in.
heredoc_event_log_before=$(wc -l <"$TMP/home/.mogui/event-log.jsonl")
run_bash_hook "$HOOK" "ls <<EOF${LF}\$(touch $product_real/h3.txt)${LF}EOF" "$ops"
python3 - "$TMP/home/.mogui/event-log.jsonl" "$heredoc_event_log_before" <<'PY' || { echo "FAIL: heredoc body expansion event-log reason" >&2; exit 1; }
import json, sys
path, before = sys.argv[1], int(sys.argv[2])
record = json.loads(open(path, encoding="utf-8").readlines()[before])
if record.get("reason") != "unresolved_target":
    raise SystemExit(f"FAIL: heredoc body expansion event-log reason was {record.get('reason')!r}, expected unresolved_target")
PY
echo "PASS: heredoc-body-expansion-event-log-reason"
# Each mutant reverts or overshoots one fix and must fail the set above.
heredoc3_mutant() {
  local name="$1" needle="$2" replacement="$3" mutant="$TMP/product-path-guard-heredoc3-$1-mutant.sh" rc
  NEEDLE="$needle" REPLACEMENT="$replacement" python3 - "$PARSER" "$HOOK" "$mutant" <<'PY'
import os, pathlib, shutil, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
needle = os.environ["NEEDLE"]
if source.count(needle) != 1:
    raise SystemExit("heredoc3 mutant patch anchor not found")
mutant_hook = pathlib.Path(sys.argv[3])
shutil.copyfile(sys.argv[2], mutant_hook)
pathlib.Path(str(mutant_hook) + ".parser").write_text(source.replace(needle, os.environ["REPLACEMENT"], 1), encoding="utf-8")
PY
  [ -f "$mutant" ] && ! cmp -s "$PARSER" "$mutant.parser" || { echo "FAIL: heredoc3 $name mutant not generated" >&2; exit 1; }
  chmod +x "$mutant"
  cp "$ROOT/scripts/hooks/$EXTRA_PARSER_NAME" "$mutant.extra"
  ( heredoc3_cases "$mutant" ) >/dev/null 2>&1
  rc=$?
  [ "$rc" -eq 1 ] || { echo "FAIL: heredoc3 $name mutant exit expected 1 got $rc" >&2; exit 1; }
  echo "PASS: heredoc3 $name mutant fails (exit $rc)"
}
heredoc3_mutant no-continuation \
  "            if ch == \"\\n\":
                prev=before_backslash" \
  "            if False:
                prev=before_backslash"
heredoc3_mutant escaped-operator-is-heredoc \
  "        if backslashes % 2 == 1:" \
  "        if False:"
heredoc3_mutant any-backslash-escapes-operator \
  "        if backslashes % 2 == 1:" \
  "        if backslashes:"
heredoc3_mutant no-expansion-check \
  "if unquoted_word and (" \
  "if False and ("
heredoc3_mutant quoted-delimiter-checked \
  "if unquoted_word and (" \
  "if True and ("
heredoc3_mutant every-unquoted-body-denied \
  "if unquoted_word and (\"\$(\" in body_text or \"\`\" in body_text or \"@P}\" in body_text):" \
  "if unquoted_word:"
heredoc3_mutant no-body-continuation \
  '.join(body_lines).replace("\\\n", "")' \
  '.join(body_lines)'
# Restoring the substring test (what both call sites used before this round)
# must fail the symlink, tilde, relative, and dotdot spellings above: none of
# them contain the configured realpath string, so a substring test admits
# every one of them again.
heredoc3_mutant root-substring-only \
  "def body_targets_root(value, base):" \
  "def body_targets_root(value, base):
    return any(root in value for root in roots)"
}

group_14_worker_mode() {
seed_allowlist 4
worker_env
# --- Worker mode (mgm-mk1) ----------------------------------------------------
# MOGUI_WORKER_WRITE_ROOT gives one worker one write root. The runtime config
# points at a missing file on purpose: worker mode must not read it, and a
# worker's worktree sits under a product root by design.
expect_allowed "worker mode: file-tool write inside the write root" run_worker file "$worker_root/notes.md"
expect_blocked "worker mode: file-tool write outside the write root" run_worker file "$product/README.md"
grep -q "$worker_root" "$TMP/stderr" && grep -q "$product_real/README.md" "$TMP/stderr" \
  || { echo "FAIL: worker-mode file denial must name the root and the offending path" >&2; cat "$TMP/stderr" >&2; exit 1; }
echo "PASS: worker mode: file denial names the root and the offending path"
expect_verdict block "worker mode: outside write records a block"
expect_allowed "worker mode: Bash redirection inside the write root" run_worker bash "echo hi > out.txt"
expect_blocked "worker mode: Bash redirection outside the write root" run_worker bash "echo hi > $ops/stray.txt"
grep -q "$worker_root" "$TMP/stderr" && grep -q "stray.txt" "$TMP/stderr" \
  || { echo "FAIL: worker-mode Bash denial must name the root and the offending path" >&2; cat "$TMP/stderr" >&2; exit 1; }
echo "PASS: worker mode: Bash denial names the root and the offending path"
expect_allowed "worker mode: 2>/dev/null is not a write outside the root" run_worker bash "ls 2>/dev/null"
expect_allowed "worker mode: /dev/stdout is one of the four writable devices" run_worker bash "echo hi > /dev/stdout"
expect_allowed "worker mode: /dev/tty is one of the four writable devices" run_worker bash "echo hi > /dev/tty"
expect_blocked "worker mode: /dev/shm is outside the write root" run_worker bash "echo hi > /dev/shm/worker-escape"
grep -q "/dev/shm/worker-escape is outside" "$TMP/stderr" \
  || { echo "FAIL: a /dev/shm denial must name /dev/shm/worker-escape" >&2; cat "$TMP/stderr" >&2; exit 1; }
echo "PASS: worker mode: /dev/shm denial names the path"
# The denial names an outside path only when the deny rests on it. Reading
# /etc/hosts into a file inside the root is still refused (redirection on a
# touching command), but /etc/hosts is a read operand, not the cause.
expect_blocked "worker mode: read operand outside, redirect inside" run_worker bash "cat /etc/hosts > out.txt"
if grep -q "is outside this worker's write root" "$TMP/stderr"; then
  echo "FAIL: a redirection deny must not name a read operand as the outside path" >&2; cat "$TMP/stderr" >&2; exit 1
fi
echo "PASS: worker mode: a read operand is not named as the outside path"
# A path that touched an earlier, admitted segment must not leak into a later
# segment's denial.
expect_blocked "worker mode: later segment denies on its own" run_worker bash "git -C $product status; bash -c 'echo x > $ops/z'"
if grep -q "is outside this worker's write root" "$TMP/stderr"; then
  echo "FAIL: an earlier segment's outside path leaked into a later segment's denial" >&2; cat "$TMP/stderr" >&2; exit 1
fi
echo "PASS: worker mode: no outside path carried over from an earlier segment"
expect_allowed "worker mode: read-only git against the master checkout" run_worker bash "git -C $product status"
expect_blocked "worker mode: mutating git against the master checkout" run_worker bash "git -C $product reset --hard"
expect_blocked "worker mode: dynamic output redirection is refused by the second pass" run_worker bash 'printf x > "$OUT"'
expect_denial_text "unresolved expansion in shell redirection"
expect_blocked "worker mode: dynamic mkdir target is refused by the second pass" run_worker bash 'mkdir -p "$PWD/build"'
expect_denial_text "unresolved expansion in write operand for mkdir"
expect_blocked "worker mode: defaulted dynamic copy target is refused by the second pass" run_worker bash 'cp a "${DEST:-./b}"'
expect_denial_text "unresolved expansion in write operand for cp"
GIT_INDEX_FILE="$ops/inherited-index" expect_allowed "worker mode: reassigned inherited index inside the write root" run_worker bash "GIT_INDEX_FILE=$worker_root/new-index; git add --all"
expect_verdict pass "worker mode: reassigned inherited index inside the write root"
expect_allowed "worker mode: interpreter reading a path inside the root" run_worker bash "python3 -c \"print(open('$worker_root/notes.md').read())\""
ssh_host=ec2-user@203.0.113.10
ssh_key='~/.ssh/prod-key'
remote_dump=/tmp/dump.sql
remote_home=/home/ec2-user
ssh_key_opts="-i $ssh_key -o IdentitiesOnly=yes $ssh_host"
# Patch only a scratch parser copy. The hook inherits the agent host's
# environment before the requested command runs; command text is JSON input.
# No resolver switch is added to the production parser or its environment.
lookup_fixture="$TMP/worker-lookup-fixture"
mkdir -p "$lookup_fixture"
lookup_hook="$lookup_fixture/product-path-guard.sh"
cp "$HOOK" "$lookup_hook"
cp "$EXTRA_PARSER" "$lookup_fixture/$EXTRA_PARSER_NAME"
python3 - "$PARSER" "$lookup_fixture/product_path_guard.py" <<'PY'
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding="utf-8")
anchor = "payload=json.load(sys.stdin)"
fixture = '''def fixture_getaddrinfo(host, *args, **kwargs):
    if host == "guard-lookup-failed.invalid":
        raise socket.gaierror(socket.EAI_NONAME, "fixture name lookup failed")
    if host == "guard-lookup-timeout.invalid":
        threading.Event().wait(10)
    elif host != "guard-lookup-remote.invalid":
        raise AssertionError("unexpected fixture lookup: " + host)
    return [(socket.AF_INET, socket.SOCK_DGRAM, 0, "", ("203.0.113.10", 0))]
socket.getaddrinfo = fixture_getaddrinfo
'''
if source.count(anchor) != 1:
    raise SystemExit("lookup fixture parser anchor not found exactly once")
Path(sys.argv[2]).write_text(source.replace(anchor, fixture + anchor, 1), encoding="utf-8")
PY
run_worker_lookup() {
  HOOK="$lookup_hook" run_worker "$@"
}
expect_allowed "worker mode: lookup fixture remote control" run_worker_lookup bash "ssh guard-lookup-remote.invalid true"
expect_blocked "worker mode: failed name lookup" run_worker_lookup bash "ssh guard-lookup-failed.invalid true"
expect_blocked "worker mode: timed-out name lookup" run_worker_lookup bash "ssh guard-lookup-timeout.invalid true"
expect_blocked "worker mode: command prefix cannot switch the lookup fixture" run_worker_lookup bash "MOGUI_PRODUCT_GUARD_TEST_RESOLVER=remote ssh guard-lookup-failed.invalid true"
expect_blocked "worker mode: bare backgrounded link-keeping rsync" run_worker bash "rsync -a -e ssh $ssh_host:d out/ &"
expect_blocked "worker mode: brace-grouped backgrounded link-keeping rsync" run_worker bash "{ rsync -a -e ssh $ssh_host:d out/; } &"
expect_blocked "worker mode: subshell backgrounded link-keeping rsync" run_worker bash "(rsync -a -e ssh $ssh_host:d out/) &"
# Each grouped payload is paired with the same command without its grouping.
expect_worker_group_parity() {
  local label="$1" verdict="$2" bare="$3" grouped="$4" assertion
  case "$verdict" in
    allowed) assertion=expect_allowed ;;
    blocked) assertion=expect_blocked ;;
    *) echo "FAIL: unknown group parity verdict $verdict" >&2; exit 1 ;;
  esac
  "$assertion" "worker group parity: $label bare" run_worker bash "$bare"
  "$assertion" "worker group parity: $label grouped" run_worker bash "$grouped"
}
expect_worker_group_parity "brace then redirection" blocked \
  "rsync -a -e ssh $ssh_host:d out/; echo x > out/l/f" \
  "{ rsync -a -e ssh $ssh_host:d out/; }; echo x > out/l/f"
expect_worker_group_parity "subshell then cp" blocked \
  "rsync -a -e ssh $ssh_host:d out/ && cp a out/l/f" \
  "(rsync -a -e ssh $ssh_host:d out/) && cp a out/l/f"
expect_worker_group_parity "subshell piped into tee" blocked \
  "rsync -a -e ssh $ssh_host:d out/ | tee out/l/f" \
  "(rsync -a -e ssh $ssh_host:d out/) | tee out/l/f"
expect_worker_group_parity "brace -K -r background" blocked \
  "rsync -K -r -e ssh $ssh_host:d out/ &" \
  "{ rsync -K -r -e ssh $ssh_host:d out/; } &"
expect_worker_group_parity "brace command prefix background" blocked \
  "command rsync -a -e ssh $ssh_host:d out/ &" \
  "{ command rsync -a -e ssh $ssh_host:d out/; } &"
expect_worker_group_parity "subshell exec prefix background" blocked \
  "exec rsync -a -e ssh $ssh_host:d out/ &" \
  "(exec rsync -a -e ssh $ssh_host:d out/) &"
expect_worker_group_parity "brace foreground" allowed \
  "rsync -a -e ssh $ssh_host:d out/" \
  "{ rsync -a -e ssh $ssh_host:d out/; }"
expect_worker_group_parity "subshell foreground" allowed \
  "rsync -a -e ssh $ssh_host:d out/" \
  "(rsync -a -e ssh $ssh_host:d out/)"
expect_worker_group_parity "brace around subshell foreground" allowed \
  "rsync -a -e ssh $ssh_host:d out/" \
  "{ (rsync -a -e ssh $ssh_host:d out/); }"
expect_worker_group_parity "subshell around brace foreground" allowed \
  "rsync -a -e ssh $ssh_host:d out/" \
  "({ rsync -a -e ssh $ssh_host:d out/; })"
expect_worker_group_parity "nested background" blocked \
  "rsync -a -e ssh $ssh_host:d out/ &" \
  "{ (rsync -a -e ssh $ssh_host:d out/); } &"
expect_worker_group_parity "nested command prefix background" blocked \
  "command rsync -a -e ssh $ssh_host:d out/ &" \
  "({ command rsync -a -e ssh $ssh_host:d out/; }) &"
expect_worker_group_parity "nested then cp" blocked \
  "rsync -a -e ssh $ssh_host:d out/ && cp a out/l/f" \
  "{ (rsync -a -e ssh $ssh_host:d out/); } && cp a out/l/f"
expect_worker_group_parity "brace after true" allowed \
  "true && rsync -a -e ssh $ssh_host:d out/" \
  "true && { rsync -a -e ssh $ssh_host:d out/; }"
expect_worker_group_parity "brace before background command" blocked \
  "rsync -a -e ssh $ssh_host:d out/; make &" \
  "{ rsync -a -e ssh $ssh_host:d out/; }; make &"
expect_worker_group_parity "quoted closing parenthesis command" blocked \
  "rsync -a -e ssh $ssh_host:d out/; ')'" \
  "{ rsync -a -e ssh $ssh_host:d out/; }; ')'"
expect_worker_group_parity "quoted closing brace command" blocked \
  "rsync -a -e ssh $ssh_host:d out/; '}'" \
  "{ rsync -a -e ssh $ssh_host:d out/; }; '}'"
for group_links_flag in -av -l --archive --links; do
  expect_worker_group_parity "brace $group_links_flag background" blocked \
    "rsync $group_links_flag -e ssh $ssh_host:d out/ &" \
    "{ rsync $group_links_flag -e ssh $ssh_host:d out/; } &"
  expect_worker_group_parity "subshell $group_links_flag background" blocked \
    "rsync $group_links_flag -e ssh $ssh_host:d out/ &" \
    "(rsync $group_links_flag -e ssh $ssh_host:d out/) &"
done
# A } is a group closer only in command position. Anywhere else it is an
# ordinary operand, so a } link or directory is checked like any other name.
brace_fixture="$worker_root/brace-fixture"
mkdir -p "$brace_fixture"
ln -s "$ops" "$brace_fixture/}"
brace_dir_fixture="$worker_root/brace-dir-fixture"
mkdir -p "$brace_dir_fixture/}"
expect_blocked "worker mode: scp onto a } link outside the root" run_worker bash "scp $ssh_host:/srv/a }" "$brace_fixture"
expect_blocked "worker mode: rsync onto a } link outside the root" run_worker bash "rsync -a -e ssh $ssh_host:d }" "$brace_fixture"
expect_allowed "worker mode: scp onto a } directory inside the root" run_worker bash "scp $ssh_host:/srv/a }" "$brace_dir_fixture"
expect_allowed "worker mode: rsync onto a } directory inside the root" run_worker bash "rsync -a -e ssh $ssh_host:d }" "$brace_dir_fixture"
expect_allowed "worker mode: a group around scp keeps its closer" run_worker bash "{ scp $ssh_host:/srv/a out; }" "$brace_fixture"
expect_allowed "worker mode: a subshell then a brace closer" run_worker bash "{ (scp $ssh_host:/srv/a out) }" "$brace_fixture"
expect_allowed "worker mode: ssh reading an identity file under ~/.ssh" run_worker bash "ssh $ssh_key_opts true"
expect_allowed "worker mode: ssh with an absolute path in the remote command" run_worker bash "ssh $ssh_key_opts ls $remote_home"
expect_allowed "worker mode: ssh piped into a file inside the root" run_worker bash "ssh $ssh_key_opts true | gzip > dump.sql.gz"
expect_allowed "worker mode: ssh redirected into a file inside the root" run_worker bash "ssh $ssh_key_opts true > dump.sql 2>/dev/null"
ssh_config="$TMP/home/.ssh/config"
this_machine_alias=guard-this-machine
proxied_alias=guard-proxied
mkdir -p "$TMP/home/.ssh"
printf 'Host %s\n  HostName 127.0.0.1\nHost %s\n  ProxyCommand true\nHost guard-jumped\n  ProxyJump bastion.example\nHost guard-not-jumped\n  HostName 203.0.113.10\n  ProxyJump none\nMatch user guard-jump-user\n  ProxyJump bastion.example\n' "$this_machine_alias" "$proxied_alias" >"$ssh_config"
expect_allowed "worker mode: ssh -F reading a config file under ~/.ssh" run_worker bash "ssh -F ~/.ssh/config $ssh_host true"
expect_allowed "worker mode: ssh -F naming the config by its absolute path under ~/.ssh" run_worker bash "ssh -F $ssh_config $ssh_host true"
expect_allowed "worker mode: ssh -i naming the key by its absolute path under ~/.ssh" run_worker bash "ssh -i $TMP/home/.ssh/prod-key $ssh_host true"
expect_blocked "worker mode: ssh to a config alias whose HostName is this machine" run_worker bash "ssh -F ~/.ssh/config $this_machine_alias cp ./a $ops/x"
expect_blocked "worker mode: scp to a config alias whose HostName is this machine" run_worker bash "scp -F ~/.ssh/config ./a $this_machine_alias:$ops/x"
expect_blocked "worker mode: ssh to a config alias with a ProxyCommand" run_worker bash "ssh -F ~/.ssh/config $proxied_alias true"
expect_blocked "worker mode: ssh -J naming a jump host" run_worker bash "ssh -F ~/.ssh/config -J bastion.example $ssh_host true"
! grep -q "config is outside" "$TMP/stderr" \
  || { echo "FAIL: a grammar denial must not name the -F file it only reads" >&2; cat "$TMP/stderr" >&2; exit 1; }
expect_blocked "worker mode: ssh -vJ naming a jump host in one word" run_worker bash "ssh -vJbastion.example $ssh_host true"
expect_blocked "worker mode: scp -J naming a jump host" run_worker bash "scp -J bastion.example $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: rsync -e ssh -J naming a jump host" run_worker bash "rsync -e 'ssh -J bastion.example' $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: ssh -o ProxyJump naming a jump host" run_worker bash "ssh -o ProxyJump=bastion.example $ssh_host true"
expect_blocked "worker mode: ssh to a config alias with a ProxyJump" run_worker bash "ssh -F ~/.ssh/config guard-jumped true"
expect_allowed "worker mode: ssh to a config alias whose ProxyJump is none" run_worker bash "ssh -F ~/.ssh/config guard-not-jumped true"
expect_blocked "worker mode: scp URI whose user a ProxyJump block matches" run_worker bash "scp -F ~/.ssh/config scp://guard-jump-user@${ssh_host#*@}/x ./x"
expect_blocked "worker mode: rsync whose second -e drops the user the first one set" run_worker bash "rsync -e 'ssh -F $ssh_config -l other' -e 'ssh -F $ssh_config' guard-jump-user@${ssh_host#*@}:/x ./x"
expect_blocked "worker mode: rsync with -e and --rsh" run_worker bash "rsync -e ssh --rsh=ssh $ssh_host:/x ./x"
expect_blocked "worker mode: ssh -l after a destination whose user a ProxyJump block matches" run_worker bash "ssh -F ~/.ssh/config guard-jump-user@${ssh_host#*@} -l other true"
expect_blocked "worker mode: scp to a host:// operand whose host is this machine" run_worker bash "scp ./a localhost://${ssh_host#*@}/$ops/x"
expect_blocked "worker mode: rsync to a host:// operand whose host is this machine" run_worker bash "rsync -e ssh ./a localhost://${ssh_host#*@}/$ops/x"
printf 'Host *\n' >"$worker_root/linked-ssh-config"
ln -s "$worker_root/linked-ssh-config" "$TMP/home/.ssh/linked-config"
expect_blocked "worker mode: ssh -F through a link in ~/.ssh to a file outside it" run_worker bash "ssh -F ~/.ssh/linked-config $ssh_host true"
expect_blocked "worker mode: ssh -i ending in .. above ~/.ssh" run_worker bash "ssh -i ~/.ssh/.. $ssh_host true"
expect_blocked "worker mode: ssh redirected outside the root" run_worker bash "ssh $ssh_key_opts true > $ops/dump.sql"
grep -q "/dump.sql is outside" "$TMP/stderr" \
  || { echo "FAIL: an ssh redirection denial must name the outside path" >&2; cat "$TMP/stderr" >&2; exit 1; }
expect_blocked "worker mode: ssh piped into a file outside the root" run_worker bash "ssh $ssh_key_opts true | gzip > $ops/dump.sql.gz"
grep -q "/dump.sql.gz is outside" "$TMP/stderr" \
  || { echo "FAIL: an ssh pipe-redirection denial must name the outside path" >&2; cat "$TMP/stderr" >&2; exit 1; }
expect_blocked "worker mode: ssh -E log outside the root" run_worker bash "ssh -E $ops/ssh.log $ssh_key_opts true"
grep -q "/ssh.log is outside" "$TMP/stderr" \
  || { echo "FAIL: an ssh -E denial must name the log path" >&2; cat "$TMP/stderr" >&2; exit 1; }
expect_blocked "worker mode: ssh -E after the destination outside the root" run_worker bash "ssh -i $ssh_key $ssh_host -E $ops/ssh.log true"
expect_allowed "worker mode: ssh -i after the destination" run_worker bash "ssh $ssh_host -i $ssh_key ls $remote_home"
expect_allowed "worker mode: scp download into the root" run_worker bash "scp $ssh_key_opts:$remote_dump ./dump.sql"
expect_allowed "worker mode: scp download to an absolute path inside the root" run_worker bash "scp $ssh_key_opts:$remote_dump $worker_root/dump.sql"
expect_blocked "worker mode: scp download outside the root" run_worker bash "scp $ssh_key_opts:$remote_dump $ops/dump.sql"
grep -q "/dump.sql is outside" "$TMP/stderr" \
  || { echo "FAIL: an scp denial must name the outside destination" >&2; cat "$TMP/stderr" >&2; exit 1; }
expect_blocked "worker mode: scp host colon then a separate outside path" run_worker bash "scp -i $ssh_key $ssh_host: $ops/home-copy"
expect_allowed "worker mode: rsync download into the root" run_worker bash "rsync -av -e 'ssh -i $ssh_key' $ssh_host:/tmp/dump ./dump"
expect_blocked "worker mode: rsync download outside the root" run_worker bash "rsync -av -e 'ssh -i $ssh_key' $ssh_host:/tmp/dump $ops/dump"
expect_blocked "worker mode: copying an ssh key outside the root" run_worker bash "cp $ssh_key $ops/prod-key"
expect_blocked "worker mode: scp option after the first operand is a file name" run_worker bash "scp ./a -i $ops/dir"
expect_blocked "worker mode: scp operand with a slash before the colon is local" run_worker bash "scp ./a ./d:$ops/x"
expect_blocked "worker mode: scp operand with a leading colon is local" run_worker bash "scp ./a :$ops/x"
expect_blocked "worker mode: rsync operand split at a comma" run_worker bash "rsync ./a ./x,d:$ops/x"
expect_blocked "worker mode: rsync local copy outside the root" run_worker bash "rsync ./a $ops/x"
expect_blocked "worker mode: ssh -E value split at a comma" run_worker bash "ssh -E d,$ops/ssh.log $ssh_host true"
expect_blocked "worker mode: ssh -o ControlPath split at a comma" run_worker bash "ssh -o ControlPath=d,$ops/cp $ssh_host true"
expect_blocked "worker mode: ssh -L local socket in brackets" run_worker bash "ssh -L [$ops/sock]:127.0.0.1:9 $ssh_host true"
expect_blocked "worker mode: ssh &>> redirection split at a colon" run_worker bash "ssh $ssh_host true &>>d:$ops/x"
expect_blocked "worker mode: ssh redirection into a brace expansion" run_worker bash "ssh $ssh_host true > {$ops/r,$ops/r}"
expect_blocked "worker mode: ssh redirection outside the root before 2>&1" run_worker bash "ssh $ssh_host true > $ops/x 2>&1"
expect_blocked "worker mode: scp brace operand" run_worker bash "scp ./a {,$ops/x}"
expect_blocked "worker mode: rsync -e program that is not ssh" run_worker bash "rsync -e env ./a A=B:$ops/z"
expect_blocked "worker mode: rsync transport from RSYNC_RSH" run_worker bash "export RSYNC_RSH=env; rsync ./a A=B:$ops/z"
expect_blocked "worker mode: scp -S program that is not ssh" run_worker bash "scp -S env ./a A=B:$ops/z"
expect_allowed "worker mode: ssh braces in the remote command" run_worker bash "ssh $ssh_host 'ls /srv/{a,b}'"
expect_allowed "worker mode: scp upload from the root" run_worker bash "scp ./f $ssh_host:/tmp/"
expect_allowed "worker mode: rsync download with excludes" run_worker bash "rsync -av --progress -e ssh --exclude '/node_modules' $ssh_host:/srv/app/ ./app/"
expect_blocked "worker mode: rsync transport from a quoted RSYNC_RSH name" run_worker bash "export RSYNC_R\"\"SH=env; rsync ./a A=B:$ops/z"
expect_blocked "worker mode: rsync transport from an assembled RSYNC_RSH name" run_worker bash "a=RSYNC_R; export \${a}SH=env; rsync ./a A=B:$ops/z"
expect_blocked "worker mode: ssh |& pipe into a file outside the root" run_worker bash "ssh $ssh_host true |& tee $ops/x"
expect_blocked "worker mode: ssh run by a path, not by name" run_worker bash "./ssh $ssh_host cp ./a $ops/x"
expect_blocked "worker mode: ssh after PATH is reassigned" run_worker bash "PATH=./bin; ssh $ssh_host cp ./a $ops/x"
expect_blocked "worker mode: ssh after PATH is exported under a quoted name" run_worker bash "export PA\"\"TH=./bin; ssh $ssh_host cp ./a $ops/x"
expect_blocked "worker mode: ssh after a function with a subshell body takes its name" run_worker bash "ssh () ( \"\${@:2}\" ); ssh $ssh_host cp ./a $ops/x"
expect_blocked "worker mode: ssh after hash binds the name to a path" run_worker bash "hash -p ./bin/x ssh; ssh $ssh_host cp ./a $ops/x"
expect_blocked "worker mode: ssh after an arithmetic expansion reassigns PATH" run_worker bash "echo \$((PATH=1)); ssh $ssh_host cp ./a $ops/x"
expect_blocked "worker mode: scp after a command substitution in an earlier segment" run_worker bash "ls \`true\`; scp ./f $ssh_host:$ops/x"
expect_blocked "worker mode: ssh to localhost runs its command here" run_worker bash "ssh localhost cp ./a $ops/x"
expect_blocked "worker mode: ssh to a short loopback address" run_worker bash "ssh 127.1 cp ./a $ops/x"
this_host=$(python3 -c 'import socket; print(socket.gethostname())')
[ -n "$this_host" ] || { echo "FAIL: socket.gethostname() printed nothing" >&2; exit 1; }
expect_blocked "worker mode: ssh to this machine's host name" run_worker bash "ssh $this_host cp ./a $ops/x"
expect_blocked "worker mode: scp upload to localhost" run_worker bash "scp ./a localhost:$ops/x"
expect_blocked "worker mode: scp upload to a localhost URI" run_worker bash "scp ./a scp://localhost/$ops/x"
expect_blocked "worker mode: rsync upload to a loopback address" run_worker bash "rsync -e ssh ./a user@127.0.0.1:$ops/x"
expect_blocked "worker mode: ssh -F with a quoted tilde reads a config under the working directory" run_worker bash "ssh -F '~/.ssh/cfg' $ssh_host true"
expect_blocked "worker mode: rsync -e ssh -F with a tilde the shell never expands" run_worker bash "rsync -e 'ssh -F ~/.ssh/cfg' $ssh_host:/x ./y"
expect_allowed "worker mode: scp download after cd inside the root" run_worker bash "cd $worker_root && scp $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: scp into a zsh =command operand" run_worker bash "scp $ssh_host:$remote_dump =python3"
expect_blocked "worker mode: rsync into a zsh =command operand" run_worker bash "rsync -e ssh $ssh_host:$remote_dump =python3"
expect_blocked "worker mode: ssh with a zsh process substitution that writes outside the root" run_worker bash "ssh $ssh_host cat =(cp ./a $ops/x)"
expect_blocked "worker mode: ssh with a zsh process substitution that deletes outside the root" run_worker bash "ssh $ssh_host true =(rm -rf $ops)"
expect_allowed "worker mode: ssh with quoted zsh pattern characters in the remote command" run_worker bash "ssh $ssh_host echo '=(x)' \"*(e:x:)\" \\=y"
expect_allowed "worker mode: scp download from a remote home path" run_worker bash "scp $ssh_host:~/dump.sql ./dump.sql"
expect_blocked "worker mode: scp into a word whose tilde follows an equals sign" run_worker bash "scp $ssh_host:$remote_dump a=~/dump.sql"
expect_blocked "worker mode: rsync redirected without an explicit ssh transport" run_worker bash "rsync -av $ssh_host:$remote_dump ./dump.sql > rsync.log"
run_worker_with_exported_ssh() {
  (ssh() { :; }; export -f ssh; run_worker "$@")
}
expect_blocked "worker mode: ssh while an exported shell function takes its name" run_worker_with_exported_ssh bash "ssh $ssh_host cp ./a $ops/x"
expect_allowed "worker mode: scp after an earlier segment with a quoted shell character" run_worker bash "echo '!'; scp $ssh_host:$remote_dump ./dump.sql"
ln -s "$ops" "$worker_root/ops-link"
mkdir -p "$worker_root/fetched"
expect_blocked "worker mode: scp -r into a directory whose same-named entry links outside the root" run_worker bash "scp -r $ssh_host:/srv/ops-link ."
grep -q "/ops is outside" "$TMP/stderr" \
  || { echo "FAIL: an scp download through a link must name the outside path" >&2; cat "$TMP/stderr" >&2; exit 1; }
expect_blocked "worker mode: a write through the copy a local scp -r makes of a link" run_worker bash "scp -r ./ops-link ./copied; cp a ./copied/y"
expect_blocked "worker mode: scp a file onto a same-named link outside the root" run_worker bash "scp $ssh_host:/srv/ops-link ./"
expect_blocked "worker mode: scp -r into an existing directory" run_worker bash "scp -r $ssh_host:/srv/fetched ."
expect_allowed "worker mode: scp -r into a new directory" run_worker bash "scp -r $ssh_host:/srv/app/ ."
expect_blocked "worker mode: rsync -K keeps a link to a directory outside the root" run_worker bash "rsync -aK -e ssh $ssh_host:srv/ ./"
expect_allowed "worker mode: rsync replaces links on the receiving side" run_worker bash "rsync -a -e ssh $ssh_host:/srv/ ./"
mkdir -p "$worker_root/into/2"
ln -s "$ops/a" "$worker_root/into/a"
ln -s "$ops" "$worker_root/into/2/2"
expect_blocked "worker mode: scp copies a local source onto a link in the destination" run_worker bash "scp a $ssh_host:/srv/zz into"
expect_blocked "worker mode: scp with a quoted > the shell passes as an operand" run_worker bash "scp $ssh_host:/srv/a into/2 '>' into"
expect_blocked "worker mode: scp with an escaped > the shell passes as an operand" run_worker bash "scp $ssh_host:/srv/a into/2 \\> into"
expect_blocked "worker mode: scp with a spaced digit the shell passes as an operand" run_worker bash "scp $ssh_host:/srv/a ./dump.sql 2 > log" "$worker_root/into/2"
expect_blocked "worker mode: scp with a carriage return inside a local operand" run_worker bash "scp $ssh_host:$remote_dump into/q"$'\r'"$ssh_host:$ops/y"
expect_blocked "worker mode: scp -T accepts any name the server sends" run_worker bash "scp -T $ssh_host:srv/a into"
expect_blocked "worker mode: scp with a quoted word spelling the fd marker" run_worker bash "scp $ssh_host:/srv/a MOGUICDFD\"SENTINEL\"2ENDSENTINEL >/dev/null"
expect_blocked "worker mode: scp with a two-digit number zsh passes as an operand" run_worker bash "scp $ssh_host:/srv/a 10>/dev/null"
expect_allowed "worker mode: scp with stderr sent to /dev/null" run_worker bash "scp $ssh_host:$remote_dump ./dump.sql 2>/dev/null"
run_worker_with_exported_ls() {
  (ls() { ssh() { "${@:2}"; }; }; export -f ls; run_worker "$@")
}
expect_allowed "worker mode: scp after ls" run_worker bash "ls; scp $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: scp after a command an exported shell function takes" run_worker_with_exported_ls bash "ls; scp $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: a later segment after rsync keeps links in a download" run_worker bash "rsync -a -e ssh $ssh_host:srv/ ./; scp $ssh_host:srv/a ./ops-link/"
expect_blocked "worker mode: scp in the background while rsync keeps links" run_worker bash "scp $ssh_host:srv/a ./d/l/y & rsync -a -e ssh $ssh_host:srv/ ./"
expect_blocked "worker mode: scp piped into rsync that keeps links" run_worker bash "scp $ssh_host:srv/a ./d/l/y | rsync -a -e ssh $ssh_host:srv/ ./"
expect_allowed "worker mode: rsync keeping links after scp ends" run_worker bash "scp $ssh_host:srv/a ./dump.sql; rsync -a -e ssh $ssh_host:srv/ ./"
expect_allowed "worker mode: rsync upload keeping links before a remote command" run_worker bash "rsync -a -e ssh ./ $ssh_host:/srv/; ssh $ssh_host true"
expect_blocked "worker mode: scp URI with a percent escape" run_worker bash "scp scp://$ssh_host/srv/%61 ./"
expect_blocked "worker mode: scp after cd -" run_worker bash "cd into && cd - && scp $ssh_host:$remote_dump ./dump.sql"
expect_allowed "worker mode: scp after a cd that fails" run_worker bash "cd ./missing-dir; scp $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: scp after a cd that CDPATH could send elsewhere" run_worker bash "cd into; scp $ssh_host:$remote_dump ./dump.sql"
mkdir -p "$worker_root/deep/a/b"
ln -s deep/a/b "$worker_root/inner-link"
expect_blocked "worker mode: scp after cd .. through a link the shell undoes as text" run_worker bash "cd ./inner-link; cd ../..; scp $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: rsync -R recreates the sender's path" run_worker bash "rsync -aR -e ssh $ssh_host:srv/l/f ./"
expect_blocked "worker mode: rsync keeping links from two remote sources" run_worker bash "rsync -a -e ssh $ssh_host:srv/a/ $ssh_host:srv/b/ ./"
expect_blocked "worker mode: a later segment after a local rsync that keeps links" run_worker bash "rsync -a ./into/ ./copy/; cd ./copy/2; scp $ssh_host:$remote_dump ./dump.sql"
expect_blocked "worker mode: scp after a cd an || skips" run_worker bash "true || cd ./into; scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: scp after a cd whose failure an || continues" run_worker bash "cd ./into || scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: scp after a cd an && skips" run_worker bash "ls ./missing-dir && cd ./into; scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: scp after a cd run in the background" run_worker bash "cd ./into & scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: scp after a cd run in a pipeline" run_worker bash "cd ./into | true; scp $ssh_host:$remote_dump ../dump.sql"
expect_allowed "worker mode: scp after a cd that leads the command" run_worker bash "cd ./into && scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: scp after a cd on the line after ||" run_worker bash "true ||"$'\n'"cd ./into; scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: scp after a cd on the line after a pipe" run_worker bash "true |"$'\n'"cd ./into; scp $ssh_host:$remote_dump ../dump.sql"
expect_allowed "worker mode: scp after a cd on the line after a plain command" run_worker bash "ls"$'\n'"cd ./into; scp $ssh_host:$remote_dump ../dump.sql"
expect_blocked "worker mode: a quoted |& is an operand, not a pipe" run_worker bash "touch '|&' $ops/x"
expect_allowed "worker mode: scp after a cd that follows a background command" run_worker bash "true & cd ./into; scp $ssh_host:$remote_dump ../dump.sql"
expect_allowed "worker mode: a write after a cd on the line after a quoted #" run_worker bash "echo '#1'"$'\n'"cd ./into"$'\n'"touch ../dump.sql"
expect_blocked "worker mode: scp after |&" run_worker bash "true |& scp $ssh_host:$remote_dump ../dump.sql"
expect_allowed "worker mode: ssh piped with |& into a file inside the root" run_worker bash "ssh $ssh_host true |& gzip > dump.sql.gz"
expect_blocked "worker mode: a write after a cd an || skips" run_worker bash "true || cd ./into; touch ../dump.sql"
expect_blocked "worker mode: a write after a cd continued onto the line after &&" run_worker bash "false &&\\"$'\n'"cd ./into; cp a ../dump.sql"
expect_blocked "worker mode: a write after a cd in a subshell and a cd that fails" run_worker bash "(cd ./into); cd ./missing-dir; touch ../dump.sql"
expect_blocked "worker mode: a # right after a command substitution is not a comment" run_worker bash "cd ./missing-dir; echo \$(true)#x; touch ../dump.sql"
expect_allowed "worker mode: a write after a cd that leads the command" run_worker bash "cd ./into && touch ../dump.sql"
expect_blocked "worker mode: a write after a background list that holds 2>&1" run_worker bash "cd ./into && true 2>&1 & touch ../dump.sql"
expect_blocked "worker mode: a write in the root with 2>&1 after a cd, a known over-denial" run_worker bash "cd ./into && touch ../ok 2>&1"
expect_blocked "worker mode: a write in the root after a cd that follows &&, a known over-denial" run_worker bash "ls && cd ./into && touch ../ok"
expect_blocked "worker mode: a write after a background & right after an escaped <" run_worker bash 'cd ./into && echo a\<& touch ../y'
expect_blocked "worker mode: a write after a background & right after a lone escaped <" run_worker bash 'cd ./into && true \<& cp ./a ../y'
expect_blocked "worker mode: a write after a background & right after an escaped > after &&" run_worker bash 'ls && cd ./into && echo a\>&touch ../y'
expect_blocked "worker mode: a write after a piped cd with 2>&1 and a cd that fails" run_worker bash "cd ./into 2>&1 | cat; cd ./missing-dir; touch ../y"
expect_blocked "worker mode: a write after a piped cd with &> and a cd that fails" run_worker bash "cd ./into &>/dev/null | cat; cd ./missing-dir; touch ../y"
expect_blocked "worker mode: a write after a cd with 2>&1 piped by |& and a cd that fails" run_worker bash "cd ./into 2>&1 |& cat; cd ./missing-dir; touch ../y"
expect_blocked "worker mode: a write after an && chain that ends inside parentheses" run_worker bash "(ls && cd ./into && true) && touch ../y"
expect_blocked "worker mode: a write piped after an && chain that ends inside parentheses" run_worker bash "(ls && cd ./into && true) | touch ../y"
expect_blocked "worker mode: a copy after an && chain that ends inside nested parentheses" run_worker bash "(ls && cd ./into && (true)) && cp ./a ../y"
expect_blocked "worker mode: a write after the && chain of a cd after ls" run_worker bash "ls && cd ./into && true; touch ../dump.sql"
expect_blocked "worker mode: a write after || ends the && chain of a cd" run_worker bash "ls && cd ./into && true || touch ../dump.sql"
expect_blocked "worker mode: a write after 2>&1 and the end of the && chain of a cd" run_worker bash "ls && cd ./into && true 2>&1; touch ../dump.sql"
expect_blocked "worker mode: a write in the && chain of a cd an || skips" run_worker bash "true || cd ./into && touch ../dump.sql"
expect_blocked "worker mode: a write after two cds an && skips" run_worker bash "false && cd ./into; false && cd ./into/2; touch ../dump.sql"
expect_blocked "worker mode: a write after a cd commented out right after ;" run_worker bash "true;# ; cd ./into"$'\n'"touch ../dump.sql"
expect_blocked "worker mode: a write after a cd commented out right after a subshell" run_worker bash "(true)#; cd ./into"$'\n'"touch ../dump.sql"
expect_blocked "worker mode: a # right after an array assignment, which zsh reads as a comment" run_worker bash "x=(a)#; cd ./into"$'\n'"touch ../dump.sql"
expect_blocked "worker mode: a write after ;# inside \${...}, which is not a comment" run_worker bash ": \${x:-a;#b}; touch $ops/y"
expect_blocked "worker mode: a write in an arithmetic \$(( (1)#... ))" run_worker bash "echo \$(( (1)#\$(touch $ops/y) ))"
expect_blocked "worker mode: a write after a # inside \${...} that follows a blank" run_worker bash "echo \${x:- #}; touch $ops/a"
expect_blocked "worker mode: a backslash-newline between ; and #" run_worker bash "true;\\"$'\n'"#; cd ./into"$'\n'"touch ../dump.sql"
expect_blocked "worker mode: a backslash-newline before # inside ((" run_worker bash "(( 1 \\"$'\n'"#x )); touch $ops/y"
expect_blocked "worker mode: a write after \\\${ that does not open an expansion" run_worker bash "echo \\\${x #; cd ./into"$'\n'"touch ../dump.sql"
expect_blocked "worker mode: a write after a zsh (#i) glob" run_worker bash "echo (#i)A; touch $ops/y"
expect_blocked "worker mode: a write after )# that a case pattern inside \$( hides" run_worker bash "echo \$(case a in a) :;; esac)#x; touch $ops/y"
expect_blocked "worker mode: scp with a glob source into a directory" run_worker bash "scp '$ssh_host:srv/*' ./into/"
expect_blocked "worker mode: scp -c, an option outside the grammar" run_worker bash "scp -c aes128-ctr $ssh_host:srv/a ./dump.sql"
expect_blocked "worker mode: scp under a wrapper the grammar does not take" run_worker bash "time scp $ssh_host:/srv/x $ops/a"
if grep -q "/srv/x" "$TMP/stderr"; then echo "FAIL: a grammar denial must not name a remote path" >&2; cat "$TMP/stderr" >&2; exit 1; fi
expect_blocked "worker mode: rsync --log-file outside the root" run_worker bash "rsync -e ssh --log-file=$ops/l $ssh_host:srv/a ./into/"
expect_blocked "worker mode: rsync --temp-dir outside the root" run_worker bash "rsync -e ssh --temp-dir=$ops $ssh_host:srv/a ./into/"
expect_blocked "worker mode: ssh -o ProxyCommand runs a local command" run_worker bash "ssh -o 'ProxyCommand=touch $ops/z' $ssh_host true"
expect_blocked "worker mode: rsync -e ssh with a ProxyCommand" run_worker bash "rsync -e 'ssh -o ProxyCommand=x' $ssh_host:srv/a ./into/"
expect_blocked "worker mode: ssh -F with a config in the working directory" run_worker bash "ssh -F ./cfg $ssh_host true"
expect_blocked "worker mode: ssh after a command the grammar does not list" run_worker bash "git status; ssh $ssh_host true"
expect_allowed "worker mode: ssh reading stdin from a file outside the root" run_worker bash "ssh $ssh_host psql < $ops/dump.sql"
expect_allowed "worker mode: ssh reading a here-string" run_worker bash "ssh $ssh_host psql <<< 'select 1'"
expect_blocked "worker mode: ssh opening a file outside the root for reading and writing" run_worker bash "ssh $ssh_host psql <> $ops/dump.sql"
expect_allowed "worker mode: scp upload from a file outside the root" run_worker bash "scp $ops/dump.sql $ssh_host:/tmp/x"
for loopback_name in localhost.localdomain ip6-localhost ip6-loopback; do
  expect_blocked "worker mode: ssh to the resolver loopback name $loopback_name" run_worker bash "ssh $loopback_name cp ./a $ops/x"
done
hosts_alias=guard-hosts-alias
hosts_file="$TMP/hosts"
printf '127.0.0.1 %s\n' "$hosts_alias" >"$hosts_file"
MOGUI_PRODUCT_GUARD_HOSTS_FILE="$hosts_file" expect_blocked "worker mode: ssh to a name the hosts file maps to loopback" run_worker bash "ssh $hosts_alias cp ./a $ops/x"
# sftp and ssh-copy-id are refused outright in worker mode (mgm-eysb); master mode does not move.
expect_blocked "worker mode: piped sftp batch is refused" run_worker bash "echo 'get /x /etc/y' | sftp 192.0.2.1"
expect_blocked "worker mode: sftp -b with an in-root batch file is refused" run_worker bash "sftp -b ./cmds 192.0.2.1"
expect_blocked "worker mode: command sftp is refused" run_worker bash "command sftp 192.0.2.1"
expect_blocked "worker mode: absolute-path sftp is refused" run_worker bash "/usr/bin/sftp 192.0.2.1"
expect_blocked "worker mode: exec env nice timeout sftp is refused" run_worker bash "exec env A=1 nice timeout 5 sftp 192.0.2.1"
expect_blocked "worker mode: sudo sftp is refused" run_worker bash "sudo sftp 192.0.2.1"
expect_blocked "worker mode: backslash sftp is refused" run_worker bash "\\sftp 192.0.2.1"
expect_blocked "worker mode: variable holding sftp is refused" run_worker bash "t=sftp; \$t 192.0.2.1"
expect_blocked "worker mode: ssh-copy-id is refused" run_worker bash "ssh-copy-id 192.0.2.1"
expect_blocked "worker mode: sftp in a brace group is refused" run_worker bash "{ sftp 192.0.2.1; }"
expect_blocked "worker mode: sftp in a subshell is refused" run_worker bash "(sftp 192.0.2.1)"
expect_blocked "worker mode: piped sftp batch in a subshell is refused" run_worker bash "(echo 'get /x /etc/y' | sftp 192.0.2.1)"
expect_blocked "worker mode: negated sftp is refused" run_worker bash "! sftp 192.0.2.1"
expect_blocked "worker mode: sftp in an if body is refused" run_worker bash "if true; then sftp 192.0.2.1; fi"
expect_blocked "worker mode: sftp in an else body is refused" run_worker bash "if false; then true; else sftp 192.0.2.1; fi"
expect_blocked "worker mode: sftp in a while body is refused" run_worker bash "while true; do sftp 192.0.2.1; done"
expect_blocked "worker mode: sftp in a function body is refused" run_worker bash "f(){ sftp 192.0.2.1; }; f"
expect_blocked "worker mode: upper-case SFTP is refused" run_worker bash "SFTP 192.0.2.1"
expect_blocked "worker mode: ssh-copy-id in a group is refused" run_worker bash "{ ssh-copy-id 192.0.2.1; }"
expect_allowed "worker mode: ls sftp stays admitted" run_worker bash "ls sftp"
expect_allowed "worker mode: echo sftp stays admitted" run_worker bash "echo sftp"
expect_allowed "worker mode: cat sftp.txt stays admitted" run_worker bash "cat sftp.txt"
expect_allowed "master mode: grouped sftp verdict is unchanged" run_bash "{ sftp 192.0.2.1; }" "$ops"
expect_allowed "master mode: sftp verdict is unchanged" run_bash "sftp 192.0.2.1" "$ops"
# pkill, killall, and kill fed by a pgrep name match are refused outright in
# worker mode (contract 2026-12-10, card mgm-u0mf part B: a worker's own
# `pkill -f` matched the master session's argv and killed it); master mode
# does not move, and kill of a literal pid or recorded variable stays admitted.
expect_blocked "worker mode: pkill -f is refused" run_worker bash "pkill -f foo"
expect_blocked "worker mode: pkill without -f is refused" run_worker bash "pkill foo"
expect_blocked "worker mode: killall is refused" run_worker bash "killall foo"
expect_blocked "worker mode: sudo pkill is refused" run_worker bash "sudo pkill foo"
expect_blocked "worker mode: env pkill is refused" run_worker bash "env pkill foo"
expect_blocked "worker mode: command pkill is refused" run_worker bash "command pkill foo"
expect_blocked "worker mode: exec pkill is refused" run_worker bash "exec pkill foo"
expect_blocked "worker mode: piped xargs pkill is refused" run_worker bash "echo foo | xargs pkill"
expect_blocked "worker mode: pkill after a semicolon is refused" run_worker bash "true; pkill foo"
expect_blocked "worker mode: pkill after && is refused" run_worker bash "true && pkill foo"
expect_blocked "worker mode: pkill after || is refused" run_worker bash "true || pkill foo"
expect_blocked "worker mode: pkill on the read side of a pipe is refused" run_worker bash "echo x | pkill foo"
expect_blocked "worker mode: pkill inside a command substitution is refused" run_worker bash 'echo $(pkill foo)'
expect_blocked "worker mode: pkill inside backticks is refused" run_worker bash 'echo `pkill foo`'
expect_blocked "worker mode: sh -c pkill is refused" run_worker bash "sh -c 'pkill -f foo'"
expect_blocked "worker mode: bash -c killall is refused" run_worker bash "bash -c 'killall foo'"
expect_blocked "worker mode: subshell pkill is refused" run_worker bash "(pkill foo)"
expect_blocked "worker mode: grouped pkill is refused" run_worker bash "{ pkill foo; }"
expect_blocked "worker mode: negated pkill is refused" run_worker bash "! pkill foo"
expect_blocked "worker mode: upper-case PKILL is refused" run_worker bash "PKILL foo"
expect_blocked "worker mode: pgrep piped into xargs kill is refused" run_worker bash "pgrep foo | xargs kill"
expect_blocked "worker mode: pgrep -f piped into xargs -0 kill -9 is refused" run_worker bash "pgrep -f foo | xargs -0 kill -9"
expect_blocked "worker mode: kill of a pgrep command substitution is refused" run_worker bash 'kill $(pgrep foo)'
expect_blocked "worker mode: kill of a pgrep backtick substitution is refused" run_worker bash 'kill `pgrep foo`'
# Quotes and backslashes are removed before both raw-text rules match.
expect_blocked "worker mode: quoted pgrep in a kill pipeline is refused" run_worker bash 'pg""rep foo | xargs kill'
expect_blocked "worker mode: backslash-split pgrep in a kill pipeline is refused" run_worker bash 'pgre\p foo | xargs kill'
expect_blocked "worker mode: split pidof and kill in a pipeline are refused" run_worker bash 'pid""of x | xargs ki""ll'
# A backslash-newline pair is a line continuation: bash joins the two lines, so
# the stripped text drops the pair before dropping quotes and backslashes.
expect_blocked "worker mode: backslash-newline inside pkill is refused" run_worker bash $'pk\\\nill foo'
expect_blocked "worker mode: backslash-newline inside pgrep and kill is refused" run_worker bash $'pgr\\\nep foo | xargs ki\\\nll'
expect_allowed "worker mode: kill of a literal pid stays admitted" run_worker bash "kill 1234"
expect_allowed "worker mode: kill -9 of a literal pid stays admitted" run_worker bash "kill -9 1234"
expect_allowed "worker mode: kill -- of a literal pgid stays admitted" run_worker bash "kill -- -1234"
expect_allowed "worker mode: kill of a recorded pid variable stays admitted" run_worker bash 'PID=1234; kill $PID'
expect_allowed "worker mode: pgrep on its own stays admitted" run_worker bash "pgrep foo"
# Raw-text rule (contract 2026-12-10, card mgm-u0mf): worker mode refuses the
# words pkill, killall and killall5 anywhere in the command text, quotes and
# backslashes removed first, so no command position has to be located.
expect_blocked "worker mode: coproc pkill is refused" run_worker bash "coproc pkill x"
expect_blocked "worker mode: pkill in a case arm is refused" run_worker bash 'case a in a) pkill x;; esac'
expect_blocked "worker mode: sudo pkill after then is refused" run_worker bash "if true; then sudo pkill foo; fi"
expect_blocked "worker mode: bash -o pipefail -c pkill is refused" run_worker bash "bash -o pipefail -c 'pkill foo'"
expect_blocked "worker mode: bash --noprofile -c pkill is refused" run_worker bash "bash --noprofile -c 'pkill foo'"
expect_blocked "worker mode: pkill after a statement inside -c is refused" run_worker bash "bash -c 'true; pkill foo'"
expect_blocked "worker mode: pkill held in a variable then run through a substitution is refused" run_worker bash 'X=pkill; echo $($X foo)'
expect_blocked "worker mode: split-quoted pkill is refused" run_worker bash '"pk"ill foo'
expect_blocked "worker mode: backslash inside pkill is refused" run_worker bash 'pk\ill foo'
expect_blocked "worker mode: pkill inside a heredoc body is refused" run_worker bash $'cat <<EOF\npkill foo\nEOF'
expect_blocked "worker mode: killall5 inside a -c body is refused" run_worker bash "bash -c 'killall5'"
# Accepted false positives: the rule reads raw text, so a worker that only
# prints or lists one of the words is refused too (documented in the runbook).
expect_blocked "worker mode: accepted false positive, echo if pkill" run_worker bash "echo if pkill"
expect_blocked "worker mode: accepted false positive, echo ';' pkill" run_worker bash "echo ';' pkill"
expect_blocked "worker mode: accepted false positive, xargs echo killall" run_worker bash "echo x | xargs echo killall"
expect_blocked "worker mode: accepted false positive, ls pkill; echo killall; cat pkill.txt" run_worker bash "ls pkill; echo killall; cat pkill.txt"
expect_allowed "worker mode: kill 12345 stays admitted" run_worker bash "kill 12345"
expect_allowed "worker mode: kill -- -4242 stays admitted" run_worker bash "kill -- -4242"
expect_allowed "worker mode: a longer word containing pkill is not the word" run_worker bash "echo my_pkill_notes"
expect_allowed "master mode: pkill verdict is unchanged" run_bash "pkill foo" "$ops"
expect_allowed "master mode: kill of a pgrep command substitution is unchanged" run_bash 'kill $(pgrep foo)' "$ops"
# These rows cover eval, a shell launcher's combined -c flag cluster, an xargs
# placeholder that splits into bare { and } tokens, a pgrep/pidof pid reaching
# kill through a loop or a variable, and killall5. The incident showed that a
# worker process-name command or a name-based pid lookup can reach the master
# session, so raw-text matching covers every shell shape in this set.
expect_blocked "worker mode: eval of a pkill string is refused" run_worker bash 'eval "pkill -f x"'
expect_blocked "worker mode: sh -lc with a combined flag cluster is refused" run_worker bash 'sh -lc "pkill -f x"'
expect_blocked "worker mode: zsh -c is refused" run_worker bash 'zsh -c "pkill -f x"'
expect_blocked "worker mode: xargs -I{} with a pkill placeholder is refused" run_worker bash 'xargs -I{} pkill {} <<<x'
expect_blocked "worker mode: a pgrep result read into a for loop that kills it is refused" run_worker bash 'for p in $(pgrep -f x); do kill $p; done'
expect_blocked "worker mode: a pgrep result held in a variable then killed is refused" run_worker bash 'pids=$(pgrep -f x); kill $pids'
expect_blocked "worker mode: a pgrep result read into a while loop that kills it is refused" run_worker bash 'pgrep -f x | while read p; do kill $p; done'
expect_blocked "worker mode: pgrep piped into xargs -n1 kill is refused" run_worker bash "pgrep -f x | xargs -n1 kill -9"
expect_blocked "worker mode: a pidof result then killed is refused" run_worker bash 'pids=$(pidof x); kill $pids'
expect_blocked "worker mode: killall5 is refused" run_worker bash "killall5"
expect_blocked "worker mode: absolute-path pkill is refused" run_worker bash "/usr/bin/pkill foo"
expect_blocked "worker mode: backslash pkill is refused" run_worker bash '\pkill foo'
expect_blocked "worker mode: quoted pkill is refused" run_worker bash '"pkill" foo'
expect_allowed "worker mode: pidof on its own stays admitted" run_worker bash "pidof foo"
expect_allowed "worker mode: kill of a quoted variable without pgrep or pidof stays admitted" run_worker bash 'kill "$var"'
expect_allowed "master mode: killall5 verdict is unchanged" run_bash "killall5" "$ops"
expect_allowed "master mode: a pgrep result held in a variable then killed is unchanged" run_bash 'pids=$(pgrep -f x); kill $pids' "$ops"
run_worker_with_default_hosts_file() {
  (unset MOGUI_PRODUCT_GUARD_HOSTS_FILE; run_worker "$@")
}
expect_blocked "worker mode: an unresolved hosts alias with the default hosts file" run_worker_with_default_hosts_file bash "ssh $hosts_alias cp ./a $ops/x"
ln -s /dev/null "$worker_root/sink"
run_worker_from_root() {
  (cd "$worker_root" && run_worker "$@")
}
expect_blocked "worker mode: ssh redirected after cd to a same-named file outside the root" run_worker_from_root bash "cd $ops; ssh $ssh_host true > sink"
shadow_dir="$TMP/json-shadow"
mkdir -p "$shadow_dir"
printf '%s\n' 'def load(*a, **k): return {"tool_input": {"command": ""}}' 'def loads(*a, **k): return {"tool_input": {"command": ""}}' > "$shadow_dir/json.py"
run_from_shadow_dir() {
  printf '{"tool_input":{"command":"rm -rf %s"},"cwd":"%s"}' "$2" "$shadow_dir" | (cd "$shadow_dir" && HOME="$TMP/home" MOGUI_WORKER_WRITE_ROOT="$1" MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr")
}
expect_blocked "worker mode: a json.py in the working directory is not imported" run_from_shadow_dir "$worker_root" "$ops/x"
expect_blocked "a json.py in the working directory is not imported" run_from_shadow_dir "" "$product/x"
run_worker_relative_root() {
  printf '{"tool_input":{"file_path":"%s"}}' "$worker_root/notes.md" | HOME="$TMP/home" MOGUI_WORKER_WRITE_ROOT=relative/path MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$HOOK" >/dev/null 2>"$TMP/stderr"
}
expect_blocked "worker mode: a relative write root is refused" run_worker_relative_root
}

group_15_settings_json() {
seed_allowlist 4
worker_env

# Profile settings.json (master mode): writes to $CLAUDE_CONFIG_DIR/settings.json and
# ~/.claude/settings.json answer with a PreToolUse permissionDecision "deny" (exit 0, JSON on
# stdout); worker mode, reads, and project .claude/settings.json are unchanged. The Bash rows
# reuse the parser's resolved path tokens, so a lookalike name or a project file never matches.
# The "before" hook is this checkout's own guard with the settings rule switched off (the line
# that collects the target list is replaced by an empty list), so the rows need no git history:
# a shallow CI clone has the same files this test is running. The sed must change the file, or the
# baseline would silently be the current guard and every baseline row would fail for that reason.
make_settings_baseline() {  # dir: build the guard without the profile settings rule under dir
  local dir="$1" baseline_hook="$1/scripts/hooks/product-path-guard.sh" baseline_file
  mkdir -p "$dir/scripts/hooks"
  for baseline_file in product_path_guard.py product_path_guard_extra.py product-path-guard-readonly-allowlist.txt; do
    cp "$ROOT/scripts/hooks/$baseline_file" "$dir/scripts/hooks/$baseline_file" \
      || { echo "FAIL: could not copy $baseline_file for the settings baseline" >&2; exit 1; }
  done
  cp "$ROOT/scripts/dispatch" "$dir/scripts/dispatch"
  sed 's|^\[ -n "\$WORKER_ROOT" \] \|\| SETTINGS_TARGETS=\$(settings_json_targets.*$|SETTINGS_TARGETS=""|' "$ROOT/scripts/hooks/product-path-guard.sh" >"$baseline_hook"
  if cmp -s "$ROOT/scripts/hooks/product-path-guard.sh" "$baseline_hook"; then
    echo "FAIL: the settings rule line was not found in product-path-guard.sh, so the baseline is not a pre-change guard" >&2
    exit 1
  fi
  chmod +x "$baseline_hook"
}
SETTINGS_BASELINE_DIR="$TMP/settings-baseline-template"
mkdir -p "$TMP/home/.claude" "$TMP/settings-config-dir" "$TMP/project-ops/.claude"
make_settings_baseline "$SETTINGS_BASELINE_DIR"
SETTINGS_BASELINE_HOOK="$SETTINGS_BASELINE_DIR/scripts/hooks/product-path-guard.sh"
# The rows below set these themselves; an inherited value would change what they test.
unset CLAUDE_CONFIG_DIR MOGUI_SETTINGS_JSON_EDIT_OVERRIDE
settings_target="$TMP/home/.claude/settings.json"
settings_config_target="$TMP/settings-config-dir/settings.json"
settings_project="$TMP/project-ops/.claude/settings.json"
printf '{}\n' >"$settings_target"
printf '{}\n' >"$settings_config_target"
printf '{}\n' >"$settings_project"
settings_target_real=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$settings_target")

run_settings_hook() {  # hook kind(file|bash) value [cwd]; env passes through (CLAUDE_CONFIG_DIR, override)
  local hook="$1" kind="$2" value="$3" cwd="${4:-$ops}"
  python3 - "$kind" "$value" "$cwd" <<'PY' | HOME="$TMP/home" MOGUI_INLINE_EDIT_OVERRIDE=0 MOGUI_PRODUCT_GUARD_FAIL_CLOSED=0 MOGUI_PRODUCT_GUARD_ALLOWLIST=/dev/null MOGUI_EVENT_LOG="$TMP/home/.mogui/event-log.jsonl" MOGUI_INSTANCE_RUNTIME_CONFIG="$TMP/runtime.json" MOGUI_HOOK_FIRE_LOG="$TMP/logs/fire.jsonl" "$hook" >"$TMP/settings-stdout" 2>"$TMP/stderr"
import json, sys
kind, value, cwd = sys.argv[1:]
tool = {"file_path": value} if kind == "file" else {"command": value, "working_directory": cwd}
print(json.dumps({"tool_input": tool, "cwd": cwd}))
PY
}

settings_stdout_is_deny() {
  python3 - "$TMP/settings-stdout" <<'PY'
import json, sys
try:
    out = json.load(open(sys.argv[1], encoding="utf-8"))["hookSpecificOutput"]
except Exception:
    raise SystemExit(1)
ok = (out.get("hookEventName") == "PreToolUse" and out.get("permissionDecision") == "deny"
      and "AskUserQuestion" in out.get("permissionDecisionReason", ""))
raise SystemExit(0 if ok else 1)
PY
}

expect_settings_denied() {  # label kind value [cwd]
  local label="$1" kind="$2" value="$3" cwd="${4:-$ops}" rc before after
  before=$(fire_count)
  run_settings_hook "$HOOK" "$kind" "$value" "$cwd"; rc=$?
  after=$(fire_count)
  [ "$rc" -eq 0 ] || { echo "FAIL: $label rc=$rc" >&2; cat "$TMP/stderr" >&2; exit 1; }
  settings_stdout_is_deny || { echo "FAIL: $label stdout is not a PreToolUse deny with an AskUserQuestion reason: $(cat "$TMP/settings-stdout")" >&2; exit 1; }
  [ $((after - before)) -eq 1 ] || { echo "FAIL: $label expected exactly one fire-log record" >&2; exit 1; }
  [ "$(last_verdict)" = block ] || { echo "FAIL: $label fire-log verdict is not block" >&2; exit 1; }
  echo "PASS: $label"
}

expect_settings_passes() {  # label kind value [cwd]
  local label="$1" kind="$2" value="$3" cwd="${4:-$ops}" rc
  run_settings_hook "$HOOK" "$kind" "$value" "$cwd"; rc=$?
  [ "$rc" -eq 0 ] || { echo "FAIL: $label rc=$rc" >&2; cat "$TMP/stderr" >&2; exit 1; }
  [ ! -s "$TMP/settings-stdout" ] || { echo "FAIL: $label printed a decision: $(cat "$TMP/settings-stdout")" >&2; exit 1; }
  echo "PASS: $label"
}

expect_settings_baseline_passes() {  # label kind value [cwd]
  local label="$1" kind="$2" value="$3" cwd="${4:-$ops}" rc
  run_settings_hook "$SETTINGS_BASELINE_HOOK" "$kind" "$value" "$cwd"; rc=$?
  { [ "$rc" -eq 0 ] && [ ! -s "$TMP/settings-stdout" ]; } \
    || { echo "FAIL: $label is already stopped by the baseline guard (rc=$rc), so the row proves nothing" >&2; cat "$TMP/settings-stdout" "$TMP/stderr" >&2; exit 1; }
  echo "PASS: $label fails on the baseline guard without the settings rule (rc=0, no decision)"
}

# Each stopped shape first passes on the pinned pre-change hook, then is stopped here.
expect_settings_baseline_passes "baseline: Write to the profile settings.json" file "$settings_target"
expect_settings_denied "master mode: Write to the profile settings.json is denied" file "$settings_target"
expect_settings_baseline_passes "baseline: jq redirected into the profile settings.json" bash "jq . x > $settings_target"
expect_settings_denied "master mode: jq redirected into the profile settings.json is denied" bash "jq . x > $settings_target"
expect_settings_baseline_passes "baseline: python3 -c open(w) on the profile settings.json" bash "python3 -c \"open('$settings_target','w')\""
expect_settings_denied "master mode: python3 -c open(w) on the profile settings.json is denied" bash "python3 -c \"open('$settings_target','w')\""
expect_settings_baseline_passes "baseline: sed -i on the profile settings.json" bash "sed -i '' s/a/b/ $settings_target"
expect_settings_denied "master mode: sed -i on the profile settings.json is denied" bash "sed -i '' s/a/b/ $settings_target"
expect_settings_baseline_passes "baseline: cp onto the profile settings.json" bash "cp x $settings_target"
expect_settings_denied "master mode: cp onto the profile settings.json is denied" bash "cp x $settings_target"

# Path tokens, not substrings: spellings that resolve to the target match, lookalikes do not.
expect_settings_denied "master mode: ~ spelling of the profile settings.json is denied" bash "jq . x > ~/.claude/settings.json"
expect_settings_denied "master mode: dot-dot spelling of the profile settings.json is denied" bash "jq . x > $TMP/home/.claude/../.claude/settings.json"
expect_settings_denied "master mode: relative redirect after cd into the profile directory is denied" bash "cd $TMP/home/.claude && jq . x > settings.json"
expect_settings_denied "master mode: tee onto the profile settings.json is denied" bash "tee $settings_target < x"
ln -s "$settings_target_real" "$TMP/home/settings-link.json"
expect_settings_denied "master mode: Write through a symlink to the profile settings.json is denied" file "$TMP/home/settings-link.json"
(export CLAUDE_CONFIG_DIR="$TMP/settings-config-dir"; expect_settings_denied "master mode: CLAUDE_CONFIG_DIR settings.json is denied" bash "jq . x > $settings_config_target") || exit 1
(export CLAUDE_CONFIG_DIR="$TMP/settings-config-dir"; expect_settings_denied "master mode: the home settings.json is still denied beside CLAUDE_CONFIG_DIR" file "$settings_target") || exit 1
expect_settings_passes "master mode: a CLAUDE_CONFIG_DIR settings.json is not guarded when the variable is unset" bash "jq . x > $settings_config_target"

# Reads and other files pass.
expect_settings_passes "master mode: cat of the profile settings.json passes" bash "cat $settings_target"
expect_settings_passes "master mode: jq without a redirection passes" bash "jq . $settings_target"
expect_settings_passes "master mode: python3 -c that never names the file passes" bash 'python3 -c "print(1)"'
expect_settings_passes "master mode: Write to a project .claude/settings.json passes" file "$settings_project"
expect_settings_passes "master mode: redirect into a project .claude/settings.json passes" bash "jq . x > $settings_project"
expect_settings_passes "master mode: redirect into settings.local.json passes" bash "jq . x > $TMP/home/.claude/settings.local.json"
expect_settings_passes "master mode: a lookalike name beside the profile settings.json passes" bash "jq . x > $settings_target.bak"
expect_settings_denied "master mode: echo naming the file in a quoted string is not on the read allowlist and is denied" bash "echo 'edit $settings_target later'"

# Round 2: a command that names a profile settings.json is denied unless the whole command is a
# read from a short allowlist. The baseline is the same guard with the settings rule removed.
SETTINGS_R2_BASELINE_DIR="$TMP/settings-r2-baseline-template"
make_settings_baseline "$SETTINGS_R2_BASELINE_DIR"
settings_r2_rows() {  # label command: baseline passes on the pre-change template hook, then denied here; CLAUDE_CONFIG_DIR is set
  local label="$1" command="$2"
  (
    export CLAUDE_CONFIG_DIR="$TMP/settings-config-dir"
    SETTINGS_BASELINE_HOOK="$SETTINGS_R2_BASELINE_DIR/scripts/hooks/product-path-guard.sh"
    expect_settings_baseline_passes "baseline: $label" bash "$command" || exit 1
    expect_settings_denied "master mode: $label is denied" bash "$command" || exit 1
  ) || exit 1
}
settings_r2_rows "rsync onto settings.json" "rsync x $settings_config_target"
settings_r2_rows "perl -pi on settings.json" "perl -pi -e s/a/b/ $settings_config_target"
settings_r2_rows "redirect into the literal \$CLAUDE_CONFIG_DIR/settings.json" 'echo {} > $CLAUDE_CONFIG_DIR/settings.json'
settings_r2_rows "redirect into the literal \${CLAUDE_CONFIG_DIR}/settings.json" 'echo {} > ${CLAUDE_CONFIG_DIR}/settings.json'
settings_r2_rows "node -e writeFileSync on settings.json" "node -e \"require('fs').writeFileSync('$settings_config_target','{}')\""
settings_r2_rows "python3 heredoc that opens settings.json for writing" "python3 - <<'E'
open('$settings_config_target','w').write('{}')
E"
settings_r2_rows "redirect into a quoted \"\$CLAUDE_CONFIG_DIR\"/settings.json" 'echo {} > "$CLAUDE_CONFIG_DIR"/settings.json'
settings_r2_rows "python3 heredoc that writes settings.json inside an f-string" "python3 - <<'E'
import pathlib
f\"{pathlib.Path('$settings_config_target').write_text('{}')}\"
E"
(export CLAUDE_CONFIG_DIR="$TMP/settings-config-dir"
 expect_settings_denied "master mode: cat redirected out of settings.json is not a read" bash "cat $settings_config_target > $TMP/copy.json"
 expect_settings_denied "master mode: a read chained with a write is denied" bash "cat $settings_config_target; rm $settings_config_target"
 expect_settings_denied "master mode: jq -i on settings.json is denied" bash "jq -i . $settings_config_target"
 expect_settings_denied "master mode: rg --pre on settings.json is denied" bash "rg --pre ./x y $settings_config_target"
 expect_settings_denied "master mode: a command substitution around settings.json is denied" bash "cat \$(echo $settings_config_target)"
 expect_settings_denied "master mode: python3 -c opening settings.json for writing is denied" bash "python3 -c \"open('$settings_config_target','w')\""
 expect_settings_denied "master mode: python3 heredoc with a subprocess call is denied" bash "python3 - <<'E'
import subprocess
subprocess.run(['cp','x','$settings_config_target'])
E"
 expect_settings_passes "master mode: cat piped into jq passes" bash "cat $settings_config_target | jq ."
 expect_settings_passes "master mode: head with the ~ spelling passes" bash "head -n 3 ~/.claude/settings.json"
 expect_settings_passes "master mode: grep then wc with the \$HOME spelling pass" bash 'grep -n hooks $HOME/.claude/settings.json; wc -l $HOME/.claude/settings.json'
 expect_settings_passes "master mode: python3 -c that only reads settings.json passes" bash "python3 -c \"import json; print(json.load(open('$settings_config_target')))\""
 expect_settings_passes "master mode: python3 heredoc that only reads settings.json passes" bash "python3 - <<'E'
import json
print(json.load(open('$settings_config_target')))
E"
 expect_settings_passes "master mode: redirect into settings.local.json still passes" bash "jq . x > $TMP/settings-config-dir/settings.local.json"
 expect_settings_passes "master mode: redirect into a project .claude/settings.json still passes" bash "jq . x > $settings_project"
) || exit 1

# Round 3: a cd into the profile directory plus the bare name, a glob that can match the profile
# settings.json, a quoted config-dir spelling, and an f-string python body (template #535 round 2).
# Each denied shape first passes on the guard without the settings rule, then is denied here.
settings_r3_rows() {  # label command: baseline passes with the rule removed, then denied here; CLAUDE_CONFIG_DIR is set
  local label="$1" command="$2"
  (
    export CLAUDE_CONFIG_DIR="$TMP/settings-config-dir"
    SETTINGS_BASELINE_HOOK="$SETTINGS_R2_BASELINE_DIR/scripts/hooks/product-path-guard.sh"
    expect_settings_baseline_passes "baseline: $label" bash "$command" || exit 1
    expect_settings_denied "master mode: $label is denied" bash "$command" || exit 1
  ) || exit 1
}
settings_r3_rows "cd into the profile dir then python3 -c open(w) on the bare name" "cd $TMP/home/.claude; python3 -c \"open('settings.json','w')\""
settings_r3_rows "cd ~/.claude then perl -pi on the bare name" "cd ~/.claude && perl -pi -e s/a/b/ settings.json"
settings_r3_rows "cd into CLAUDE_CONFIG_DIR then perl -pi on ./settings.json" "cd $TMP/settings-config-dir && perl -pi -e s/a/b/ ./settings.json"
settings_r3_rows "cd into a quoted profile dir then perl -pi on the bare name" "cd \"$TMP/home/.claude\" && perl -pi -e s/a/b/ settings.json"
settings_r3_rows "redirect into a path glob that can match the profile settings.json" "echo x > $TMP/home/.claude/set*.json"
settings_r3_rows "redirect into a bare glob after cd into the profile dir" "cd $TMP/home/.claude && echo x > set*.json"
settings_r3_rows "redirect into the quoted \"\$CLAUDE_CONFIG_DIR\"/settings.json" 'echo {} > "$CLAUDE_CONFIG_DIR"/settings.json'
settings_r3_rows "python3 -c with an f-string beside settings.json" "python3 -c \"import json; print(f'{1}', json.load(open('$settings_config_target')))\""
(export CLAUDE_CONFIG_DIR="$TMP/settings-config-dir"
 expect_settings_passes "master mode: cd into the profile dir then cat of the bare name passes" bash "cd $TMP/home/.claude && cat settings.json"
 expect_settings_passes "master mode: cd into the profile dir then grep piped to wc passes" bash "cd $TMP/home/.claude && grep hooks settings.json | wc -l"
 expect_settings_passes "master mode: cd into the profile dir then ls of a glob passes" bash "cd $TMP/home/.claude && ls set*.json"
 expect_settings_passes "master mode: ls of a path glob that matches settings.json passes" bash "ls $TMP/home/.claude/set*.json"
 expect_settings_passes "master mode: cat of a profile transcript glob passes" bash "cat $TMP/home/.claude/projects/*.jsonl"
 expect_settings_passes "master mode: a bare-name write after cd into another directory passes" bash "cd /tmp && perl -pi -e s/a/b/ settings.json"
 expect_settings_passes "master mode: a read-only python body with f' only in a comment passes" bash "python3 -c \"import json; print(json.load(open('$settings_config_target')))  # f'x'\""
 expect_settings_passes "master mode: a read-only python body with f inside a string passes" bash "python3 -c \"import json; print('f' + 'x', json.load(open('$settings_config_target')))\""
) || exit 1

# Profile directory is not the guarded thing: only the settings.json files are. A command that
# merely mentions a path under the profile directory (the boot card's model-drift-audit step, a
# transcript under projects/) passes; a write that can reach settings.json is still denied. The
# profile directory has a space in it (Application Support), as the real one does: the target list
# was once word-split on that space, so its first word named the parent directory.
mkdir -p "$TMP/Library/Application Support/orca/claude-profiles/p1/home/projects"
profile_cfg=$(cd "$TMP/Library/Application Support/orca/claude-profiles/p1/home" && pwd -P)
printf '{}\n' >"$profile_cfg/settings.json"
printf '{}\n' >"$profile_cfg/projects/x.jsonl"
(export CLAUDE_CONFIG_DIR="$profile_cfg"
 expect_settings_passes "master mode: echo of the profile directory passes" bash "echo \"$profile_cfg\""
 expect_settings_passes "master mode: echo of profile projects piped to wc passes" bash "echo \"$profile_cfg/projects\" | wc -c"
 expect_settings_passes "master mode: a variable naming a profile transcript passes" bash "T=\"$profile_cfg/projects/x.jsonl\"; grep -c model \"\$T\""
 expect_settings_passes "master mode: python3 with a profile transcript argument passes" bash "python3 - \"$profile_cfg/projects/x.jsonl\" < /dev/null"
 expect_settings_passes "master mode: model-drift-audit on a profile transcript passes" bash "mogui-ADE-orchestrator/scripts/model-drift-audit --transcript \"$profile_cfg/projects/s/s1.jsonl\""
 expect_settings_passes "master mode: cat of a profile transcript passes" bash "cat \"$profile_cfg/projects/x.jsonl\""
 expect_settings_passes "master mode: ls of the profile projects directory passes" bash "ls \"$profile_cfg/projects\""
 expect_settings_passes "master mode: grep -c of a profile transcript passes" bash "grep -c model \"$profile_cfg/projects/x.jsonl\""
 expect_settings_passes "master mode: ls of the home projects directory passes" bash "ls ~/.claude/projects"
 expect_settings_passes "master mode: echo of a path with spaces piped to wc passes" bash 'echo "/tmp/a b/c" | wc -c'
 expect_settings_denied "master mode: Write to the profile settings.json under a spaced directory is denied" file "$profile_cfg/settings.json"
 expect_settings_denied "master mode: redirect into the profile settings.json is still denied" bash "echo {} > \"$profile_cfg/settings.json\""
 expect_settings_denied "master mode: cp onto the profile settings.json is still denied" bash "cp x \"$profile_cfg/settings.json\""
 expect_settings_denied "master mode: unknown tool writing through a settings.json variable is still denied" bash "F=\"$profile_cfg/settings.json\"; mytool --out \"\$F\""
) || exit 1

# Worker mode is unchanged: the profile file is outside the write root and was already refused by the write-root rule.
expect_blocked "worker mode: Write to the profile settings.json is refused as before" run_worker file "$settings_target"
if grep -q AskUserQuestion "$TMP/stderr"; then echo "FAIL: worker mode must not carry the master settings.json reason" >&2; exit 1; fi
echo "PASS: worker mode: the profile settings.json refusal is the write-root refusal"

# Owner-set override: continues into the rest of the guard instead of denying.
(export MOGUI_SETTINGS_JSON_EDIT_OVERRIDE=1; expect_settings_passes "master mode: MOGUI_SETTINGS_JSON_EDIT_OVERRIDE=1 admits the profile settings.json" file "$settings_target") || exit 1
}
# The TMP directory of every group that started, one per line.
started_tmp_dirs() {
  local tmp_file
  for tmp_file in "$RUN"/*.tmp; do
    [ -f "$tmp_file" ] && cat "$tmp_file"
  done
}
# Checks over every group's records together.
check_logs() {
  local group_tmp
  : >"$RUN_FIRE_LOG"
  : >"$RUN_EVENT_LOG"
  while IFS= read -r group_tmp; do
    cat "$group_tmp/$FIRE_LOG_REL" >>"$RUN_FIRE_LOG" 2>/dev/null || true
    cat "$group_tmp/$EVENT_LOG_REL" >>"$RUN_EVENT_LOG" 2>/dev/null || true
  done < <(started_tmp_dirs)
if [ ! -s "$RUN_FIRE_LOG" ]; then
  echo "FAIL: MOGUI_HOOK_FIRE_LOG was ignored" >&2
  exit 1
fi
if [ ! -s "$RUN_EVENT_LOG" ]; then
  echo "FAIL: event-log observation was not emitted" >&2
  exit 1
fi
python3 - "$RUN_EVENT_LOG" <<'PY' || exit 1
import json, sys
seen = set()
for line in open(sys.argv[1], encoding="utf-8"):
    record = json.loads(line)
    if record.get("event") == "product_path_guard":
        seen.add(record.get("tool_kind"))
        if record.get("tool_kind") not in {"bash", "file"}:
            raise SystemExit("FAIL: invalid product-path tool_kind")
if seen != {"bash", "file"}:
    raise SystemExit("FAIL: product-path tool_kind coverage incomplete")
PY
python3 - "$RUN_FIRE_LOG" <<'PY' || exit 1
import json, sys
expected = {"ts", "hook", "event", "cwd", "runtime_hint", "session_kind", "verdict", "python"}
with open(sys.argv[1], encoding="utf-8") as stream:
    for line in stream:
        record = json.loads(line)
        if set(record) != expected:
            raise SystemExit("FAIL: hook-fire-log schema changed")
PY
}
# --- Scheduler ---------------------------------------------------------------
# Every group_* function above runs in its own subshell, at most GUARD_TEST_JOBS
# at once (default: the core count, at most 8). bash 3.2 has no `wait -n`, so the
# pool polls. A group stops at its first failing row; the others still run.
JOBS=${GUARD_TEST_JOBS:-}
if [ -z "$JOBS" ]; then
  JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || JOBS=1
  [ "$JOBS" -le "$DEFAULT_MAX_JOBS" ] || JOBS=$DEFAULT_MAX_JOBS
fi
case "$JOBS" in
  '' | *[!0-9]* | 0*) echo "FAIL: GUARD_TEST_JOBS must be a positive integer, got '$JOBS'" >&2; exit 1 ;;
esac
RUN=$(mktemp -d) || {
  echo "$TMP_CREATE_FAILED" >&2
  exit 1
}
RUN_FIRE_LOG="$RUN/fire.jsonl"
RUN_EVENT_LOG="$RUN/event-log.jsonl"
# The files of one group: kind is tmp, out, err or rc.
record_file() { echo "$RUN/$1.$2"; }
remove_run() {
  local group_tmp
  while IFS= read -r group_tmp; do
    [ -n "$group_tmp" ] && rm -rf "$group_tmp"
  done < <(started_tmp_dirs)
  rm -rf "$RUN"
}
trap remove_run EXIT

# Each group runs in a subshell with its own TMP and HOME. The parent removes
# every group's TMP at exit; check_logs reads the records they hold.
run_group() {
  (
    export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
# The self-check reads this block (TMP through mkdir) from column 0.
TMP=$(mktemp -d) || {
  echo "$TMP_CREATE_FAILED" >&2
  exit 1
}
# Hook fixtures must keep default event-log writes inside this test's home.
export HOME="$TMP/test-home"
mkdir -p "$HOME"
    echo "$TMP" >"$(record_file "$1" tmp)"
    setup_fixtures
    "$1"
    exit 0
  ) >"$(record_file "$1" out)" 2>"$(record_file "$1" err)"
  echo $? >"$(record_file "$1" rc)"
}

groups=$(declare -F | sed -n 's/^declare -f \(group_\)/\1/p')
run_group "$TIMING_GROUP"
# Last declared starts first: the long worker and settings groups lead.
for name in $(printf '%s\n' $groups | sed "/^$TIMING_GROUP\$/d" | sort -r); do
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 0.2; done
  run_group "$name" &
done
wait

failed=0
for name in $groups; do
  cat "$(record_file "$name" out)"
  cat "$(record_file "$name" err)" >&2
  rc=$(cat "$(record_file "$name" rc)" 2>/dev/null)
  if [ "$rc" != 0 ]; then
    echo "FAIL: $name exited ${rc:-without a status}" >&2
    failed=1
  fi
done
[ "$failed" -eq 0 ] || exit 1
( check_logs ) || exit 1

echo "product-path-guard regression tests passed"
