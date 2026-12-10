#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

cat >"$WORK/orca" <<'ORCA'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$ORCA_CALLS"

if [ "$1 $2" = "orchestration check" ]; then
  printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_working","type":"escalation","from":"term_working","subject":"Worker is waiting on a prompt"},{"id":"msg_prompt","type":"escalation","from":"term_prompt","subject":"Worker is waiting on a prompt"},{"id":"msg_unknown","type":"escalation","from":"term_unknown","subject":"Worker is waiting on a prompt"},{"id":"msg_answered","type":"escalation","from":"term_answered","subject":"Worker is waiting on a prompt"},{"id":"msg_badbytes","type":"escalation","from":"term_badbytes","subject":"Worker is waiting on a prompt"},{"id":"msg_other","type":"worker_done","from":"term_other","subject":"Worker finished"}]}}'
  exit 0
fi

if [ "$1 $2 $3" = "terminal read --terminal" ]; then
  handle="$4"
  case "$handle" in
    term_working)
      printf '%s\n' '{"ok":true,"result":{"terminal":{"tail":["Working (19m · esc to interrupt"]}}}'
      ;;
    term_prompt)
      printf '%s\n' '{"ok":true,"result":{"terminal":{"tail":["Do you want to proceed?", "1. Yes"]}}}'
      ;;
    term_unknown)
      exit 1
      ;;
    term_answered)
      printf '%s' '{"ok":true,"result":{"terminal":{"tail":["Do you want to proceed?","1. Yes"'
      for i in $(seq 1 20); do printf ',"ran step %s"' "$i"; done
      printf '%s\n' ',"Working (3m · esc to interrupt"]}}}'
      ;;
    term_badbytes)
      printf '\377\376 not utf-8\n'
      ;;
    *)
      printf '%s\n' '{"ok":true,"result":{"terminal":{"tail":["unrelated output"]}}}'
      ;;
  esac
  exit 0
fi

echo "unexpected orca call: $*" >&2
exit 1
ORCA
chmod +x "$WORK/orca"

seen="$WORK/seen"
monitor="${INBOX_MONITOR:-$ROOT/scripts/inbox-monitor}"
PYTHON=$(command -v python3)
ORCA_CALLS="$WORK/calls" PATH="$WORK:$PATH" "$PYTHON" "$monitor" \
  --run run_test --seen-file "$seen" --once >"$WORK/out"

grep -Fq 'inbox: msg_working escalation term_working Worker is waiting on a prompt pane=working' "$WORK/out"
grep -Fq 'inbox: msg_prompt escalation term_prompt Worker is waiting on a prompt pane=prompt' "$WORK/out"
grep -Fq 'inbox: msg_unknown escalation term_unknown Worker is waiting on a prompt pane=unknown' "$WORK/out"
grep -Fq 'inbox: msg_answered escalation term_answered Worker is waiting on a prompt pane=working' "$WORK/out"
grep -Fq 'inbox: msg_badbytes escalation term_badbytes Worker is waiting on a prompt pane=unknown' "$WORK/out"
grep -Fqx 'inbox: msg_other worker_done term_other Worker finished' "$WORK/out"

[ "$(grep -c '^inbox:' "$WORK/out")" -eq 6 ]
[ "$(grep -c '^terminal read --terminal' "$WORK/calls")" -eq 5 ]

# --- seen-file dedup and the argv the monitor sends ---
grep -Fqx 'orchestration check --run run_test --peek --wait --types escalation,worker_done,question --timeout-ms 1790000 --json' "$WORK/calls"
cp "$seen" "$WORK/seen.before"
ORCA_CALLS="$WORK/calls2" PATH="$WORK:$PATH" "$PYTHON" "$monitor" \
  --run run_test --seen-file "$seen" --once >"$WORK/out2"
[ ! -s "$WORK/out2" ]
cmp -s "$seen" "$WORK/seen.before"

