#!/bin/bash
# Caller-context classification and scratch-home verdicts.
# Each behavior is checked against a removal mutant.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CHECK="$ROOT/scripts/orca-release-check"
CALL_LIST="$ROOT/scripts/orca-call-list"
GUARD="$ROOT/scripts/lib/seat-state-guard.sh"
TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$TMP/home"
export MOGUI_STATE_DIR="$TMP/state"
export STATE_DIR="$MOGUI_STATE_DIR"
export ORCA_RELEASE_STATE="$STATE_DIR/orca-release-state.json"
export ORCA_RELEASE_REPORT="$STATE_DIR/orca-release-report.md"
mkdir -p "$HOME" "$STATE_DIR"
F=0
ok() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; F=1; }

# --- fixtures: a fake orca, a one-command baseline whose digest is stale, an empty call root ---
mkdir -p "$TMP/bin" "$TMP/root" "$TMP/state"
cat >"$TMP/bin/orca" <<'EOF'
#!/bin/bash
case "$*" in
  "status --json") echo '{"result":{"runtime":{"appVersion":"1.5.0"}}}' ;;
  "agent-context --json")
    echo '{"schemaVersion":1,"commandCount":1,"commands":[{"command":"task-list","flags":[],"usage":"orca task-list"}]}' ;;
  "task-list --help") echo "Usage: orca task-list" ;;
  "task-list --json")
    echo "${FAKE_ORCA_ERROR:-error: selector_not_found}" >&2
    exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/orca"
cat >"$TMP/baseline.json" <<'EOF'
{"appVersion":"1.4.0","minimumAppVersion":"1.0.0","schemaVersion":1,"verifiedAt":"2026-12-08T00:00:00Z",
 "watchedCommands":["task-list"],"commandDigests":{"task-list":"stale"}}
EOF

# run_check <check-script-dir> <fake-orca-error> [terminal-handle]: prints the verdict fields on one line.
# The handle defaults to unset (a caller with no Orca terminal context); these rows may themselves run inside one.
run_check() {
  local dir="$1" error="$2" handle="${3:-}" state="$TMP/out-state.json" report="$TMP/out-report.md"
  rm -f "$state" "$report"
  env -u ORCA_TERMINAL_HANDLE ${handle:+ORCA_TERMINAL_HANDLE="$handle"} \
    FAKE_ORCA_ERROR="$error" ORCA_BIN="$TMP/bin/orca" ORCA_RELEASE_SKIP_DOCS=1 \
    "$dir/orca-release-check" --check --state "$state" --report "$report" \
    --baseline "$TMP/baseline.json" --root "$TMP/root" >"$TMP/out-summary.txt" 2>&1
  printf 'broken=%s verdict=%s\n' \
    "$(sed -n 's/^Orca release: .*[, ]\([0-9][0-9]*\) broken).*/\1/p' "$TMP/out-summary.txt")" \
    "$(grep -o '`task-list`: \*\*[a-z]*\*\*' "$report" | head -1 | sed 's/.*\*\*\(.*\)\*\*/\1/')"
}

# Readable docs and an unchanged watched digest expose a hidden R2 pass.
cat >"$TMP/run-code-rows.py" <<'PYCODE'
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
sys.exit(1 if failed else 0)
PYCODE
if ! python3 "$TMP/run-code-rows.py" "$CHECK" "$TMP/bin/orca" "$TMP/baseline.json"; then
  F=1
fi

# Each caller-context error is measured with and without a terminal handle.
for error in selector_not_found no_active_terminal run_required; do
  got=$(run_check "$ROOT/scripts" "error: $error")
  [ "$got" = "broken=0 verdict=unmeasured" ] \
    && ok "$error without a terminal is unmeasured ($got)" \
    || fail "$error without a terminal must be unmeasured (got: $got)"
  got=$(run_check "$ROOT/scripts" "error: $error" term_fake)
  expected="broken=1 verdict=broken"
  [ "$error" != run_required ] || expected="broken=0 verdict=unmeasured"
  [ "$got" = "$expected" ] \
    && ok "$error with a terminal gives $expected" \
    || fail "$error with a terminal must give $expected (got: $got)"
done

# --- 2. another failure is still broken ---
got=$(run_check "$ROOT/scripts" "error: boom")
[ "$got" = "broken=1 verdict=broken" ] \
  && ok "an unrelated failure is still broken ($got)" \
  || fail "an unrelated failure must stay broken (got: $got)"

