#!/bin/bash
# Python-floor lint for the files this template ships: the six wired hooks
# (product-path-guard.sh, bash-bare-cd-warn.sh, bash-output-size-warn.sh,
# bash-output-trim-warn.sh, orch-inbox-warn.sh, tracker-check.sh) and
# harness-selfcheck.sh (when the tree has it) must not call a bare python3 (they use MOGUI_PYTHON),
# and product-path-guard.sh must record the interpreter it ran with in its
# fire log, including when MOGUI_PYTHON is broken. It does not check the
# self-check's interpreter verdict, repo-write-guard.sh, a python-interpreter
# runbook or a .python-version file: the template ships none of them.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
GUARD="$ROOT/scripts/hooks/product-path-guard.sh"
FLOOR_FILES=(
  "$ROOT/scripts/hooks/product-path-guard.sh"
  "$ROOT/scripts/hooks/bash-bare-cd-warn.sh"
  "$ROOT/scripts/hooks/bash-output-size-warn.sh"
  "$ROOT/scripts/hooks/bash-output-trim-warn.sh"
  "$ROOT/scripts/hooks/orch-inbox-warn.sh"
  "$ROOT/scripts/hooks/tracker-check.sh"
)
# harness-selfcheck.sh is instance-owned (template_common.py): a rendered copy
# of the template ships none, so it is linted when present and may be absent
# only while template_common.py in this same tree still lists it as owned.
SELFCHECK="$ROOT/scripts/harness-selfcheck.sh"
if [ -f "$SELFCHECK" ]; then
  FLOOR_FILES+=("$SELFCHECK")
elif ! grep -Eq '^[[:space:]]*"scripts/harness-selfcheck\.sh",?[[:space:]]*$' "$ROOT/scripts/template_common.py" 2>/dev/null; then
  echo "FAIL: floor file is missing: scripts/harness-selfcheck.sh" >&2
  exit 1
fi
for floor_file in "${FLOOR_FILES[@]}"; do
  [ -f "$floor_file" ] || { echo "FAIL: floor file is missing: ${floor_file#"$ROOT"/}" >&2; exit 1; }
done

F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }
skip() { echo "  skip: $*"; }

# --- no-bare-python3-left ---
# The lint strips these literals, then looks for a bare python3. The last one is the guard's regex literal
# python3?\s+ : it matches command text a worker typed and never starts an interpreter.
strip_exempt_python3_literals() {
  sed -e 's/\${MOGUI_GUARD_PYTHON:-\${MOGUI_PYTHON:-python3}}//g' \
      -e 's/\${MOGUI_PYTHON:-python3}//g' \
      -e 's#/usr/bin/python3##g' \
      -e 's/"python", "python3"/"python"/g' \
      -e 's/name == "python3"/name == PYFLOOR_PARSER_NAME_LITERAL/g' \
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
case_fire_log_names_interpreter
case_fire_log_survives_broken_interpreter

if [ "$F" -eq 0 ]; then
  echo "test-python-floor: OK"
  exit 0
else
  echo "test-python-floor: FAILED"
  exit 1
fi
