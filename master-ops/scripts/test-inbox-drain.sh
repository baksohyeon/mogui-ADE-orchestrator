#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PS_BIN=/bin/ps
if [ ! -x "$PS_BIN" ]; then
  PS_BIN=$(command -v ps || true)
fi
if [ -z "$PS_BIN" ] || ! "$PS_BIN" -eo pid=,ppid=,pgid= >/dev/null 2>&1; then
  echo 'FAIL: process-tree assertions require access to ps -eo pid=,ppid=,pgid=' >&2
  exit 1
fi
PYTHON_BIN_DIR=$(python3 -c 'import os, sys; print(os.path.dirname(sys.executable))')
export PATH="$PYTHON_BIN_DIR:$PATH"

WORK=$(mktemp -d)
ORCA_BIN=$WORK/orca
RAW_DIR=$WORK/raw
CALLS=$WORK/calls
GOOD_OUT=$WORK/good.out
GOOD_ERR=$WORK/good.err
DRAIN=$ROOT/scripts/inbox-drain
# Each fake-orca directory is named once; every use below goes through these.
FAILED_BIN=$WORK/failed-bin
DONE_BIN=$WORK/done-bin
HANG_BIN=$WORK/hang-bin
CLEAN_DONE_BIN=$WORK/clean-done-bin
trap 'rm -rf "${WORK:?}"' EXIT
HOME=$(mktemp -d "$WORK/home.XXXXXX")
export HOME PYTHONDONTWRITEBYTECODE=1

cat >"$ORCA_BIN" <<'ORCA'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${ORCA_CALLS:?}"
case "${ORCA_MODE:?}" in
  json)
    python3 -c 'import json, pathlib, sys; p = pathlib.Path(sys.argv[1]); document = json.loads(p.read_text()); p.write_text("{\"ok\":true,\"result\":{\"messages\":[]}}\n"); print(json.dumps(document))' "${ORCA_UNREAD_FILE:?}"
    ;;
  empty)
    ;;
  nonjson)
    printf '%s\n' 'not JSON response from stub'
    ;;
  bad-schema)
    printf '%s\n' '{"ok":true,"result":{}}'
    ;;
  fail)
    printf '%s\n' 'stub orca failure' >&2
    exit 2
    ;;
  *)
    printf 'unexpected mode: %s\n' "$ORCA_MODE" >&2
    exit 1
    ;;
esac
ORCA
chmod +x "$ORCA_BIN"

printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_1","type":"question","from":"term_1","subject":"First question"},{"id":"msg_2","type":"worker_done","from":"term_2","subject":"Worker finished"}]}}' >"$WORK/unread.json"
GOOD_RC=0
PATH="$WORK:$PATH" ORCA_CALLS="$CALLS" ORCA_UNREAD_FILE="$WORK/unread.json" ORCA_MODE=json "$DRAIN" \
  --run run_test --dir "$RAW_DIR" >"$GOOD_OUT" 2>"$GOOD_ERR" || GOOD_RC=$?
# The sample batch holds a worker_done with no dispatchId: skipped with a line,
# and the drain exits 2 (the ledger-failure status).
test "$GOOD_RC" -eq 2 || { printf 'FAIL: I1 expected exit 2, got %s\n' "$GOOD_RC" >&2; exit 1; }
python3 -c 'import json, sys; assert json.load(open(sys.argv[1]))["result"]["messages"] == []' "$WORK/unread.json"
grep -Fqx 'inbox: msg_1 question term_1 First question' "$GOOD_OUT"
grep -Fqx 'inbox: msg_2 worker_done term_2 Worker finished' "$GOOD_OUT"
grep -Fqx 'inbox-drain: worker_done msg_2 (from term_2) has no dispatchId; ledger event skipped' "$GOOD_ERR"
GOOD_RAW=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$GOOD_OUT")
test -n "$GOOD_RAW"
test -s "$GOOD_RAW"
grep -Fqx 'orchestration check --run run_test --json' "$CALLS"
if grep -Fq -- '--peek' "$CALLS"; then exit 1; fi
if grep -Fq 'ack' "$CALLS"; then exit 1; fi
printf '%s\n' 'PASS: I1 consuming check handles mail once, reports the missing dispatch id and exits 2'

FAIL_ERR=$WORK/fail.err
FAIL_RC=0
PATH="$WORK:$PATH" ORCA_CALLS="$CALLS" ORCA_MODE=fail "$DRAIN" \
  --run run_test --dir "$RAW_DIR" >/dev/null 2>"$FAIL_ERR" || FAIL_RC=$?
