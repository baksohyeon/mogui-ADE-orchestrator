#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
ORCA_BIN=$WORK/orca
RAW_DIR=$WORK/raw
CALLS=$WORK/calls
GOOD_OUT=$WORK/good.out
BAD_OUT=$WORK/bad.out
DRAIN=$ROOT/scripts/inbox-drain
trap 'rm -rf "${WORK:?}"' EXIT

cat >"$ORCA_BIN" <<'ORCA'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${ORCA_CALLS:?}"
case "${ORCA_MODE:?}" in
  json)
    printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_1","type":"question","from":"term_1","subject":"First question"},{"id":"msg_2","type":"worker_done","from":"term_2","subject":"Worker finished"}]}}'
    ;;
  nonjson)
    printf '%s\n' 'not JSON response from stub'
    ;;
  fail)
    printf '%s\n' 'stub orca failure' >&2
    exit 3
    ;;
  *)
    printf 'unexpected mode: %s\n' "$ORCA_MODE" >&2
    exit 1
    ;;
esac
ORCA
chmod +x "$ORCA_BIN"

PATH="$WORK:$PATH" ORCA_CALLS="$CALLS" ORCA_MODE=json "$DRAIN" \
  --run run_test --dir "$RAW_DIR" >"$GOOD_OUT"
grep -Fqx 'inbox: msg_1 question term_1 First question' "$GOOD_OUT"
grep -Fqx 'inbox: msg_2 worker_done term_2 Worker finished' "$GOOD_OUT"
GOOD_RAW=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$GOOD_OUT")
test -n "$GOOD_RAW"
test -s "$GOOD_RAW"
grep -Fqx 'orchestration check --run run_test --json' "$CALLS"
! grep -Fq -- '--peek' "$CALLS"
! grep -Fq 'ack' "$CALLS"

PATH="$WORK:$PATH" ORCA_CALLS="$CALLS" ORCA_MODE=nonjson "$DRAIN" \
  --run run_test --dir "$RAW_DIR" >"$BAD_OUT"
grep -Fq 'not JSON response from stub' "$BAD_OUT"
BAD_RAW=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$BAD_OUT")
test -n "$BAD_RAW"
test -s "$BAD_RAW"
FAIL_ERR=$WORK/fail.err
FAIL_RC=0
PATH="$WORK:$PATH" ORCA_CALLS="$CALLS" ORCA_MODE=fail "$DRAIN" \
  --run run_test --dir "$RAW_DIR" >/dev/null 2>"$FAIL_ERR" || FAIL_RC=$?
test "$FAIL_RC" -eq 3
grep -Fq 'stub orca failure' "$FAIL_ERR"
test "$(wc -l <"$CALLS" | tr -d ' ')" -eq 3

# #289: a worker_done message with a dispatch id records the round through the
# dispatch beside inbox-drain (a stub here), once; nothing else does; a failing
# call prints a line and leaves the exit code alone.
DONE_ORCA=$WORK/done-bin/orca
mkdir -p "$WORK/done-bin"
cat >"$DONE_ORCA" <<'ORCA'
#!/usr/bin/env bash
printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m1","type":"question","from":"t","subject":"q","payload":{"dispatchId":"ctx_question"}},{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}},{"id":"m3","type":"worker_done","from":"t","subject":"no id"}]}}'
ORCA
chmod +x "$DONE_ORCA"

# $1: a copy of inbox-drain to test; $2: exit status the stub dispatch returns.
run_done_case() {
  local drain_copy=$1 stub_rc=$2 dispatch_calls=$WORK/dispatch-calls err=$WORK/done.err rc=0
  rm -f "$dispatch_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit %s\n' "$dispatch_calls" "$stub_rc" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  PATH="$WORK/done-bin:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  [ "$(cat "$dispatch_calls" 2>/dev/null)" = '--ledger-event worker_done --dispatch-id ctx_done' ] || return 1
  if [ "$stub_rc" -ne 0 ]; then
    grep -Fq 'inbox-drain: worker_done ledger event for ctx_done failed: exit 7' "$err" || return 1
  fi
}
make_drain_copy() { # $1: directory name, $2: optional sed expression
  mkdir -p "$WORK/$1"
  sed "${2:-}" "$DRAIN" >"$WORK/$1/inbox-drain"
  chmod +x "$WORK/$1/inbox-drain"
  # A mutant must differ from the original and still be valid Python, so it
  # fails on its own assertion and not on a bad sed match or a syntax error.
  # This runs inside a command substitution, so a bad mutant leaves a marker
  # file that the end of the script checks.
  if [ -n "${2:-}" ]; then
    if cmp -s "$DRAIN" "$WORK/$1/inbox-drain"; then
      echo "FAIL: mutant $1 changed nothing" >&2
      : >"$WORK/invalid-mutant"
    elif ! python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$WORK/$1/inbox-drain"; then
      echo "FAIL: mutant $1 is not valid Python" >&2
      : >"$WORK/invalid-mutant"
    fi
  fi
  printf '%s\n' "$WORK/$1/inbox-drain"
}
# A mutant must make its case fail. A bare "! cmd" never trips set -e, so a
# surviving mutant would pass unnoticed; this stops the script instead.
must_fail() {
  if "$@"; then
    echo "FAIL: mutant survived: $*" >&2
    exit 1
  fi
}
run_done_case "$(make_drain_copy real)" 0
run_done_case "$(make_drain_copy real)" 7
must_fail run_done_case "$(make_drain_copy no-type-check 's/message.get("type") != "worker_done" or //')" 0
must_fail run_done_case "$(make_drain_copy no-call '/_record_worker_done(message)$/d')" 0
must_fail run_done_case "$(make_drain_copy exit-changes 's/failure = f"exit {returncode}" if returncode else ""/raise SystemExit(returncode)/')" 7

