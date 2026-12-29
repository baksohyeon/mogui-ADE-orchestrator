#!/bin/bash
# scripts/lib/seat-state-guard.sh: the verdict reads only the job's scratch HOME, never the real ~/.mogui.
# Each behavior is checked against a removal mutant.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPTS_DIR="$ROOT/scripts"
GUARD="$SCRIPTS_DIR/lib/seat-state-guard.sh"
TMP=$(mktemp -d)
trap 'rm -rf "${TMP:?}"' EXIT
export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
export HOME="$TMP/home"
export MOGUI_STATE_DIR="$TMP/state"
export STATE_DIR="$MOGUI_STATE_DIR"
mkdir -p "$HOME" "$STATE_DIR"
IGNORING_TEST="$TMP/ignoring-test.sh"
TEST_LABEL="scripts/test-ignores-state-dir.sh"
F=0
ok() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; F=1; }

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