test "$FAIL_RC" -eq 3
grep -Fq 'stub orca failure' "$FAIL_ERR"
test "$(wc -l <"$CALLS" | tr -d ' ')" -eq 2

make_drain_copy() { # $1: directory name, $2: optional sed expression
  mkdir -p "$WORK/$1"
  sed "${2:-}" "$DRAIN" >"$WORK/$1/inbox-drain"
  chmod +x "$WORK/$1/inbox-drain"
  # A mutant must differ from the original and still be valid Python, so it
  # fails on its own assertion and not on a bad sed match or a syntax error.
  # This runs inside a command substitution, so a bad mutant leaves a marker
  # file that must_fail and the end of the script check.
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
  if [ -e "$WORK/invalid-mutant" ]; then
    echo "FAIL: invalid mutant before must_fail: $*" >&2
    exit 1
  fi
  if "$@"; then
    echo "FAIL: mutant survived: $*" >&2
    exit 1
  fi
  printf 'mutant killed: %s (%s)\n' "$(basename "$(dirname "$2")")" "$1"
}

# Fix 1: an empty or unparsable response saves the raw bytes, names the cause,
# and exits non-zero even when Orca exited 0.
run_bad_response_case() { # $1: a copy of inbox-drain, $2: empty|nonjson|bad-schema
  local drain_copy=$1 mode=$2 out=$WORK/bad-$2.out err=$WORK/bad-$2.err rc=0 raw=""
  PATH="$WORK:$PATH" ORCA_CALLS="$CALLS" ORCA_MODE="$mode" "$drain_copy" \
    --run run_test --dir "$RAW_DIR" >"$out" 2>"$err" || rc=$?
  [ "$rc" -eq 1 ] || return 1
  raw=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$out")
  [ -n "$raw" ] && [ -e "$raw" ] || return 1
  case "$mode" in
    empty)
      [ ! -s "$raw" ] || return 1
      grep -Fq 'parse error: empty response' "$out" || return 1
      grep -Fq 'inbox-drain: empty response from orca (exit 0)' "$err" || return 1
      ;;
    nonjson)
      [ -s "$raw" ] || return 1
      grep -Fq 'not JSON response from stub' "$out" || return 1
      grep -Fq 'inbox-drain: unparsable response from orca (exit 0):' "$err" || return 1
      ;;
    bad-schema)
      [ -s "$raw" ] || return 1
      grep -Fq 'parse error: response result has no messages list' "$out" || return 1
      grep -Fq 'inbox-drain: unparsable response from orca (exit 0): response result has no messages list' "$err" || return 1
      ;;
  esac
}
run_bad_response_case "$(make_drain_copy bad-empty)" empty
run_bad_response_case "$(make_drain_copy bad-nonjson)" nonjson
run_bad_response_case "$(make_drain_copy bad-schema)" bad-schema
must_fail run_bad_response_case "$(make_drain_copy mutant-empty-zero 's/if not raw.strip():/if not raw.strip():\n        return 0\n    if False:/')" empty
must_fail run_bad_response_case "$(make_drain_copy mutant-nonjson-zero 's/except (UnicodeDecodeError, json.JSONDecodeError, ValueError) as error:/except (UnicodeDecodeError, json.JSONDecodeError, ValueError) as error:\n        return process.returncode/')" nonjson
must_fail run_bad_response_case "$(make_drain_copy mutant-schema-zero 's/except ValueError as error:/except ValueError as error:\n        return process.returncode/')" bad-schema

# Fix 2 (template #496): a failed envelope (ok not true, or a nonzero orca exit)
# must record nothing, say so on stderr, and exit non-zero even when it carries
# a worker_done.
FAILED_ORCA=$FAILED_BIN/orca
mkdir -p "$FAILED_BIN"
cat >"$FAILED_ORCA" <<'ORCA'
#!/usr/bin/env bash
case "${ORCA_FAILED_MODE:?}" in
  ok-false) printf '%s\n' '{"ok":false,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}' ;;
  ok-false-error) printf '%s\n' '{"ok":false,"error":{"code":"consumer_fenced","message":"fenced"}}' ;;
  exit-nonzero) printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}'; exit 5 ;;
  exit-2) printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}'; exit 2 ;;
  exit-124) printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}'; exit 124 ;;
