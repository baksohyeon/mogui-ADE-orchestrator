#!/bin/bash
# Caller-context classification and scratch-home verdicts.
# Each behavior is checked against a removal mutant.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPTS_DIR="$ROOT/scripts"
CHECK="$SCRIPTS_DIR/orca-release-check"
CALL_LIST="$SCRIPTS_DIR/orca-call-list"
GUARD="$SCRIPTS_DIR/lib/seat-state-guard.sh"
TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$TMP/home"
export MOGUI_STATE_DIR="$TMP/state"
export STATE_DIR="$MOGUI_STATE_DIR"
export ORCA_RELEASE_STATE="$STATE_DIR/orca-release-state.json"
export ORCA_RELEASE_REPORT="$STATE_DIR/orca-release-report.md"
mkdir -p "$HOME" "$STATE_DIR"
BIN_DIR="$TMP/bin"
FAKE_ORCA="$BIN_DIR/orca"
ROOT_FIXTURE="$TMP/root"
BASELINE="$TMP/baseline.json"
SUMMARY="$TMP/out-summary.txt"
RUN_CODE_ROWS="$TMP/run-code-rows.py"
IGNORING_TEST="$TMP/ignoring-test.sh"
TEST_LABEL="scripts/test-ignores-state-dir.sh"
MUTANT_DIR="$TMP/mutant"
MUTANT_CHECK="$MUTANT_DIR/orca-release-check"
BROAD_MUTANT_DIR="$TMP/broad-mutant"
BROAD_MUTANT_CHECK="$BROAD_MUTANT_DIR/orca-release-check"
TERMINAL_MUTANT_DIR="$TMP/mutant2"
TERMINAL_MUTANT_CHECK="$TERMINAL_MUTANT_DIR/orca-release-check"
F=0
ok() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; F=1; }

# --- fixtures: a fake orca, a one-command baseline whose digest is stale, an empty call root ---
mkdir -p "$BIN_DIR" "$ROOT_FIXTURE" "$STATE_DIR"
cat >"$FAKE_ORCA" <<'EOF'
#!/bin/bash
case "$*" in
  "status --json") echo '{"result":{"runtime":{"appVersion":"1.5.0"}}}' ;;
  "agent-context --json")
    echo '{"schemaVersion":1,"commandCount":1,"commands":[{"command":"task-list","flags":[],"usage":"orca task-list"}]}' ;;
  "orchestration run-current --json")
    case "${FAKE_ORCA_RUN_CONTEXT:-none}" in
      none) echo '{"ok":true,"result":{"runId":null}}' ;;
      bound) echo '{"ok":true,"result":{"runId":"fixture-run","objective":"fixture objective"}}' ;;
      unreadable) echo 'error: unavailable' >&2; exit 1 ;;
      missing) echo '{"ok":true,"result":{}}' ;;
      non_object) echo '{"ok":true,"result":[]}' ;;
      legacy) echo '{"ok":true,"result":{"run":null}}' ;;
      invalid) echo 'invalid JSON' ;;
      failed) echo '{"ok":false,"result":{"runId":null}}' ;;
    esac ;;
  "task-list --help") echo "Usage: orca task-list" ;;
  "task-list --json")
    if [ "${FAKE_ORCA_ERROR_STREAM:-stderr}" = stdout ]; then
      printf '%s\n' "${FAKE_ORCA_ERROR:-error: selector_not_found}"
    else
      printf '%s\n' "${FAKE_ORCA_ERROR:-error: selector_not_found}" >&2
    fi
    exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$FAKE_ORCA"
cat >"$BASELINE" <<'EOF'
{"appVersion":"1.4.0","minimumAppVersion":"1.0.0","schemaVersion":1,"verifiedAt":"2026-12-08T00:00:00Z",
 "watchedCommands":["task-list"],"commandDigests":{"task-list":"stale"}}
EOF