# --- hardening rows: a stub that answers per call from a mode list ---
cat >"$WORK/orca_seq" <<'ORCA'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ORCA_CALLS"
n=$(wc -l <"$ORCA_CALLS" | tr -d ' ')
mode=$(sed -n "${n}p" "$ORCA_MODES")
msg='{"id":"msg_'$n'","type":"worker_done","from":"term_seq","subject":"s"}'
case "$mode" in
  ok_empty)   printf '%s\n' '{"ok":true,"result":{"messages":[]}}' ;;
  rc1_msg)    printf '%s\n' '{"ok":true,"result":{"messages":['"$msg"']}}'; exit 1 ;;
  garbage)    printf '%s\n' 'not json at all' ;;
  empty)      : ;;
  okfalse)    printf '%s\n' '{"ok":false,"error":"run_not_found"}' ;;
  list)       printf '%s\n' '[1,2]' ;;
  nullresult) printf '%s\n' '{"ok":true,"result":null}' ;;
  noresult)   printf '%s\n' '{"ok":true}' ;;
  nook)       printf '%s\n' '{"result":{"messages":[]}}' ;;
  badmessages) printf '%s\n' '{"ok":true,"result":{"messages":"oops"}}' ;;
  badentry)   printf '%s\n' '{"ok":true,"result":{"messages":[7]}}' ;;
  hang)       exec sleep 5 ;;
  slow)       printf '%s\n' '{"ok":true,"result":{"messages":[]}}'; exec >&- 2>&-; sleep 1 ;;
  keepalive)  printf '%s\n' '{"_keepalive":true,"elapsedMs":15002}' '{"ok":true,"result":{"messages":[{"id":"msg_keepalive","type":"worker_done","from":"term_keepalive","subject":"Keepalive"}]}}' '{"_keepalive":true}' >&2 ;;
  stderr_error) printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_stderr","type":"worker_done","from":"term_stderr","subject":"Stderr"}]}}'; printf '%s\n' 'transient stderr status' >&2 ;;
  malformed) printf '%s\n' '{"ok":true,"result":{"messages":[{"id":42,"type":"worker_done","from":"term_bad","subject":"Bad id"},{"type":"worker_done","from":"term_missing","subject":"Missing id"},{"id":"","type":"worker_done","from":"term_empty","subject":"Empty id"},{"id":" bad ","type":"worker_done","from":"term_space","subject":"Space id"},{"id":"msg_after","type":"worker_done","from":"term_after","subject":"After"}]}}' ;;
  newline)    printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_nl","type":"worker_done","from":"term_nl","subject":"first\r\nsecond\nthird"}]}}' ;;
  *)          echo "unexpected mode '$mode' on call $n" >&2; exit 1 ;;
esac
ORCA
chmod +x "$WORK/orca_seq"

# Loads the monitor as a module so the 30 s pause and the wait bound can shrink,
# and ends a loop that never stops on its own with exit 99.
cat >"$WORK/load_monitor.py" <<'PY'
import importlib.machinery
import importlib.util