esac
ORCA
chmod +x "$FAILED_ORCA"
run_failed_envelope_case() { # $1: a copy of inbox-drain, $2: ok-false|ok-false-error|exit-nonzero|exit-2|exit-124
  local drain_copy=$1 mode=$2 dispatch_calls=$WORK/failed-dispatch-calls err=$WORK/failed.err rc=0 expected_rc=1
  case "$mode" in exit-*) expected_rc=3 ;; esac
  rm -f "$dispatch_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit 0\n' "$dispatch_calls" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  ORCA_FAILED_MODE=$mode PATH="$FAILED_BIN:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" || rc=$?
  [ "$rc" -eq "$expected_rc" ] || return 1
  [ ! -s "$dispatch_calls" ] || return 1
  grep -Fq 'inbox-drain: orca response rejected' "$err" || return 1
}
run_failed_envelope_case "$(make_drain_copy failed-ok-false)" ok-false
run_failed_envelope_case "$(make_drain_copy failed-ok-false-error)" ok-false-error
run_failed_envelope_case "$(make_drain_copy failed-exit)" exit-nonzero
run_failed_envelope_case "$(make_drain_copy failed-exit-2)" exit-2
run_failed_envelope_case "$(make_drain_copy failed-exit-124)" exit-124
must_fail run_failed_envelope_case "$(make_drain_copy mutant-orca-status-passthrough 's/return ORCA_FAILED_STATUS/return returncode/')" exit-2
must_fail run_failed_envelope_case "$(make_drain_copy mutant-orca-124-passthrough 's/return ORCA_FAILED_STATUS/return returncode/')" exit-124
must_fail run_failed_envelope_case "$(make_drain_copy mutant-accept-not-ok 's/ or document.get("ok") is not True//')" ok-false
must_fail run_failed_envelope_case "$(make_drain_copy mutant-accept-nonzero-env 's/if process.returncode != 0 or /if /')" exit-nonzero

# Fix 3 & #289: a worker_done message with a dispatch id records the round
# through the dispatch beside inbox-drain once; nothing else does; each skipped
# worker_done without a dispatch id prints one stderr line naming the message.
DONE_ORCA=$DONE_BIN/orca
mkdir -p "$DONE_BIN"
cat >"$DONE_ORCA" <<'ORCA'
#!/usr/bin/env bash
printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m1","type":"question","from":"t","subject":"q","payload":{"dispatchId":"ctx_question"}},{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}},{"id":"m3","type":"worker_done","from":"t","subject":"no id"},{"id":"m4","type":"worker_done","from":"t2","subject":"blank id","payload":{"dispatchId":""}}]}}'
ORCA
chmod +x "$DONE_ORCA"

run_done_and_skip_case() { # $1: a copy of inbox-drain
  local drain_copy=$1 dispatch_calls=$WORK/dispatch-calls out=$WORK/done.out err=$WORK/done.err rc=0
  rm -f "$dispatch_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit 0\n' "$dispatch_calls" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  PATH="$DONE_BIN:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >"$out" 2>"$err" || rc=$?
  [ "$rc" -eq 2 ] || return 1
  [ "$(cat "$dispatch_calls" 2>/dev/null)" = '--ledger-event worker_done --dispatch-id ctx_done' ] || return 1
  grep -Fqx 'inbox-drain: worker_done m3 (from t) has no dispatchId; ledger event skipped' "$err" || return 1
  grep -Fqx 'inbox-drain: worker_done m4 (from t2) has no dispatchId; ledger event skipped' "$err" || return 1
  [ "$(grep -c . "$err")" -eq 2 ] || return 1
}
run_done_and_skip_case "$(make_drain_copy real-done)"
must_fail run_done_and_skip_case "$(make_drain_copy no-type-check 's/if message.get("type") != "worker_done":/if False:/')"
must_fail run_done_and_skip_case "$(make_drain_copy no-call 's/if not _record_worker_done(message):/if False:/')"
must_fail run_done_and_skip_case "$(make_drain_copy mutant-silent-skip 's/if not dispatch_id:/if not dispatch_id:\n        return True\n    if False:/')"