# A failed envelope (ok not true, or a nonzero orca exit) must record nothing,
# say so on stderr and exit non-zero, even when it carries a worker_done.
FAILED_ORCA=$WORK/failed-bin/orca
mkdir -p "$WORK/failed-bin"
cat >"$FAILED_ORCA" <<'ORCA'
#!/usr/bin/env bash
case "${ORCA_FAILED_MODE:?}" in
  ok-false) printf '%s\n' '{"ok":false,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}' ;;
  exit-nonzero) printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}'; exit 5 ;;
esac
ORCA
chmod +x "$FAILED_ORCA"
run_failed_envelope_case() { # $1: a copy of inbox-drain, $2: ok-false|exit-nonzero
  local drain_copy=$1 mode=$2 dispatch_calls=$WORK/failed-dispatch-calls err=$WORK/failed.err rc=0
  rm -f "$dispatch_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit 0\n' "$dispatch_calls" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  ORCA_FAILED_MODE=$mode PATH="$WORK/failed-bin:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" || rc=$?
  [ "$rc" -ne 0 ] || return 1
  [ ! -s "$dispatch_calls" ] || return 1
  grep -Fq 'inbox-drain: orca response rejected' "$err" || return 1
}
run_failed_envelope_case "$(make_drain_copy failed-ok-false)" ok-false
run_failed_envelope_case "$(make_drain_copy failed-exit)" exit-nonzero

# A dispatch call that outlives the timeout is stopped with its whole process
# group, one line says so, and the drain's exit code stays 0. The stub starts a
# child that would outlive a parent-only kill; the test asserts the child is gone.
run_timeout_case() { # $1: a copy of inbox-drain
  local drain_copy=$1 err=$WORK/timeout.err rc=0 child_pid_file=$WORK/timeout-child.pid child_pid="" waited=0
  rm -f "$child_pid_file"
  printf '#!/usr/bin/env bash\nsleep 30 &\necho $! >%q\nwait\n' "$child_pid_file" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  INBOX_DRAIN_DISPATCH_TIMEOUT=1 PATH="$WORK/done-bin:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" || rc=$?
  child_pid=$(cat "$child_pid_file" 2>/dev/null || true)
  [ "$rc" -eq 0 ] || return 1
  grep -Fq 'inbox-drain: worker_done ledger event for ctx_done failed: timed out after 1 s' "$err" || { [ -z "$child_pid" ] || kill "$child_pid" 2>/dev/null; return 1; }
  [ -n "$child_pid" ] || return 1
  while kill -0 "$child_pid" 2>/dev/null && [ "$waited" -lt 20 ]; do sleep 0.1; waited=$((waited + 1)); done
  if kill -0 "$child_pid" 2>/dev/null; then
    kill "$child_pid" 2>/dev/null
    return 1
  fi
}
run_timeout_case "$(make_drain_copy timeout-real)"
must_fail run_timeout_case "$(make_drain_copy timeout-none 's/process.wait(timeout=DISPATCH_TIMEOUT_SECONDS)/process.wait()/')"
must_fail run_timeout_case "$(make_drain_copy timeout-parent-only 's/os.killpg(process.pid, signal.SIGKILL)/process.kill()/')"

# A bad timeout setting falls back to the default with one stderr line and the raw
# response is still saved (raw-save-first).
run_bad_timeout_case() { # $1: a copy of inbox-drain, $2: the bad value
  local drain_copy=$1 value=$2 err=$WORK/badenv.err out=$WORK/badenv.out rc=0
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  INBOX_DRAIN_DISPATCH_TIMEOUT=$value PATH="$WORK/done-bin:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >"$out" 2>"$err" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  grep -Fq 'INBOX_DRAIN_DISPATCH_TIMEOUT=' "$err" || return 1
  [ "$(grep -c . "$err")" -eq 1 ] || return 1
  local raw
  raw=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$out")
  [ -n "$raw" ] && [ -s "$raw" ]
}
for bad_value in abc 0 -5 nan inf; do
  run_bad_timeout_case "$(make_drain_copy "bad-timeout-$bad_value")" "$bad_value"
done
must_fail run_bad_timeout_case "$(make_drain_copy bad-timeout-raw 's/^DISPATCH_TIMEOUT_SECONDS = _dispatch_timeout()$/DISPATCH_TIMEOUT_SECONDS = float(os.environ.get("INBOX_DRAIN_DISPATCH_TIMEOUT", "120"))/')" abc

[ ! -e "$WORK/invalid-mutant" ] || { echo "FAIL: a mutant copy was unchanged or not valid Python" >&2; exit 1; }
echo "test-inbox-drain: OK"