# A blanket caller-context match must fail the unrelated-error row.
mkdir -p "$TMP/broad-mutant"
cp "$CALL_LIST" "$TMP/broad-mutant/orca-call-list"
sed 's/(selector_not_found|no_active_terminal)/(selector_not_found|no_active_terminal|boom)/' "$CHECK" >"$TMP/broad-mutant/orca-release-check"
chmod +x "$TMP/broad-mutant/orca-release-check"
got=$(run_check "$TMP/broad-mutant" "error: boom")
[ "$got" = "broken=0 verdict=unmeasured" ] \
  && ok "unrelated-error row catches an overbroad caller-context mutant" \
  || fail "overbroad caller-context mutant was not caught (got: $got)"

# --- classification mutant: the caller-context pattern never matches, the row must fail ---
mkdir -p "$TMP/mutant"
cp "$CALL_LIST" "$TMP/mutant/orca-call-list"
sed 's/(selector_not_found|no_active_terminal)/(NEVER_MATCHES_9f3a)/' "$CHECK" >"$TMP/mutant/orca-release-check"
chmod +x "$TMP/mutant/orca-release-check"
if cmp -s "$CHECK" "$TMP/mutant/orca-release-check"; then
  fail "classification mutant did not change the script"
else
  got=$(run_check "$TMP/mutant" "error: selector_not_found")
  [ "$got" = "broken=1 verdict=broken" ] \
    && ok "classification mutant is caught (mutant gives: $got)" \
    || fail "classification mutant was not caught (got: $got)"
fi

for error in selector_not_found no_active_terminal run_required; do
  sed "s/$error/NEVER_MATCHES_9f3a/g" "$CHECK" >"$TMP/mutant/orca-release-check"
  got=$(run_check "$TMP/mutant" "error: $error")
  [ "$got" = "broken=1 verdict=broken" ] \
    && ok "$error removal mutant is caught ($got)" \
    || fail "$error removal mutant was not caught (got: $got)"
done

# A terminal handle alone cannot supply a missing Run binding.
sed 's/if RUN_CONTEXT_ERROR_RE.search(error_detail):/if False:/' "$CHECK" >"$TMP/mutant/orca-release-check"
got=$(run_check "$TMP/mutant" "error: run_required" term_fake)
[ "$got" = "broken=1 verdict=broken" ] \
  && ok "missing-Run row catches removal of Run-context classification inside a terminal" \
  || fail "Run-context mutant was not caught (got: $got)"

# --- terminal-context mutant: the handle check is dropped, the terminal row must fail ---
mkdir -p "$TMP/mutant2"
cp "$CALL_LIST" "$TMP/mutant2/orca-call-list"
sed 's/ and not os.environ.get("ORCA_TERMINAL_HANDLE")//' "$CHECK" >"$TMP/mutant2/orca-release-check"
chmod +x "$TMP/mutant2/orca-release-check"
if cmp -s "$CHECK" "$TMP/mutant2/orca-release-check"; then
  fail "terminal-context mutant did not change the script"
else
  got=$(run_check "$TMP/mutant2" "error: selector_not_found" term_fake)
  [ "$got" = "broken=0 verdict=unmeasured" ] \
    && ok "terminal-context mutant is caught (mutant gives: $got)" \
    || fail "terminal-context mutant did not produce the expected regression (got: $got)"
fi

# --- 3. guard: the verdict reads only the job's scratch HOME, never the real ~/.mogui ---
# JOB stands for the job's scratch HOME; REAL stands for the real ~/.mogui that every process on the machine shares.
JOB="$TMP/job-home"
REAL="$TMP/real-home"
mkdir -p "$JOB/.mogui" "$JOB/state" "$REAL/.mogui"

# mutant_guard <name> <sed-expression>: a copy of the guard with one change; the copy must differ.
mutant_guard() {
  sed "$2" "$GUARD" >"$TMP/guard-$1.sh"
  if cmp -s "$GUARD" "$TMP/guard-$1.sh"; then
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
printf '{"state":"R2"}\n' >"$REAL/.mogui/orca-release-state.json"
got=$(verdict "$GUARD" "writes the stand-in for the real state")
case "$got" in
  "rc=0 "*) ok "(a) a write to the real-path stand-in does not change the verdict" ;;
  *) fail "(a) the verdict must depend only on the scratch HOME (got: $got)" ;;
esac
# mutant: a guard that reads $HOME/.mogui (the real one) instead of the scratch home
if mutant_guard real-home 's#path="\$scratch_home/.mogui/\$name"#path="$HOME/.mogui/$name"#'; then
  got=$(verdict "$TMP/guard-real-home.sh" "writes the stand-in for the real state")
  case "$got" in
    "rc=1 "*) ok "(a) mutant caught: reading the real home fails the verdict on a write the job did not make" ;;
    *) fail "(a) mutant was not caught (got: $got)" ;;
  esac