# BUG-15: a null or empty top-level dispatchId must not hide the payload's id;
# either level may carry it, and a non-empty top-level id still wins, under
# either alias (a top-level dispatch_id beats a payload dispatchId).
NULLID_BIN=$WORK/nullid-bin
mkdir -p "$NULLID_BIN"
cat >"$NULLID_BIN/orca" <<'ORCA'
#!/usr/bin/env bash
printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"n1","type":"worker_done","from":"t","subject":"null top","dispatchId":null,"payload":{"dispatchId":"ctx_null_top"}},{"id":"n2","type":"worker_done","from":"t","subject":"empty top","dispatchId":"","payload":{"dispatchId":"ctx_empty_top"}},{"id":"n3","type":"worker_done","from":"t","subject":"snake top","dispatch_id":"","payload":{"dispatch_id":"ctx_snake"}},{"id":"n4","type":"worker_done","from":"t","subject":"top wins","dispatchId":"ctx_top","payload":{"dispatchId":"ctx_payload"}},{"id":"n5","type":"worker_done","from":"t","subject":"top snake wins","dispatch_id":"ctx_top_snake","payload":{"dispatchId":"ctx_payload_camel"}}]}}'
ORCA
chmod +x "$NULLID_BIN/orca"

run_null_dispatch_case() { # $1: a copy of inbox-drain
  local drain_copy=$1 dispatch_calls=$WORK/nullid-calls err=$WORK/nullid.err rc=0
  rm -f "$dispatch_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit 0\n' "$dispatch_calls" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  PATH="$NULLID_BIN:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  [ ! -s "$err" ] || return 1
  [ "$(cat "$dispatch_calls" 2>/dev/null)" = "$(printf '%s\n' \
    '--ledger-event worker_done --dispatch-id ctx_null_top' \
    '--ledger-event worker_done --dispatch-id ctx_empty_top' \
    '--ledger-event worker_done --dispatch-id ctx_snake' \
    '--ledger-event worker_done --dispatch-id ctx_top' \
    '--ledger-event worker_done --dispatch-id ctx_top_snake')" ]
}
run_null_dispatch_case "$(make_drain_copy real-null-dispatch)"
must_fail run_null_dispatch_case "$(make_drain_copy mutant-null-overwrite 's/^    levels = (message, payload if isinstance(payload, dict) else {})$/    levels = ({**(payload if isinstance(payload, dict) else {}), **message},)/')"

# Fix 4: a failing dispatch --ledger-event call prints its cause on stderr,
# still prints every consumed message in the batch, and exits 2 (never 0).
run_failed_ledger_case() { # $1: a copy of inbox-drain, $2: stub exit code or "missing"
  local drain_copy=$1 mode=$2 dispatch_calls=$WORK/failed-ledger-calls out=$WORK/failed-ledger.out err=$WORK/failed-ledger.err rc=0
  rm -f "$dispatch_calls" "$(dirname "$drain_copy")/dispatch"
  if [ "$mode" != missing ]; then
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit %s\n' "$dispatch_calls" "$mode" >"$(dirname "$drain_copy")/dispatch"
    chmod +x "$(dirname "$drain_copy")/dispatch"
  fi
  PATH="$DONE_BIN:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >"$out" 2>"$err" || rc=$?
  [ "$rc" -eq 2 ] || return 1
  grep -Fqx 'inbox: m1 question t q' "$out" || return 1
  grep -Fqx 'inbox: m2 worker_done t d' "$out" || return 1
  grep -Fqx 'inbox: m3 worker_done t no id' "$out" || return 1
  grep -Fqx 'inbox: m4 worker_done t2 blank id' "$out" || return 1
  if [ "$mode" = missing ]; then
    grep -Fq 'inbox-drain: worker_done ledger event for ctx_done failed:' "$err" || return 1
  else
    grep -Fq "inbox-drain: worker_done ledger event for ctx_done failed: exit $mode" "$err" || return 1
  fi
}
run_failed_ledger_case "$(make_drain_copy failed-ledger-7)" 7
run_failed_ledger_case "$(make_drain_copy failed-ledger-settle)" 4
run_failed_ledger_case "$(make_drain_copy failed-ledger-missing)" missing
must_fail run_failed_ledger_case "$(make_drain_copy mutant-ledger-exit-zero 's/if not ledger_ok:/if False:/')" 7
must_fail run_failed_ledger_case "$(make_drain_copy mutant-ledger-drops-m1 's/^    for message in messages:$/    for message in messages:\n        if message.get("id") == "m1":\n            continue/')" 7

