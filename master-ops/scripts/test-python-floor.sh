#!/bin/bash
# One-interpreter-contract floor: the six wired hooks, repo-write-guard.sh,
# and harness-selfcheck.sh all honor MOGUI_PYTHON instead of a bare python3.
# docs/runbooks/python-interpreter.md names the standard this checks against.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SELFCHECK="$ROOT/scripts/harness-selfcheck.sh"
GUARD="$ROOT/scripts/hooks/product-path-guard.sh"
STANDARD_FILE="$ROOT/.python-version"
FLOOR_FILES=(
  "$ROOT/scripts/hooks/product-path-guard.sh"
  "$ROOT/scripts/hooks/bash-bare-cd-warn.sh"
  "$ROOT/scripts/hooks/bash-output-size-warn.sh"
  "$ROOT/scripts/hooks/bash-output-trim-warn.sh"
  "$ROOT/scripts/hooks/orch-inbox-warn.sh"
  "$ROOT/scripts/hooks/tracker-check.sh"
  "$ROOT/scripts/hooks/repo-write-guard.sh"
  "$SELFCHECK"
)
AVAILABLE_FLOOR_FILES=()
for floor_file in "${FLOOR_FILES[@]}"; do
  [ -f "$floor_file" ] && AVAILABLE_FLOOR_FILES+=("$floor_file")
done
FLOOR_FILES=("${AVAILABLE_FLOOR_FILES[@]}")

STATE_SCRATCH=$(mktemp -d)
trap 'rm -rf "${STATE_SCRATCH:?}"' EXIT
# harness-selfcheck.sh defaults STATE_DIR to $HOME/.mogui; keep any run off the seat's Orca release state.
export MOGUI_STATE_DIR="$STATE_SCRATCH"
# The self-check also writes $HOME/.mogui/orca-version.txt, which MOGUI_STATE_DIR does not move: use a scratch HOME.
MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"; export MISE_DATA_DIR
export HOME="$STATE_SCRATCH/home"; mkdir -p "$HOME"

F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }
skip() { echo "  skip: $*"; }

selfcheck_verdict() {
  # First "<word>: Python:" line's leading word, or empty if none printed.
  printf '%s\n' "$1" | grep -o '^[a-z]*: Python:' | head -1 | cut -d: -f1
}

# --- no-bare-python3-left ---
# The lint strips these literals, then looks for a bare python3. The last one is the guard's regex literal
# python3?\s+ : it matches command text a worker typed and never starts an interpreter.
strip_exempt_python3_literals() {
  sed -e 's/\${MOGUI_GUARD_PYTHON:-\${MOGUI_PYTHON:-python3}}//g' \
      -e 's/\${MOGUI_PYTHON:-python3}//g' \
      -e 's#/usr/bin/python3##g' \
      -e 's/"python", "python3"/"python"/g' \
      -e 's/name == "python3"/name == PYFLOOR_PARSER_NAME_LITERAL/g' \
      -e 's/| python3//g' \
      -e 's/python3?\\s+//g'
}

case_no_bare_python3_left() {
  local file leftover=0 hit
  for file in "${FLOOR_FILES[@]}"; do
    hit=$(grep -vE '^[[:space:]]*#' "$file" | strip_exempt_python3_literals | grep -n 'python3' || true)
    if [ -n "$hit" ]; then
      leftover=1
      while IFS= read -r line; do
        echo "    leftover in ${file#"$ROOT"/}: $line"
      done <<<"$hit"
    fi
  done
  if [ "$leftover" -eq 0 ]; then
    ok "no-bare-python3-left"
  else
    fail "no-bare-python3-left"
  fi
}

# --- regex-literal-exemption-is-narrow ---
# The python3?\s+ exemption removes that one literal and nothing else: a line holding only the literal is clean,
# and a real bare python3 call on the same line is still reported.
case_regex_literal_exemption_is_narrow() {
  local literal_only mixed
  literal_only=$(printf '%s\n' 'inline = re.fullmatch(r"python3?\s+-c\s+x", text)' | strip_exempt_python3_literals | grep -c 'python3' || true)
  mixed=$(printf '%s\n' 'inline = re.fullmatch(r"python3?\s+-c\s+x", text); python3 x.py' | strip_exempt_python3_literals | grep -c 'python3' || true)
  if [ "$literal_only" = 0 ] && [ "$mixed" = 1 ]; then
    ok "regex-literal-exemption-is-narrow"
  else
    fail "regex-literal-exemption-is-narrow (literal-only hits=$literal_only, mixed-line hits=$mixed)"
  fi
}

# --- selfcheck-standard-ok ---
case_selfcheck_standard_ok() {
  if [ ! -f "$STANDARD_FILE" ]; then
    skip "selfcheck-standard-ok (.python-version absent)"
    return
  fi
  local standard matching version out verdict
  standard=$(tr -d '[:space:]' <"$STANDARD_FILE")
  matching=$(command -v python3 2>/dev/null) || matching=""
  if [ -n "$matching" ]; then
    version=$("$matching" -c 'import sys; print(".".join(map(str, sys.version_info[:3])))' 2>/dev/null) || version=""
    [ "$version" = "$standard" ] || matching=""
  fi
  if [ -z "$matching" ]; then
    skip "selfcheck-standard-ok (no python3 on PATH matches standard $standard)"
    return
  fi
  out=$(MOGUI_PYTHON="$matching" bash "$SELFCHECK" 2>&1) || true
  verdict=$(selfcheck_verdict "$out")
  if [ "$verdict" = "ok" ]; then
    ok "selfcheck-standard-ok"
  else
    fail "selfcheck-standard-ok (verdict=${verdict:-<none>})"
  fi
}