fi
rm -f "$REAL/.mogui/orca-release-state.json"

# (b), (c) a test that ignores MOGUI_STATE_DIR writes under HOME/.mogui: the verdict fails and names file and test
cat >"$TMP/ignoring-test.sh" <<'EOF'
#!/bin/bash
# Stands in for a test that ignores MOGUI_STATE_DIR and writes the default location.
mkdir -p "$HOME/.mogui"
printf 'x\n' >"$HOME/.mogui/$1"
EOF
unmeasured_label="unmeasured: ran with the rest of the sweep"
for name in orca-release-state.json orca-version.txt; do
  row=$([ "$name" = orca-release-state.json ] && echo b || echo c)
  HOME="$JOB" bash "$TMP/ignoring-test.sh" "$name"
  got=$(verdict "$GUARD" "scripts/test-ignores-state-dir.sh")
  case "$got" in
    "rc=1 "*"$name"*"scripts/test-ignores-state-dir.sh"*) ok "($row) a test writing $name under HOME fails the verdict, naming the file and the test" ;;
    *) fail "($row) the verdict must fail naming $name and the test (got: $got)" ;;
  esac
  [ ! -e "$JOB/.mogui/$name" ] && ok "($row) the hit is cleared so the next test is attributed on its own" \
    || fail "($row) the hit was not cleared"
  # unattributed run: the label says so instead of guessing
  HOME="$JOB" bash "$TMP/ignoring-test.sh" "$name"
  got=$(verdict "$GUARD" "$unmeasured_label")
  case "$got" in
    *"written by: unmeasured"*) ok "($row) an unattributed hit says the attribution is unmeasured" ;;
    *) fail "($row) the label must carry the unmeasured wording (got: $got)" ;;
  esac
  rm -f "$JOB/.mogui/$name"
done

# mutants: (b) the verdict never fails; (c) the version file is no longer watched
if mutant_guard never-fails 's/^        rc=1$/        rc=0/'; then
  HOME="$JOB" bash "$TMP/ignoring-test.sh" orca-release-state.json
  got=$(verdict "$TMP/guard-never-fails.sh" "scripts/test-ignores-state-dir.sh")
  case "$got" in
    "rc=0 "*) ok "(b) mutant caught: a guard that never fails lets the write through, so the row above fails against it" ;;
    *) fail "(b) mutant was not caught (got: $got)" ;;
  esac
  rm -f "$JOB/.mogui/orca-release-state.json"
fi
if mutant_guard no-version 's/WATCHED_FILES=(orca-release-state.json orca-version.txt)/WATCHED_FILES=(orca-release-state.json)/'; then
  HOME="$JOB" bash "$TMP/ignoring-test.sh" orca-version.txt
  got=$(verdict "$TMP/guard-no-version.sh" "scripts/test-ignores-state-dir.sh")
  case "$got" in
    "rc=0 "*) ok "(c) mutant caught: a guard that skips orca-version.txt lets the write through, so the row above fails against it" ;;
    *) fail "(c) mutant was not caught (got: $got)" ;;
  esac
  rm -f "$JOB/.mogui/orca-version.txt"
fi

# Removal and attribution each have an independent regression row.
if mutant_guard no-cleanup 's/rm -f "$path"/:/'; then
  for name in orca-release-state.json orca-version.txt; do
    HOME="$JOB" bash "$TMP/ignoring-test.sh" "$name"
    got=$(verdict "$TMP/guard-no-cleanup.sh" "scripts/test-ignores-state-dir.sh")
    [ -e "$JOB/.mogui/$name" ] \
      && ok "cleanup mutant caught for $name" \
      || fail "cleanup mutant was not caught for $name (got: $got)"
    rm -f "$JOB/.mogui/$name"
  done
fi
if mutant_guard no-label 's/(written by: $label)/(attribution unavailable)/'; then
  HOME="$JOB" bash "$TMP/ignoring-test.sh" orca-release-state.json
  got=$(verdict "$TMP/guard-no-label.sh" "$unmeasured_label")
  case "$got" in
    "rc=1 "*"attribution unavailable"*) ok "unmeasured-attribution mutant is caught" ;;
    *) fail "unmeasured-attribution mutant was not caught (got: $got)" ;;
  esac
fi
if mutant_guard dirty-clean-run 's/^    rc=0$/    rc=1/'; then
  got=$(verdict "$TMP/guard-dirty-clean-run.sh" "clean")
  case "$got" in
    "rc=1 "*) ok "clean-run row catches an unconditional failure mutant" ;;
    *) fail "unconditional failure mutant was not caught (got: $got)" ;;
  esac
fi

exit "$F"