# Fix 5a: a hung `orca orchestration check` is bounded by ORCA_TIMEOUT_SECONDS,
# its process tree (including an inner session) is killed, the raw file is still
# saved, no worker_done is recorded, and inbox-drain exits 124.
HANG_ORCA=$HANG_BIN/orca
mkdir -p "$HANG_BIN"
cat >"$HANG_ORCA" <<'ORCA'
#!/usr/bin/env bash
printf '%s' '{"ok":true,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}'
printf '%s\n' 'request id: req_hang' >&2
python3 - "${ORCA_HANG_CHILD_PID:?}" "${HANG_SLEEP:-10}" <<'PY'
import subprocess, sys
pid_path, hang_sleep = sys.argv[1], sys.argv[2]
inner = """
import subprocess, sys
child = subprocess.Popen(
    ["sleep", sys.argv[2]],
    stdin=subprocess.DEVNULL,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
)
open(sys.argv[1], "w", encoding="utf-8").write(str(child.pid))
child.wait()
"""
proc = subprocess.Popen(["python3", "-c", inner, pid_path, hang_sleep], start_new_session=True)
proc.wait()
PY
ORCA
chmod +x "$HANG_ORCA"

run_orca_timeout_case() { # $1: a copy of inbox-drain
  local drain_copy=$1 out=$WORK/orca-timeout.out err=$WORK/orca-timeout.err rc=0
  local child_pid_file=$WORK/orca-hang-child.pid dispatch_calls=$WORK/orca-timeout-dispatch child_pid="" waited=0 raw=""
  rm -f "$child_pid_file" "$dispatch_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexit 0\n' "$dispatch_calls" >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  ORCA_HANG_CHILD_PID=$child_pid_file INBOX_DRAIN_ORCA_TIMEOUT=1 PATH="$HANG_BIN:$PATH" \
    "$drain_copy" --run run_test --dir "$RAW_DIR" >"$out" 2>"$err" || rc=$?
  child_pid=$(cat "$child_pid_file" 2>/dev/null || true)
  cleanup_child() { [ -z "$child_pid" ] || kill -9 "$child_pid" 2>/dev/null || true; }
  [ "$rc" -eq 124 ] || { cleanup_child; return 1; }
  [ ! -s "$dispatch_calls" ] || { cleanup_child; return 1; }
  grep -Fq 'inbox-drain: orca orchestration check timed out after 1 s' "$err" || { cleanup_child; return 1; }
  raw=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$out")
  [ -n "$raw" ] && [ -s "$raw" ] && [ -s "${raw%.json}.stderr" ] || { cleanup_child; return 1; }
  [ -n "$child_pid" ] || return 1
  while kill -0 "$child_pid" 2>/dev/null && [ "$waited" -lt 10 ]; do sleep 0.05; waited=$((waited + 1)); done
  if kill -0 "$child_pid" 2>/dev/null; then
    cleanup_child
    return 1
  fi
}
run_orca_timeout_case "$(make_drain_copy orca-timeout-real)"
HANG_SLEEP=2 must_fail run_orca_timeout_case "$(make_drain_copy mutant-orca-timeout-none 's/orca_proc.communicate(timeout=ORCA_TIMEOUT_SECONDS)/orca_proc.communicate()/')"
must_fail run_orca_timeout_case "$(make_drain_copy mutant-orca-parent-only 's/_kill_process_tree(orca_proc.pid)/orca_proc.kill()/')"