# run_check <check-script-dir> <fake-orca-error> [terminal-handle]: prints the verdict fields on one line.
# The handle defaults to unset (a caller with no Orca terminal context); these rows may themselves run inside one.
run_check() {
  local dir="$1" error="$2" handle="${3:-}" state="$TMP/out-state.json" report="$TMP/out-report.md"
  rm -f "$state" "$report"
  env -u ORCA_TERMINAL_HANDLE ${handle:+ORCA_TERMINAL_HANDLE="$handle"} \
    FAKE_ORCA_RUN_CONTEXT=none FAKE_ORCA_ERROR_STREAM=stderr FAKE_ORCA_ERROR="$error" ORCA_BIN="$FAKE_ORCA" ORCA_RELEASE_SKIP_DOCS=1 \
    "$dir/orca-release-check" --check --state "$state" --report "$report" \
    --baseline "$BASELINE" --root "$ROOT_FIXTURE" >"$SUMMARY" 2>&1
  printf 'broken=%s verdict=%s\n' \
    "$(sed -n 's/^Orca release: .*[, ]\([0-9][0-9]*\) broken).*/\1/p' "$SUMMARY")" \
    "$(grep -o '`task-list`: \*\*[a-z]*\*\*' "$report" | head -1 | sed 's/.*\*\*\(.*\)\*\*/\1/')"
}

# Readable docs and an unchanged watched digest expose a hidden R2 pass.
cat >"$RUN_CODE_ROWS" <<'PYCODE'
import importlib.util
import json
import os
from pathlib import Path
import sys
from importlib.machinery import SourceFileLoader

loader = SourceFileLoader("run_code_checker", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)
command = {"command": "task-list", "flags": [], "usage": "orca task-list"}
baseline = json.loads(Path(sys.argv[3]).read_text())
baseline["commandDigests"]["task-list"] = module._command_digest(command)
call = {"command": "task-list", "flags": [], "fields": []}
os.environ["ORCA_TERMINAL_HANDLE"] = "term_fake"
failed = False
os.environ["FAKE_ORCA_RUN_CONTEXT"] = "none"
os.environ["FAKE_ORCA_ERROR"] = "error: run_required"
result = module.run_check(sys.argv[2], baseline, [call],
                          docs={"state": "ok", "notices": [], "reasons": []})
got = (result["state"], result["exit_code"], result["smoke"]["task-list"]["verdict"])
passed = got == ("R2", 0, "unmeasured")
failed |= not passed
print(("PASS" if passed else "FAIL") + ": unbound runId is null" +
      " (state=%s exit=%s verdict=%s)" % got, flush=True)
for run_context in ("bound", "unreadable", "missing", "invalid", "failed", "non_object", "legacy"):
    os.environ["FAKE_ORCA_RUN_CONTEXT"] = run_context
    os.environ["FAKE_ORCA_ERROR"] = "error: run_required"
    result = module.run_check(sys.argv[2], baseline, [call],
                              docs={"state": "ok", "notices": [], "reasons": []})
    got = (result["state"], result["exit_code"], result["smoke"]["task-list"]["verdict"])
    passed = got == ("R3", 1, "broken")
    failed |= not passed
    print(("PASS" if passed else "FAIL") + ": run_required with Run context " + run_context +
          " (state=%s exit=%s verdict=%s)" % got, flush=True)
os.environ["FAKE_ORCA_RUN_CONTEXT"] = "none"
cases = (
    ("error: internal_error: unexpected failure in run_required resolver", "R3", 1, "broken"),
    ("error: internal_error: resolver failed: error: run_required", "R3", 1, "broken"),
    ("error: run_required_extra: resolver failed", "R3", 1, "broken"),
    ("error: run_required", "R2", 0, "unmeasured"),
    ("error: run_required: a bound Run is required", "R2", 0, "unmeasured"),
)
for error, state, code, verdict in cases:
    os.environ["FAKE_ORCA_ERROR"] = error
    result = module.run_check(sys.argv[2], baseline, [call],
                              docs={"state": "ok", "notices": [], "reasons": []})
    got = (result["state"], result["exit_code"], result["smoke"]["task-list"]["verdict"])
    passed = got == (state, code, verdict)
    failed |= not passed
    print(("PASS" if passed else "FAIL") + ": emitted error-code row: " + error +
          " (state=%s exit=%s verdict=%s)" % got, flush=True)
os.environ.pop("ORCA_TERMINAL_HANDLE", None)
for code in ("selector_not_found", "no_active_terminal"):
    os.environ["FAKE_ORCA_ERROR"] = "error: internal_error: resolver saw " + code
    result = module.run_check(sys.argv[2], baseline, [call],
                              docs={"state": "ok", "notices": [], "reasons": []})
    got = (result["state"], result["exit_code"], result["smoke"]["task-list"]["verdict"])
    passed = got == ("R3", 1, "broken")
    failed |= not passed
    print(("PASS" if passed else "FAIL") + ": composite selector " + code +
          " (state=%s exit=%s verdict=%s)" % got, flush=True)