def load_monitor(path):
    loader = importlib.machinery.SourceFileLoader("inbox_monitor", path)
    spec = importlib.util.spec_from_loader("inbox_monitor", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod
PY
cat >"$WORK/drive.py" <<'PY'
import os, sys, time, types
from load_monitor import load_monitor

mod = load_monitor(sys.argv[1])
mod.PAUSE_S = 0
mod.WAIT_MS = 500
mod.WAIT_MARGIN_S = 1
limit = int(os.environ.get("DRIVE_LIMIT", "10"))
pauses = []


def stop_after_limit(_seconds):
    pauses.append(1)
    if len(pauses) >= limit:
        raise SystemExit(99)


# The monitor gets its own clock; patching the shared time module would also catch subprocess's internal sleeps.
mod.time = types.SimpleNamespace(sleep=stop_after_limit, monotonic=time.monotonic, time=time.time)
sys.exit(mod.main(sys.argv[2:]))
PY

DRIVE_LIMIT=8

rep() { local i; for ((i = 0; i < $2; i++)); do printf '%s\n' "$1"; done; }

# run_seq NAME 'EXTRA ARGS' MODE...  ->  $WORK/NAME/{out,calls,rc,secs}
run_seq() {
  local name=$1 extra=$2 d; shift 2
  d="$WORK/$name"; mkdir -p "$d/bin"
  cp "$WORK/orca_seq" "$d/bin/orca"
  printf '%s\n' "$@" >"$d/modes"; : >"$d/calls"
  local rc=0 start=$SECONDS
  # shellcheck disable=SC2086
  ORCA_CALLS="$d/calls" ORCA_MODES="$d/modes" DRIVE_LIMIT=$DRIVE_LIMIT PATH="$d/bin:$PATH" \
    "$PYTHON" "$WORK/drive.py" "$monitor" --run run_seq --seen-file "$d/seen" $extra \
    >"$d/out" 2>&1 || rc=$?
  echo "$rc" >"$d/rc"; echo $((SECONDS - start)) >"$d/secs"
}

FAILED=0
row() { # row NAME FUNCTION: print ok/FAIL, and the evidence on FAIL
  local name=$1; shift
  if "$@"; then echo "ok   $name"; else
    echo "FAIL $name"; FAILED=1
  fi
}
show() { echo "     [$1] rc=$(cat "$WORK/$1/rc") secs=$(cat "$WORK/$1/secs" 2>/dev/null)"; sed 's/^/     | /' "$WORK/$1/out" | head -8; }

# 1. Every malformed or off-contract response is a failed read: three in a row stop the monitor with exit 2.
row_failopen() {
  local shape ok=0
  for shape in garbage empty list nullresult noresult nook badmessages badentry okfalse; do
    run_seq "failopen_$shape" '' $(rep "$shape" 10)
    if [ "$(cat "$WORK/failopen_$shape/rc")" != 2 ] || grep -q Traceback "$WORK/failopen_$shape/out"; then
      echo "     shape $shape: want rc=2 and no traceback"; show "failopen_$shape"; ok=1
    fi
  done
  return $ok
}
row row_failopen_shapes row_failopen

# 2. A nonzero orca exit is a failed read even when messages parsed; those messages are still delivered.
row_exit_status() {
  run_seq exit_status '' $(rep rc1_msg 10)
  [ "$(cat "$WORK/exit_status/rc")" = 2 ] && grep -Fq 'inbox: msg_1 worker_done term_seq s' "$WORK/exit_status/out" \
    && grep -Eq '^inbox-monitor: orca exited 1' "$WORK/exit_status/out" || { show exit_status; return 1; }
}
row row_nonzero_exit_counts row_exit_status

# 3. The wait is bounded, and a missing orca is a failed read, not a traceback.
row_bounded() {
  run_seq bounded '--once' hang
  [ "$(cat "$WORK/bounded/secs")" -lt 4 ] && grep -Eq '^inbox-monitor: orca wait timed out' "$WORK/bounded/out" \
    && ! grep -q Traceback "$WORK/bounded/out" || { show bounded; return 1; }
}
row row_wait_is_bounded row_bounded
row_missing_orca() {
  local d="$WORK/missing"; mkdir -p "$d/empty"; local rc=0
  PATH="$d/empty" DRIVE_LIMIT=$DRIVE_LIMIT "$PYTHON" "$WORK/drive.py" "$monitor" --run run_seq --seen-file "$d/seen" >"$d/out" 2>&1 || rc=$?
  echo "$rc" >"$d/rc"
  [ "$rc" = 2 ] && ! grep -q Traceback "$d/out" && grep -Eq '^inbox-monitor: orca unavailable' "$d/out" || { show missing; return 1; }
}
row row_missing_orca_exits_2 row_missing_orca

# 4. CR and LF in a subject cannot split one delivery into several lines.
row_newline() {
  run_seq newline '--once' newline
  [ "$(wc -l <"$WORK/newline/out" | tr -d ' ')" = 1 ] \
    && grep -Fqx 'inbox: msg_nl worker_done term_nl first  second third' "$WORK/newline/out" || { show newline; return 1; }
}
row row_subject_newlines_become_spaces row_newline

# 5. The monitor never ends on a single bad read: bad reads separated by a good one never reach three in a row.
row_survives() {
  run_seq survives '' okfalse okfalse ok_empty okfalse okfalse ok_empty okfalse okfalse ok_empty okfalse
  [ "$(cat "$WORK/survives/rc")" = 99 ] || { show survives; return 1; }
}
row row_survives_isolated_bad_reads row_survives

row_keepalive() {
  run_seq keepalive '--once' keepalive
  [ "$(cat "$WORK/keepalive/rc")" = 0 ] \
    && grep -Fqx 'inbox: msg_keepalive worker_done term_keepalive Keepalive' "$WORK/keepalive/out" \
    && ! grep -q '^inbox-monitor:' "$WORK/keepalive/out" || { show keepalive; return 1; }
}
row row_keepalive_lines_on_stderr_are_skipped row_keepalive

row_stderr_error() {
  run_seq stderr_error '--once' stderr_error
  [ "$(cat "$WORK/stderr_error/rc")" = 0 ] \
    && grep -Fq 'inbox: msg_stderr worker_done term_stderr Stderr' "$WORK/stderr_error/out" \
    && grep -Fq 'inbox-monitor: not json: transient stderr status' "$WORK/stderr_error/out" || { show stderr_error; return 1; }
}
row row_non_json_stderr_is_a_failed_read row_stderr_error

row_malformed() {
  run_seq malformed '--once' malformed
  [ "$(cat "$WORK/malformed/rc")" = 0 ] \
    && [ "$(grep -c '^inbox-monitor:' "$WORK/malformed/out")" -eq 4 ] \
    && grep -Fq 'inbox-monitor: message id is empty' "$WORK/malformed/out" \
    && grep -Fq 'inbox: msg_after worker_done term_after After' "$WORK/malformed/out" \
    && ! grep -q Traceback "$WORK/malformed/out" || { show malformed; return 1; }
}
row row_malformed_messages_report_and_continue row_malformed

row_malformed_once() {
  run_seq malformed_once '' malformed malformed ok_empty ok_empty ok_empty ok_empty ok_empty ok_empty ok_empty
  [ "$(cat "$WORK/malformed_once/rc")" = 99 ] \
    && [ "$(grep -c '^inbox-monitor:' "$WORK/malformed_once/out")" -eq 4 ] \
    && grep -Fq 'inbox: msg_after worker_done term_after After' "$WORK/malformed_once/out" \
    && ! grep -q Traceback "$WORK/malformed_once/out" || { show malformed_once; return 1; }
}
row row_malformed_messages_warn_once_per_run row_malformed_once

# 6. The driver's fake clock is its own: subprocess.run keeps the real time.sleep while it waits on a slow orca,
# so those waits are not counted as monitor pauses and cannot end the run with exit 99.
row_own_clock() {
  run_seq own_clock '--once' slow
  [ "$(cat "$WORK/own_clock/rc")" = 0 ] || { show own_clock; return 1; }
}
row row_driver_clock_not_shared_with_subprocess row_own_clock

# 7. An interrupted wake print leaves the id unrecorded so the next run can print it.
cat >"$WORK/seen_after_print.py" <<'PY'
import builtins
import json
import sys
import types
from pathlib import Path
from load_monitor import load_monitor

monitor_path, seen_path = sys.argv[1:]
mod = load_monitor(monitor_path)
payload = json.dumps({
    "ok": True,
    "result": {"messages": [{
        "id": "msg_seen", "type": "worker_done", "from": "term_seen", "subject": "Wake"
    }]},
})
mod.subprocess.run = lambda *args, **kwargs: types.SimpleNamespace(
    returncode=0, stdout=payload, stderr=""
)
seen = Path(seen_path)
original_print = builtins.print


def interrupted_print(*args, **kwargs):
    if kwargs.get("flush") is not True:
        raise SystemExit("wake line must be printed with flush=True")
    raise RuntimeError("wake print interrupted")


builtins.print = interrupted_print
try:
    mod.one_wait("run_seen", seen)
except RuntimeError as error:
    if str(error) != "wake print interrupted":
        raise
finally:
    builtins.print = original_print

if seen.exists() and seen.read_text().strip():
    original_print("interrupted wake print recorded the id before printing")
    raise SystemExit(1)

printed = []


def capture_print(*args, **kwargs):
    printed.append((" ".join(str(arg) for arg in args), kwargs))


builtins.print = capture_print
try:
    result = mod.one_wait("run_seen", seen)
finally:
    builtins.print = original_print

if result != 0 or not any(
    line == "inbox: msg_seen worker_done term_seen Wake" and options.get("flush") is True
    for line, options in printed
):
    original_print("the next run did not print the wake line")
    raise SystemExit(1)
if seen.read_text().split() != ["msg_seen"]:
    original_print("the next run did not record the id")
    raise SystemExit(1)
PY
row_seen_after_print() {
  "$PYTHON" "$WORK/seen_after_print.py" "$monitor" "$WORK/seen_after_print"
}
row row_seen_file_follows_wake_line row_seen_after_print

row_flush_mutant() {
  local mutant="$WORK/monitor_no_flush"
  cp "$monitor" "$mutant"
  sed -i.bak 's/print(\*line, flush=True)/print(*line)/' "$mutant"
  if "$PYTHON" "$WORK/seen_after_print.py" "$mutant" "$WORK/seen_after_print_mutant" >"$WORK/flush_mutant.out" 2>&1; then
    sed 's/^/     | /' "$WORK/flush_mutant.out"
    return 1
  fi
}
row row_seen_file_test_catches_missing_flush row_flush_mutant

cat >"$WORK/seen_read_error.py" <<'PY'
import builtins
import sys
import types
from pathlib import Path
from load_monitor import load_monitor

monitor_path, root = sys.argv[1:]
mod = load_monitor(monitor_path)
original_print = builtins.print

for kind in ("directory", "invalid-utf8"):
    seen = Path(root) / kind
    if kind == "directory":
        seen.mkdir(parents=True)
    else:
        seen.write_bytes(b"\xff\xfe\n")
    calls = []
    mod.subprocess.run = lambda *args, **kwargs: calls.append(args) or types.SimpleNamespace(
        returncode=0, stdout='{"ok":true,"result":{"messages":[]}}', stderr=""
    )
    lines = []
    builtins.print = lambda *args, **kwargs: lines.append(" ".join(str(arg) for arg in args))
    try:
        result = mod.one_wait("seen-read", seen)
    finally:
        builtins.print = original_print
    if result != 1 or len(lines) != 1 or not lines[0].startswith("inbox-monitor: could not read seen file:") or calls:
        original_print(f"{kind} read did not fail once: result={result}, lines={lines}, calls={calls}")
        raise SystemExit(1)
PY
row_seen_read_error() {
  "$PYTHON" "$WORK/seen_read_error.py" "$monitor" "$WORK/seen_read_error"
}
row row_seen_file_read_errors_fail_once row_seen_read_error

cat >"$WORK/tempdir.py" <<'PY'
import sys
from pathlib import Path
from load_monitor import load_monitor

monitor_path, tempdir = sys.argv[1:]
mod = load_monitor(monitor_path)
captured = []


def fake_wait(run, seen_path, types, malformed_seen):
    captured.append(seen_path)
    return 0


mod.one_wait = fake_wait
mod.tempfile.gettempdir = lambda: tempdir
result = mod.main(["--run", "tempdir", "--once"])
expected = Path(tempdir) / "inbox-monitor-tempdir.seen"
if result != 0 or captured != [expected]:
    print(f"expected tempdir path {expected}, got {captured}")
    raise SystemExit(1)
PY
row_tempdir() {
  "$PYTHON" "$WORK/tempdir.py" "$monitor" "$WORK/tempdir"
}
row row_default_seen_file_uses_tempdir row_tempdir

cat >"$WORK/missing_seen_dir.py" <<'PY'
import sys
import types
from pathlib import Path
from load_monitor import load_monitor

monitor_path, seen_path = sys.argv[1:]
mod = load_monitor(monitor_path)
payload = '{"ok":true,"result":{"messages":[{"id":"msg_dir","type":"worker_done","from":"term_dir","subject":"Directory"}]}}'
mod.subprocess.run = lambda *args, **kwargs: types.SimpleNamespace(
    returncode=0, stdout=payload, stderr=""
)
seen = Path(seen_path)
result = mod.one_wait("missing-dir", seen)
if result != 0 or seen.read_text().splitlines() != ["msg_dir"]:
    print(f"seen file was not created in its missing directory: {seen}")
    raise SystemExit(1)
PY
row_seen_missing_dir() {
  "$PYTHON" "$WORK/missing_seen_dir.py" "$monitor" "$WORK/missing/parent/seen"
}
row row_seen_file_creates_missing_directory row_seen_missing_dir

row_test_tooling() {
  [ "$(grep -n 'python3' "$0" | grep -v 'command -v python3' | grep -v 'grep -E' | wc -l | tr -d ' ')" -eq 0 ] \
    && [ "$(grep -c '^from load_monitor import load_monitor$' "$0")" -eq 5 ] || return 1
}
row row_test_uses_one_python_variable_and_loader row_test_tooling

[ "$FAILED" = 0 ] || { echo "inbox-monitor hardening rows failed"; exit 1; }
echo "inbox-monitor regression tests passed"