# Fix 5b: a dispatch --ledger-event call that outlives DISPATCH_TIMEOUT_SECONDS
# is stopped with its whole process tree, including the inner session that
# ledger_locked_command starts, one stderr line says so, and inbox-drain exits 2.
write_hanging_dispatch() { # $1: the stub's path, $2: file that receives the grandchild's pid
  local stub_path=$1 child_pid_file=$2
  cat >"$stub_path" <<EOF
#!/usr/bin/env bash
exec python3 - "$child_pid_file" "\${HANG_SLEEP:-10}" <<'PY'
import subprocess, sys
pid_path, hang_sleep = sys.argv[1], sys.argv[2]
inner = """
import subprocess, sys
child = subprocess.Popen(["sleep", sys.argv[2]])
open(sys.argv[1], "w", encoding="utf-8").write(str(child.pid))
child.wait()
"""
proc = subprocess.Popen(["python3", "-c", inner, pid_path, hang_sleep], start_new_session=True)
proc.wait()
PY
EOF
  chmod +x "$stub_path"
}
run_timeout_case() { # $1: a copy of inbox-drain
  local drain_copy=$1 err=$WORK/timeout.err rc=0 child_pid_file=$WORK/timeout-child.pid child_pid="" waited=0
  rm -f "$child_pid_file"
  write_hanging_dispatch "$(dirname "$drain_copy")/dispatch" "$child_pid_file"
  INBOX_DRAIN_DISPATCH_TIMEOUT=1 PATH="$DONE_BIN:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" || rc=$?
  child_pid=$(cat "$child_pid_file" 2>/dev/null || true)
  cleanup_child() { [ -z "$child_pid" ] || kill -9 "$child_pid" 2>/dev/null || true; }
  [ "$rc" -eq 2 ] || { cleanup_child; return 1; }
  grep -Fq 'inbox-drain: worker_done ledger event for ctx_done failed: timed out after 1 s' "$err" || { cleanup_child; return 1; }
  [ -n "$child_pid" ] || return 1
  while kill -0 "$child_pid" 2>/dev/null && [ "$waited" -lt 10 ]; do sleep 0.05; waited=$((waited + 1)); done
  if kill -0 "$child_pid" 2>/dev/null; then
    cleanup_child
    return 1
  fi
}
run_timeout_case "$(make_drain_copy timeout-real)"
HANG_SLEEP=2 must_fail run_timeout_case "$(make_drain_copy timeout-none 's/process.wait(timeout=DISPATCH_TIMEOUT_SECONDS)/process.wait()/')"
must_fail run_timeout_case "$(make_drain_copy timeout-outer-pgid-only 's/_kill_process_tree(process.pid)/os.killpg(process.pid, signal.SIGKILL)/')"

# Fix 6: SIGTERM or SIGINT while a child hangs stops the drain, reaps the Orca
# or ledger child's whole process tree (including the inner session), and exits
# 128 + the signal number.
guard_fail() {
  printf 'test-inbox-drain: %s guard fired in %s\n' "$1" "${FUNCNAME[1]}" >&2
  return 1
}
run_signal_case() { # $1: a copy of inbox-drain, $2: orca|ledger, $3: TERM|INT|HUP
  local drain_copy=$1 where=$2 sig=$3 err=$WORK/signal.err rc=0 drain_pid="" child_pid="" waited=0
  local child_pid_file=$WORK/signal-child.pid bin_dir=$HANG_BIN want_rc=143
  [ "$sig" = INT ] && want_rc=130
  [ "$sig" = HUP ] && want_rc=129
  rm -f "$child_pid_file"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  if [ "$where" = ledger ]; then
    write_hanging_dispatch "$(dirname "$drain_copy")/dispatch" "$child_pid_file"
    bin_dir=$DONE_BIN
  fi
  ORCA_HANG_CHILD_PID=$child_pid_file HANG_SLEEP=${HANG_SLEEP:-30} PATH="$bin_dir:$PATH" \
    "$drain_copy" --run run_test --dir "$RAW_DIR" >/dev/null 2>"$err" &
  drain_pid=$!
  while [ ! -s "$child_pid_file" ] && [ "$waited" -lt 200 ]; do sleep 0.05; waited=$((waited + 1)); done
  child_pid=$(cat "$child_pid_file" 2>/dev/null || true)
  cleanup_child() { [ -z "$child_pid" ] || kill -9 "$child_pid" 2>/dev/null || true; }
  [ -n "$child_pid" ] || { kill -9 "$drain_pid" 2>/dev/null || true; wait "$drain_pid" 2>/dev/null || true; guard_fail "grandchild-pid-file-empty"; return; }
  kill -"$sig" "$drain_pid"
  wait "$drain_pid" || rc=$?
  [ "$rc" -eq "$want_rc" ] || { cleanup_child; guard_fail "exit-code (want $want_rc, got $rc)"; return; }
  grep -Fq "inbox-drain: stopped by SIG$sig" "$err" || { cleanup_child; guard_fail "stop-message"; return; }
  waited=0
  while kill -0 "$child_pid" 2>/dev/null && [ "$waited" -lt 20 ]; do sleep 0.05; waited=$((waited + 1)); done
  if kill -0 "$child_pid" 2>/dev/null; then
    cleanup_child
    guard_fail "grandchild-survived-signal"; return
  fi
}
run_signal_case "$(make_drain_copy signal-orca-term)" orca TERM
run_signal_case "$(make_drain_copy signal-ledger-term)" ledger TERM
run_signal_case "$(make_drain_copy signal-orca-int)" orca INT
run_signal_case "$(make_drain_copy signal-ledger-int)" ledger INT
HANG_SLEEP=2 must_fail run_signal_case "$(make_drain_copy mutant-no-handler 's/signal.signal(signum, _raise_interrupted)/pass/')" orca TERM
HANG_SLEEP=2 must_fail run_signal_case "$(make_drain_copy mutant-no-handler-ledger 's/signal.signal(signum, _raise_interrupted)/pass/')" ledger TERM
# The reaping mutants drop both the kill and the wait: a bare wait would block
# until the hanging child ends on its own and hide the survivor.
NO_REAP_SED='s/^        _kill_process_tree(process.pid)$/        pass/;s/^        process.wait()$/        pass/'
must_fail run_signal_case "$(make_drain_copy mutant-no-reap "$NO_REAP_SED")" ledger TERM
must_fail run_signal_case "$(make_drain_copy mutant-no-reap-orca "$NO_REAP_SED")" orca TERM