os.environ["FAKE_ORCA_ERROR_STREAM"] = "stdout"
json_cases = (
    ({"code": "run_required"}, "error: run_required: a bound Run is required", "R2", 0, "unmeasured"),
    ({"code": "selector_not_found"}, "error: selector_not_found: no terminal", "R2", 0, "unmeasured"),
    ({"code": "internal_error", "message": "resolver saw run_required"}, "error: run_required", "R3", 1, "broken"),
    ({"message": "a bound Run is required"}, "error: run_required", "R2", 0, "unmeasured"),
)
for error, trailer, state, code, verdict in json_cases:
    os.environ["FAKE_ORCA_ERROR"] = json.dumps({"ok": False, "error": error}) + "\n" + trailer
    result = module.run_check(sys.argv[2], baseline, [call],
                              docs={"state": "ok", "notices": [], "reasons": []})
    got = (result["state"], result["exit_code"], result["smoke"]["task-list"]["verdict"])
    passed = got == (state, code, verdict)
    failed |= not passed
    print(("PASS" if passed else "FAIL") + ": JSON-first emitted code " + str(error.get("code")) +
          " (state=%s exit=%s verdict=%s)" % got, flush=True)
sys.exit(1 if failed else 0)
PYCODE
if ! python3 "$RUN_CODE_ROWS" "$CHECK" "$FAKE_ORCA" "$BASELINE"; then
  F=1
fi

# Each caller-context error is measured with and without a terminal handle.
for error in selector_not_found no_active_terminal run_required; do
  got=$(run_check "$SCRIPTS_DIR" "error: $error")
  [ "$got" = "broken=0 verdict=unmeasured" ] \
    && ok "$error without a terminal is unmeasured ($got)" \
    || fail "$error without a terminal must be unmeasured (got: $got)"
  got=$(run_check "$SCRIPTS_DIR" "error: $error" term_fake)
  expected="broken=1 verdict=broken"
  [ "$error" != run_required ] || expected="broken=0 verdict=unmeasured"
  [ "$got" = "$expected" ] \
    && ok "$error with a terminal gives $expected" \
    || fail "$error with a terminal must give $expected (got: $got)"
done

# --- 2. another failure is still broken ---
got=$(run_check "$SCRIPTS_DIR" "error: boom")
[ "$got" = "broken=1 verdict=broken" ] \
  && ok "an unrelated failure is still broken ($got)" \
  || fail "an unrelated failure must stay broken (got: $got)"

# A blanket caller-context match must fail the unrelated-error row.
mkdir -p "$BROAD_MUTANT_DIR"
cp "$CALL_LIST" "$BROAD_MUTANT_DIR/orca-call-list"
sed 's/(selector_not_found|no_active_terminal)/(selector_not_found|no_active_terminal|boom)/' "$CHECK" >"$BROAD_MUTANT_CHECK"
chmod +x "$BROAD_MUTANT_CHECK"
got=$(run_check "$BROAD_MUTANT_DIR" "error: boom")
[ "$got" = "broken=0 verdict=unmeasured" ] \
  && ok "unrelated-error row catches an overbroad caller-context mutant" \
  || fail "overbroad caller-context mutant was not caught (got: $got)"

# --- classification mutant: the caller-context pattern never matches, the row must fail ---
mkdir -p "$MUTANT_DIR"
cp "$CALL_LIST" "$MUTANT_DIR/orca-call-list"
sed 's/(selector_not_found|no_active_terminal)/(NEVER_MATCHES_9f3a)/' "$CHECK" >"$MUTANT_CHECK"
chmod +x "$MUTANT_CHECK"
if cmp -s "$CHECK" "$MUTANT_CHECK"; then
  fail "classification mutant did not change the script"
else
  got=$(run_check "$MUTANT_DIR" "error: selector_not_found")
  [ "$got" = "broken=1 verdict=broken" ] \
    && ok "classification mutant is caught (mutant gives: $got)" \
    || fail "classification mutant was not caught (got: $got)"
fi