# --- selfcheck-system-warns-or-fails ---
case_selfcheck_system_warns_or_fails() {
  if [ ! -x /usr/bin/python3 ]; then
    skip "selfcheck-system-warns-or-fails (/usr/bin/python3 absent)"
    return
  fi
  if [ ! -f "$STANDARD_FILE" ]; then
    skip "selfcheck-system-warns-or-fails (.python-version absent)"
    return
  fi
  local sys_version standard out verdict
  sys_version=$(/usr/bin/python3 -c 'import sys; print(".".join(map(str, sys.version_info[:3])))' 2>/dev/null) || sys_version=""
  if [ -z "$sys_version" ]; then
    skip "selfcheck-system-warns-or-fails (/usr/bin/python3 does not execute)"
    return
  fi
  standard=$(tr -d '[:space:]' <"$STANDARD_FILE" 2>/dev/null) || standard=""
  if [ "$sys_version" = "$standard" ]; then
    skip "selfcheck-system-warns-or-fails (system python3 already matches standard)"
    return
  fi
  out=$(MOGUI_PYTHON=/usr/bin/python3 bash "$SELFCHECK" 2>&1) || true
  verdict=$(selfcheck_verdict "$out")
  case "$verdict" in
    warn | fail) ok "selfcheck-system-warns-or-fails (verdict=$verdict)" ;;
    *) fail "selfcheck-system-warns-or-fails (verdict=${verdict:-<none>}, expected warn or fail)" ;;
  esac
}

# --- selfcheck-missing-interpreter-fails ---
case_selfcheck_missing_interpreter_fails() {
  local out rc verdict
  out=$(MOGUI_PYTHON=/nonexistent/python3 bash "$SELFCHECK" 2>&1)
  rc=$?
  verdict=$(selfcheck_verdict "$out")
  if [ "$rc" -ge 1 ] && [ "$rc" -lt 128 ]; then
    ok "selfcheck-missing-interpreter-fails (exit code sane)"
  else
    fail "selfcheck-missing-interpreter-fails (verdict=${verdict:-<none>}, rc=$rc)"
  fi
}

# --- fire-log-names-interpreter ---
case_fire_log_names_interpreter() {
  local tmp fire_log config resolved py_exec recorded
  tmp=$(mktemp -d)
  fire_log="$tmp/fire.jsonl"
  config="$tmp/instance-runtime.json"
  mkdir -p "$tmp/product"
  printf '{"product_repositories": ["%s"]}\n' "$tmp/product" >"$config"
  resolved=$(command -v "${MOGUI_PYTHON:-python3}" 2>/dev/null) || resolved=""
  if [ -z "$resolved" ]; then
    fail "fire-log-names-interpreter (no interpreter resolved)"
    rm -rf "$tmp"
    return
  fi
  py_exec=$("$resolved" -c 'import sys; print(sys.executable)')
  printf '{"tool_input": {"command": "ls"}}' \
    | MOGUI_HOOK_FIRE_LOG="$fire_log" MOGUI_PYTHON="$resolved" MOGUI_INSTANCE_RUNTIME_CONFIG="$config" \
      "$GUARD" >/dev/null 2>&1 || true
  if [ ! -s "$fire_log" ]; then
    fail "fire-log-names-interpreter (no fire log written)"
    rm -rf "$tmp"
    return
  fi
  recorded=$(tail -n1 "$fire_log" | "$resolved" -c 'import json,sys; print(json.loads(sys.stdin.readline()).get("python",""))')
  if [ "$recorded" = "$py_exec" ]; then
    ok "fire-log-names-interpreter"
  else
    fail "fire-log-names-interpreter (recorded=$recorded expected=$py_exec)"
  fi
  rm -rf "$tmp"
}

# --- fire-log-survives-broken-interpreter ---
case_fire_log_survives_broken_interpreter() {
  local tmp fire_log config reader recorded
  tmp=$(mktemp -d)
  fire_log="$tmp/fire.jsonl"
  config="$tmp/instance-runtime.json"
  mkdir -p "$tmp/product"
  printf '{"product_repositories": ["%s"]}\n' "$tmp/product" >"$config"
  printf '{"tool_input": {"command": "ls"}}' \
    | MOGUI_HOOK_FIRE_LOG="$fire_log" MOGUI_PYTHON=/nonexistent/python3 MOGUI_INSTANCE_RUNTIME_CONFIG="$config" \
      "$GUARD" >/dev/null 2>&1 || true
  if [ ! -s "$fire_log" ]; then
    fail "fire-log-survives-broken-interpreter (no fire log written)"
    rm -rf "$tmp"
    return
  fi
  reader=$(command -v python3 2>/dev/null) || reader=""
  if [ -z "$reader" ]; then
    fail "fire-log-survives-broken-interpreter (no interpreter to read the fixture's own fire log)"
    rm -rf "$tmp"
    return
  fi
  recorded=$(tail -n1 "$fire_log" | "$reader" -c 'import json,sys; print(json.loads(sys.stdin.readline()).get("python",""))')
  if [ "$recorded" = "unresolved" ]; then
    ok "fire-log-survives-broken-interpreter"
  else
    fail "fire-log-survives-broken-interpreter (recorded=${recorded:-<none>})"
  fi
  rm -rf "$tmp"
}

case_no_bare_python3_left
case_regex_literal_exemption_is_narrow
case_selfcheck_standard_ok
case_selfcheck_system_warns_or_fails
case_selfcheck_missing_interpreter_fails
case_fire_log_names_interpreter
case_fire_log_survives_broken_interpreter

if [ "$F" -eq 0 ]; then
  echo "test-python-floor: OK"
  exit 0
else
  echo "test-python-floor: FAILED"
  exit 1
fi