# SIGHUP stops the drain like SIGTERM (a closed terminal sends it).
HANG_SLEEP=2 run_signal_case "$(make_drain_copy signal-orca-hup)" orca HUP
HANG_SLEEP=2 run_signal_case "$(make_drain_copy signal-ledger-hup)" ledger HUP
HANG_SLEEP=2 must_fail run_signal_case "$(make_drain_copy mutant-no-hup 's/for signum in STOP_SIGNALS:/for signum in (signal.SIGINT, signal.SIGTERM):/')" orca HUP

# After reaping, the drain dies by the signal itself. A caller checking
# WIFSIGNALED sees it (Python reports -n).
run_reraise_case() { # $1: a copy of inbox-drain, $2: INT|TERM|HUP
  local drain_copy=$1 sig=$2 child_pid_file=$WORK/reraise-child.pid out=""
  rm -f "$child_pid_file"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  out=$(ORCA_HANG_CHILD_PID=$child_pid_file HANG_SLEEP=2 PATH="$HANG_BIN:$PATH" python3 -I -c '
import signal, subprocess, sys, time
drain, pid_file, name = sys.argv[1:4]
proc = subprocess.Popen([drain, "--run", "run_test", "--dir", sys.argv[4]],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
deadline = time.time() + 10
while time.time() < deadline:
    try:
        if open(pid_file).read().strip():
            break
    except OSError:
        pass
    time.sleep(0.05)
proc.send_signal(getattr(signal, "SIG" + name))
print(proc.wait(timeout=15), -int(getattr(signal, "SIG" + name)))
' "$drain_copy" "$child_pid_file" "$sig" "$RAW_DIR") || { guard_fail "driver-failed"; return; }
  set -- $out
  [ "$1" = "$2" ] || { guard_fail "not-signaled (returncode $1, want $2)"; return; }
}
for reraise_sig in INT TERM HUP; do
  run_reraise_case "$(make_drain_copy "reraise-$reraise_sig")" "$reraise_sig"
done
must_fail run_reraise_case "$(make_drain_copy mutant-return-128 's/^        signal.raise_signal(stop.signum)$/        pass/')" TERM

# A stop signal between Popen and the reaping context must still reap the child.
# Unit-level: a Popen wrapper delivers SIGTERM to the drain right after the real
# spawn, the only moment the child has no owner. The child must be dead after.
run_spawn_window_case() { # $1: a copy of inbox-drain
  local drain_copy=$1 out=""
  printf '#!/usr/bin/env bash\nexec sleep 30\n' >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  out=$(python3 -I -c '
import importlib.machinery, importlib.util, os, signal, subprocess, sys, time
path = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("drain_under_test", path)
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("drain_under_test", loader))
loader.exec_module(module)
for number in module.STOP_SIGNALS:
    signal.signal(number, module._raise_interrupted)
real_popen = subprocess.Popen
spawned = []
def popen_then_signal(*args, **kwargs):
    process = real_popen(*args, **kwargs)
    spawned.append(process)
    os.kill(os.getpid(), signal.SIGTERM)
    return process
module.subprocess.Popen = popen_then_signal
message = {"type": "worker_done", "dispatchId": "ctx_window"}
try:
    module._record_worker_done(message)
    print("no-interrupt")
except module._Interrupted:
    time.sleep(0.2)
    print("dead" if spawned and spawned[0].poll() is not None else "orphaned")
finally:
    for process in spawned:
        if process.poll() is None:
            process.kill()
            process.wait()
' "$drain_copy") || { guard_fail "driver-failed"; return; }
  [ "$out" = dead ] || { guard_fail "child-$out"; return; }
}
run_spawn_window_case "$(make_drain_copy spawn-window)"
must_fail run_spawn_window_case "$(make_drain_copy mutant-spawn-window 's/^    if _spawning:$/    if False:/')"

# `ps` is resolved from PATH first, then from the standard paths, so a PATH without /bin still finds it.
run_ps_no_path_case() { # $1: a copy of inbox-drain
  local empty_path=$WORK/empty-path-dir
  mkdir -p "$empty_path"
  PATH=$empty_path "$PYTHON_BIN" -I -c '
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("drain_ps_bare", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("drain_ps_bare", loader))
loader.exec_module(module)
assert module.PS_BIN is not None, "ps not found with a PATH that lacks it"
assert module._ps_table(), "ps table empty"
' "$1"
}
PYTHON_BIN=$(command -v python3)
run_ps_no_path_case "$DRAIN"
must_fail run_ps_no_path_case "$(make_drain_copy mutant-ps-standard 's/^    for candidate in STANDARD_PS_PATHS:$/    for candidate in ():/')"
python3 -I -c '
import importlib.machinery, importlib.util, shutil, sys
loader = importlib.machinery.SourceFileLoader("drain_ps", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("drain_ps", loader))
loader.exec_module(module)
assert module.PS_BIN == shutil.which("ps"), module.PS_BIN
assert module._ps_table(), "ps table empty"
' "$DRAIN"

# A bad timeout setting (either env var) falls back to its default with one
# stderr line and the raw response is still saved (raw-save-first).
CLEAN_DONE_ORCA=$CLEAN_DONE_BIN/orca
mkdir -p "$CLEAN_DONE_BIN"
cat >"$CLEAN_DONE_ORCA" <<'ORCA'
#!/usr/bin/env bash
printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"m2","type":"worker_done","from":"t","subject":"d","payload":{"dispatchId":"ctx_done"}}]}}'
ORCA
chmod +x "$CLEAN_DONE_ORCA"