for error in selector_not_found no_active_terminal run_required; do
  sed "s/$error/NEVER_MATCHES_9f3a/g" "$CHECK" >"$MUTANT_CHECK"
  got=$(run_check "$MUTANT_DIR" "error: $error")
  [ "$got" = "broken=1 verdict=broken" ] \
    && ok "$error removal mutant is caught ($got)" \
    || fail "$error removal mutant was not caught (got: $got)"
done

# A terminal handle alone cannot supply a missing Run binding.
sed 's/if RUN_CONTEXT_ERROR_RE.fullmatch(error_code or "") and _caller_has_no_run(orca_bin):/if False:/' "$CHECK" >"$MUTANT_CHECK"
got=$(run_check "$MUTANT_DIR" "error: run_required" term_fake)
[ "$got" = "broken=1 verdict=broken" ] \
  && ok "missing-Run row catches removal of Run-context classification inside a terminal" \
  || fail "Run-context mutant was not caught (got: $got)"

# --- terminal-context mutant: the handle check is dropped, the terminal row must fail ---
mkdir -p "$TERMINAL_MUTANT_DIR"
cp "$CALL_LIST" "$TERMINAL_MUTANT_DIR/orca-call-list"
sed 's/ and not os.environ.get("ORCA_TERMINAL_HANDLE")//' "$CHECK" >"$TERMINAL_MUTANT_CHECK"
chmod +x "$TERMINAL_MUTANT_CHECK"
if cmp -s "$CHECK" "$TERMINAL_MUTANT_CHECK"; then
  fail "terminal-context mutant did not change the script"
else
  got=$(run_check "$TERMINAL_MUTANT_DIR" "error: selector_not_found" term_fake)
  [ "$got" = "broken=0 verdict=unmeasured" ] \
    && ok "terminal-context mutant is caught (mutant gives: $got)" \
    || fail "terminal-context mutant did not produce the expected regression (got: $got)"
fi

# --- 3. guard: the verdict reads only the job's scratch HOME, never the real ~/.mogui ---
# JOB stands for the job's scratch HOME; REAL stands for the real ~/.mogui that every process on the machine shares.
JOB="$TMP/job-home"
REAL="$TMP/real-home"
REAL_STATE="$REAL/.mogui/orca-release-state.json"
mkdir -p "$JOB/.mogui" "$JOB/state" "$REAL/.mogui"

# mutant_guard <name> <sed-expression>: a copy of the guard with one change; the copy must differ.
mutant_guard() {
  GUARD_MUTANT="$TMP/guard-$1.sh"
  sed "$2" "$GUARD" >"$GUARD_MUTANT"
  if cmp -s "$GUARD" "$GUARD_MUTANT"; then
    fail "guard mutant $1 did not change the script"
    return 1
  fi
}

# verdict <guard-script> <label>: runs the check on the job home the way the workflow does; prints rc and output
verdict() {
  local out rc
  out=$(HOME="$REAL" bash "$1" check "$JOB" "$2" 2>&1) && rc=0 || rc=$?
  printf 'rc=%s %s' "$rc" "$out"
}

# (clean) nothing written: the verdict passes
got=$(verdict "$GUARD" "clean")
case "$got" in "rc=0 "*) ok "guard passes when no test wrote under the scratch HOME" ;; *) fail "clean run must pass (got: $got)" ;; esac

# (a) a write to the stand-in for the real state file during the job leaves the verdict passing
printf '{"state":"R2"}\n' >"$REAL_STATE"
got=$(verdict "$GUARD" "writes the stand-in for the real state")
case "$got" in
  "rc=0 "*) ok "(a) a write to the real-path stand-in does not change the verdict" ;;
  *) fail "(a) the verdict must depend only on the scratch HOME (got: $got)" ;;
esac
# mutant: a guard that reads $HOME/.mogui (the real one) instead of the scratch home
if mutant_guard real-home 's#path="\$scratch_home/.mogui/\$name"#path="$HOME/.mogui/$name"#'; then
  got=$(verdict "$GUARD_MUTANT" "writes the stand-in for the real state")
  case "$got" in
    "rc=1 "*) ok "(a) mutant caught: reading the real home fails the verdict on a write the job did not make" ;;
    *) fail "(a) mutant was not caught (got: $got)" ;;
  esac
fi
rm -f "$REAL_STATE"