run_bad_timeout_case() { # $1: a copy of inbox-drain, $2: env var name, $3: bad value
  local drain_copy=$1 var_name=$2 value=$3 err=$WORK/badenv.err out=$WORK/badenv.out rc=0 raw=""
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$drain_copy")/dispatch"
  chmod +x "$(dirname "$drain_copy")/dispatch"
  env "$var_name=$value" PATH="$CLEAN_DONE_BIN:$PATH" "$drain_copy" --run run_test --dir "$RAW_DIR" >"$out" 2>"$err" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  grep -Fq "${var_name}=" "$err" || return 1
  [ "$(grep -c . "$err")" -eq 1 ] || return 1
  raw=$(sed -n 's/^raw: \(.*\) ([0-9][0-9]* bytes)$/\1/p' "$out")
  [ -n "$raw" ] && [ -s "$raw" ]
}
for bad_value in abc 0 -5 nan inf; do
  run_bad_timeout_case "$(make_drain_copy "bad-orca-timeout-$bad_value")" INBOX_DRAIN_ORCA_TIMEOUT "$bad_value"
  run_bad_timeout_case "$(make_drain_copy "bad-dispatch-timeout-$bad_value")" INBOX_DRAIN_DISPATCH_TIMEOUT "$bad_value"
done
must_fail run_bad_timeout_case "$(make_drain_copy bad-orca-timeout-raw 's/^ORCA_TIMEOUT_SECONDS = _orca_timeout()$/ORCA_TIMEOUT_SECONDS = float(os.environ.get("INBOX_DRAIN_ORCA_TIMEOUT", "30"))/')" INBOX_DRAIN_ORCA_TIMEOUT abc
must_fail run_bad_timeout_case "$(make_drain_copy bad-timeout-raw 's/^DISPATCH_TIMEOUT_SECONDS = _dispatch_timeout()$/DISPATCH_TIMEOUT_SECONDS = float(os.environ.get("INBOX_DRAIN_DISPATCH_TIMEOUT", "120"))/')" INBOX_DRAIN_DISPATCH_TIMEOUT abc

[ ! -e "$WORK/invalid-mutant" ] || { echo "FAIL: a mutant copy was unchanged or not valid Python" >&2; exit 1; }
echo "test-inbox-drain: OK"