# (b), (c) a test that ignores MOGUI_STATE_DIR writes under HOME/.mogui: the verdict fails and names file and test
cat >"$IGNORING_TEST" <<'EOF'
#!/bin/bash
# Stands in for a test that ignores MOGUI_STATE_DIR and writes the default location.
mkdir -p "$HOME/.mogui"
printf 'x\n' >"$HOME/.mogui/$1"
EOF
unmeasured_label="unmeasured: ran with the rest of the sweep"
job_file_path() { printf '%s/.mogui/%s\n' "$JOB" "$1"; }
for name in orca-release-state.json orca-version.txt; do
  job_file="$(job_file_path "$name")"
  row=$([ "$name" = orca-release-state.json ] && echo b || echo c)
  HOME="$JOB" bash "$IGNORING_TEST" "$name"
  got=$(verdict "$GUARD" "$TEST_LABEL")
  case "$got" in
    "rc=1 "*"$name"*"$TEST_LABEL"*) ok "($row) a test writing $name under HOME fails the verdict, naming the file and the test" ;;
    *) fail "($row) the verdict must fail naming $name and the test (got: $got)" ;;
  esac
  [ ! -e "$job_file" ] && ok "($row) the hit is cleared so the next test is attributed on its own" \
    || fail "($row) the hit was not cleared"
  # unattributed run: the label says so instead of guessing
  HOME="$JOB" bash "$IGNORING_TEST" "$name"
  got=$(verdict "$GUARD" "$unmeasured_label")
  case "$got" in
    *"written by: unmeasured"*) ok "($row) an unattributed hit says the attribution is unmeasured" ;;
    *) fail "($row) the label must carry the unmeasured wording (got: $got)" ;;
  esac
  rm -f "$job_file"
done

# mutants: (b) the verdict never fails; (c) the version file is no longer watched
if mutant_guard never-fails 's/^        rc=1$/        rc=0/'; then
  HOME="$JOB" bash "$IGNORING_TEST" orca-release-state.json
  got=$(verdict "$GUARD_MUTANT" "$TEST_LABEL")
  case "$got" in
    "rc=0 "*) ok "(b) mutant caught: a guard that never fails lets the write through, so the row above fails against it" ;;
    *) fail "(b) mutant was not caught (got: $got)" ;;
  esac
  rm -f "$JOB/.mogui/orca-release-state.json"
fi
if mutant_guard no-version 's/WATCHED_FILES=(orca-release-state.json orca-version.txt)/WATCHED_FILES=(orca-release-state.json)/'; then
  HOME="$JOB" bash "$IGNORING_TEST" orca-version.txt
  got=$(verdict "$GUARD_MUTANT" "$TEST_LABEL")
  case "$got" in
    "rc=0 "*) ok "(c) mutant caught: a guard that skips orca-version.txt lets the write through, so the row above fails against it" ;;
    *) fail "(c) mutant was not caught (got: $got)" ;;
  esac
  rm -f "$JOB/.mogui/orca-version.txt"
fi

# Removal and attribution each have an independent regression row.
if mutant_guard no-cleanup 's/rm -f "$path"/:/'; then
  for name in orca-release-state.json orca-version.txt; do
    job_file="$(job_file_path "$name")"
    HOME="$JOB" bash "$IGNORING_TEST" "$name"
    got=$(verdict "$GUARD_MUTANT" "$TEST_LABEL")
    [ -e "$job_file" ] \
      && ok "cleanup mutant caught for $name" \
      || fail "cleanup mutant was not caught for $name (got: $got)"
    rm -f "$job_file"
  done
fi
if mutant_guard no-label 's/(written by: $label)/(attribution unavailable)/'; then
  HOME="$JOB" bash "$IGNORING_TEST" orca-release-state.json
  got=$(verdict "$GUARD_MUTANT" "$unmeasured_label")
  case "$got" in
    "rc=1 "*"attribution unavailable"*) ok "unmeasured-attribution mutant is caught" ;;
    *) fail "unmeasured-attribution mutant was not caught (got: $got)" ;;
  esac
fi
if mutant_guard dirty-clean-run 's/^    rc=0$/    rc=1/'; then
  got=$(verdict "$GUARD_MUTANT" "clean")
  case "$got" in
    "rc=1 "*) ok "clean-run row catches an unconditional failure mutant" ;;
    *) fail "unconditional failure mutant was not caught (got: $got)" ;;
  esac
fi

exit "$F"
