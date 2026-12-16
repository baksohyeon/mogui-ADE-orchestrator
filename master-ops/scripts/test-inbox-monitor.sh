#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PYTHON=$(command -v python3)
DRIVER="$WORK/drive.py"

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
grep -Fqx 'orchestration check --run run_test --peek --wait --types escalation,worker_done,question,status --timeout-ms 1790000 --json' "$WORK/calls"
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
  runtime_unavailable) printf '%s\n' '{"ok":false,"code":"runtime_unavailable","error":"Orca closed the connection before responding"}'; exit 1 ;;
  list)       printf '%s\n' '[1,2]' ;;
  nullresult) printf '%s\n' '{"ok":true,"result":null}' ;;
  noresult)   printf '%s\n' '{"ok":true}' ;;
  nook)       printf '%s\n' '{"result":{"messages":[]}}' ;;
  badmessages) printf '%s\n' '{"ok":true,"result":{"messages":"oops"}}' ;;
  badentry)   printf '%s\n' '{"ok":true,"result":{"messages":[7]}}' ;;
  hang)       exec sleep 12 ;;
  slow)       printf '%s\n' '{"ok":true,"result":{"messages":[]}}'; exec >&- 2>&-; sleep 0.3 ;;
  one_msg)    printf '%s\n' '{"ok":true,"result":{"messages":['"$msg"']}}' ;;
  keepalive)  printf '%s\n' '{"_keepalive":true,"elapsedMs":15002}' '{"_keepalive":true,"elapsedMs":30004}' >&2
              printf '%s\n' '{"ok":true,"result":{"messages":['"$msg"']}}' ;;
  stderr_text) printf '%s\n' 'orca: warning: slow daemon' >&2
              printf '%s\n' '{"ok":true,"result":{"messages":['"$msg"']}}' ;;
  result_on_stderr) printf '%s\n' '{"ok":true,"result":{"messages":['"$msg"']}}' >&2 ;;
  malformed)  printf '%s\n' '{"ok":true,"result":{"messages":[{"id":7,"type":"worker_done"},{"type":"worker_done","from":"term_noid"},{"id":"msg a b","type":"worker_done"},{"id":"msg_good","type":"worker_done","from":"term_good","subject":"ok"}]}}' ;;
  nonascii)   printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_é","type":"worker_done","from":"term_u8","subject":"s"}]}}' ;;
  emptyid)    printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"","type":"worker_done","from":"term_empty"}]}}' ;;
  newline)    printf '%s\n' '{"ok":true,"result":{"messages":[{"id":"msg_nl","type":"worker_done","from":"term_nl","subject":"first\r\nsecond\nthird"}]}}' ;;
  stray)      printf '%s\n' 'stray non-json line' '{"ok":true,"result":{"messages":['"$msg"']}}' ;;
  *)          echo "unexpected mode '$mode' on call $n" >&2; exit 1 ;;
esac
ORCA
chmod +x "$WORK/orca_seq"

# Loads the monitor as a module so the 30 s pause and the wait bound can shrink,
# and ends a loop that never stops on its own with exit 99.
cat >"$DRIVER" <<'PY'
import importlib.machinery, importlib.util, os, sys, time, types

loader = importlib.machinery.SourceFileLoader("inbox_monitor", sys.argv[1])
spec = importlib.util.spec_from_loader("inbox_monitor", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
mod.PAUSE_S = 0
mod.WAIT_MS = 500
mod.WAIT_MARGIN_S = 3  # roomy: a loaded host can take over a second to start the stub, and --once now reports that
limit = int(os.environ.get("DRIVE_LIMIT", "10"))
pauses = []


def stop_after_limit(_seconds):
    pauses.append(1)
    if len(pauses) >= limit:
        raise SystemExit(99)


# The monitor gets its own clock; patching the shared time module would also catch subprocess's internal sleeps.
mod.time = types.SimpleNamespace(sleep=stop_after_limit, monotonic=time.monotonic, time=time.time)
if os.environ.get("DRIVE_REQUIRE_FLUSH"):
    real_print = print

    def checked_print(*args, **kwargs):
        # A wake line that is not flushed can sit in a pipe buffer while the master's Monitor waits.
        if not kwargs.get("flush"):
            real_print("NOFLUSH:", *args)
            raise SystemExit(97)
        real_print(*args, **kwargs)

    mod.print = checked_print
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
    "$PYTHON" "$DRIVER" "$monitor" --run run_seq --seen-file "$d/seen" $extra \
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
  # The driver sets a 3 s bound (WAIT_MS 500 // 1000 + WAIT_MARGIN_S 3) against a stub that sleeps 12 s;
  # 6 s keeps three seconds of scheduler slack while a 4 to 9 s bound regression fails.
  [ "$(cat "$WORK/bounded/secs")" -lt 6 ] && grep -Eq '^inbox-monitor: orca wait timed out' "$WORK/bounded/out" \
    && ! grep -q Traceback "$WORK/bounded/out" || { show bounded; return 1; }
}
row row_wait_is_bounded row_bounded
row_missing_orca() {
  local d="$WORK/missing"; mkdir -p "$d/empty"; local rc=0
  PATH="$d/empty" DRIVE_LIMIT=$DRIVE_LIMIT "$PYTHON" "$DRIVER" "$monitor" --run run_seq --seen-file "$d/seen" >"$d/out" 2>&1 || rc=$?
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

# 6. The driver's fake clock is its own: subprocess.run keeps the real time.sleep while it waits on a slow orca,
# so those waits are not counted as monitor pauses and cannot end the run with exit 99.
row_own_clock() {
  run_seq own_clock '--once' slow
  [ "$(cat "$WORK/own_clock/rc")" = 0 ] || { show own_clock; return 1; }
}
row row_driver_clock_not_shared_with_subprocess row_own_clock

# 7. The wake line is printed and flushed before its id is (attempted to be) recorded in the seen
# file: on a write failure the wake line's output line number precedes the seen-error line's, not
# merely both present, so a swap of the print and write blocks is caught even though both still run.
row_print_before_seen() {
  local d="$WORK/print_first"; mkdir -p "$d"; : >"$d/seen"; chmod 444 "$d/seen"
  if ( : >>"$d/seen" ) 2>/dev/null; then echo "     (seen file stayed writable, row cannot run as this user)"; return 0; fi
  DRIVE_REQUIRE_FLUSH=1 run_seq print_first '--once' one_msg
  chmod 644 "$d/seen"
  local wake_at seen_err_at
  wake_at=$(grep -nFm1 'inbox: msg_1 worker_done term_seq s' "$d/out" | cut -d: -f1)
  seen_err_at=$(grep -nEm1 '^inbox-monitor: .*seen' "$d/out" | cut -d: -f1)
  [ -n "$wake_at" ] && [ -n "$seen_err_at" ] && [ "$wake_at" -lt "$seen_err_at" ] \
    && ! grep -q Traceback "$d/out" && ! grep -q '^NOFLUSH' "$d/out" || { show print_first; return 1; }
}
row row_wake_line_printed_before_seen_is_recorded row_print_before_seen

# 8. Orca's `check --wait` heartbeats are JSON lines on stderr: skipped, and the result still delivered.
row_keepalive() {
  run_seq keepalive '' $(rep keepalive 10)
  [ "$(cat "$WORK/keepalive/rc")" = 99 ] && grep -Fq 'inbox: msg_1 worker_done term_seq s' "$WORK/keepalive/out" \
    && ! grep -q '^inbox-monitor:' "$WORK/keepalive/out" || { show keepalive; return 1; }
}
row row_keepalive_lines_on_stderr_are_skipped row_keepalive
row_result_on_stderr() {
  run_seq result_on_stderr '' $(rep result_on_stderr 10)
  [ "$(cat "$WORK/result_on_stderr/rc")" = 99 ] && grep -Fq 'inbox: msg_1 worker_done term_seq s' "$WORK/result_on_stderr/out" \
    && ! grep -q '^inbox-monitor:' "$WORK/result_on_stderr/out" || { show result_on_stderr; return 1; }
}
row row_result_read_from_stderr_too row_result_on_stderr

# 9. A non-JSON stderr line next to a good result is logged but is not a failed read on its own.
row_stderr_text() {
  run_seq stderr_text '' $(rep stderr_text 10)
  [ "$(cat "$WORK/stderr_text/rc")" = 99 ] && grep -Fq 'inbox: msg_1 worker_done term_seq s' "$WORK/stderr_text/out" \
    && grep -Fqx 'inbox-monitor: not json: orca: warning: slow daemon' "$WORK/stderr_text/out" || { show stderr_text; return 1; }
}
row row_stderr_text_does_not_fail_a_good_wait row_stderr_text

# 9b. A non-JSON line next to a good envelope is logged, not silently dropped, and does not count as a failure.
row_stray_line() {
  run_seq stray_line '' $(rep stray 10)
  [ "$(cat "$WORK/stray_line/rc")" = 99 ] && grep -Fq 'inbox: msg_1 worker_done term_seq s' "$WORK/stray_line/out" \
    && grep -Fqx 'inbox-monitor: not json: stray non-json line' "$WORK/stray_line/out" || { show stray_line; return 1; }
}
row row_stray_nonjson_line_logged_not_failed row_stray_line

# 10. A message with a non-string id, no id, or whitespace in its id prints one warning and the loop goes on.
row_malformed() {
  run_seq malformed '--once' malformed
  [ "$(cat "$WORK/malformed/rc")" = 0 ] && ! grep -q Traceback "$WORK/malformed/out" \
    && [ "$(grep -c '^inbox-monitor:' "$WORK/malformed/out")" = 3 ] \
    && grep -Fqx 'inbox: msg_good worker_done term_good ok' "$WORK/malformed/out" || { show malformed; return 1; }
}
row row_malformed_messages_warn_and_continue row_malformed

# 10b. The same malformed message comes back on every `--peek` wait, so it is warned about once per monitor run.
row_warn_once() {
  run_seq warn_once '' $(rep malformed 10)
  [ "$(cat "$WORK/warn_once/rc")" = 99 ] && ! grep -q Traceback "$WORK/warn_once/out" \
    && [ "$(grep -c '^inbox-monitor:' "$WORK/warn_once/out")" = 3 ] \
    && [ "$(grep -c '^inbox: msg_good ' "$WORK/warn_once/out")" = 1 ] || { show warn_once; return 1; }
}
row row_malformed_message_warned_once_per_run row_warn_once

# 10c. An empty id is named as empty, not as whitespace.
row_empty_id() {
  run_seq empty_id '--once' emptyid
  grep -Eq '^inbox-monitor: skipped a message with an empty id' "$WORK/empty_id/out" \
    && ! grep -qi 'whitespace' "$WORK/empty_id/out" || { show empty_id; return 1; }
}
row row_empty_id_has_its_own_message row_empty_id

# 10d. An unreadable or non-UTF-8 seen file is a failed wait (named line, exit 2 after three), not a traceback.
row_seen_unreadable() {
  local kind ok=0 d
  for kind in directory badbytes; do
    d="$WORK/seen_$kind"; mkdir -p "$d"
    if [ "$kind" = directory ]; then mkdir "$d/seenfile"; else printf '\377\376\n' >"$d/seenfile"; fi
    run_seq "seen_$kind" "--seen-file $d/seenfile" $(rep one_msg 10)
    if [ "$(cat "$d/rc")" != 2 ] || grep -q Traceback "$d/out" \
      || ! grep -Eq '^inbox-monitor: cannot read seen file' "$d/out"; then
      echo "     seen file $kind: want rc=2, a named line, no traceback"; show "seen_$kind"; ok=1
    fi
  done
  return $ok
}
row row_unreadable_seen_file_is_a_failed_wait row_seen_unreadable

# 11. A seen-file directory that does not exist is created; one that cannot be created is a named exit 2.
row_seen_dir() {
  local d="$WORK/seen_dir"
  run_seq seen_dir "--once --seen-file $d/a/b/seen" one_msg
  [ "$(cat "$d/rc")" = 0 ] && ! grep -q Traceback "$d/out" && grep -Fq 'inbox: msg_1 ' "$d/out" \
    && grep -Fxq msg_1 "$d/a/b/seen" || { show seen_dir; return 1; }
  : >"$WORK/blocker"
  run_seq seen_dir_blocked "--once --seen-file $WORK/blocker/x/seen" one_msg
  [ "$(cat "$WORK/seen_dir_blocked/rc")" = 2 ] && ! grep -q Traceback "$WORK/seen_dir_blocked/out" \
    && grep -Eq '^inbox-monitor: .*seen' "$WORK/seen_dir_blocked/out" || { show seen_dir_blocked; return 1; }
}
row row_missing_seen_dir_is_created_or_named row_seen_dir

# 12. The default seen path follows the platform temp dir ($TMPDIR), not a hardcoded /tmp.
row_default_seen() {
  local d="$WORK/default_seen" run=run_default_seen
  local leaked="$("$PYTHON" -c 'import tempfile; print(tempfile.gettempdir())')/inbox-monitor-${run}.seen"
  mkdir -p "$d/bin" "$d/tmp"
  cp "$WORK/orca_seq" "$d/bin/orca"; printf '%s\n' one_msg >"$d/modes"; : >"$d/calls"
  ORCA_CALLS="$d/calls" ORCA_MODES="$d/modes" TMPDIR="$d/tmp" PATH="$d/bin:$PATH" \
    "$PYTHON" "$DRIVER" "$monitor" --run "$run" --once >"$d/out" 2>&1 || true
  [ -f "$d/tmp/inbox-monitor-${run}.seen" ] && [ ! -e "$leaked" ] || { rm -f "$leaked"; show default_seen; return 1; }
}
row row_default_seen_path_uses_tempdir row_default_seen

# 13. The seen file is UTF-8 whatever the locale: under LC_ALL=C with Python's UTF-8 mode off (3.7+ turns it on for
# the C locale on its own, which would hide the bug), a non-ASCII id is recorded, and the second run reads it back
# and treats it as seen (no wake line, exit 0). PYTHONIOENCODING stays UTF-8 so stdout is not what this row tests.
row_utf8_seen() {
  local d="$WORK/utf8_seen" rc1 rc2
  ( export LC_ALL=C PYTHONCOERCECLOCALE=0 PYTHONUTF8=0 PYTHONIOENCODING=utf-8
    run_seq utf8_seen '--once' nonascii
    run_seq utf8_seen2 "--once --seen-file $d/seen" nonascii )
  rc1=$(cat "$d/rc"); rc2=$(cat "$WORK/utf8_seen2/rc")
  [ -s "$d/seen" ] && [ "$rc1" = 0 ] && [ "$rc2" = 0 ] \
    && ! grep -q 'inbox:' "$WORK/utf8_seen2/out" && ! grep -q Traceback "$d/out" "$WORK/utf8_seen2/out" \
    || { echo "     rc1=$rc1 rc2=$rc2"; show utf8_seen; show utf8_seen2; return 1; }
}
row row_seen_file_is_utf8_under_the_c_locale row_utf8_seen

# 14. `--once` reports a failed read in its exit status, so the master can tell an outage from "no message": exit 1
# for an Orca runtime_unavailable error and for a nonzero exit that still delivered a message, exit 0 for a clean wait.
row_once_exit() {
  local ok=0
  run_seq once_unavail '--once' runtime_unavailable
  run_seq once_rc1 '--once' rc1_msg
  run_seq once_clean '--once' ok_empty
  [ "$(cat "$WORK/once_unavail/rc")" = 1 ] && grep -Fq 'runtime_unavailable' "$WORK/once_unavail/out" || { show once_unavail; ok=1; }
  [ "$(cat "$WORK/once_rc1/rc")" = 1 ] && grep -Fq 'inbox: msg_1 worker_done term_seq s' "$WORK/once_rc1/out" \
    && ! grep -q Traceback "$WORK/once_rc1/out" || { show once_rc1; ok=1; }
  [ "$(cat "$WORK/once_clean/rc")" = 0 ] || { show once_clean; ok=1; }
  return $ok
}
row row_once_exits_nonzero_on_a_failed_read row_once_exit

[ "$FAILED" = 0 ] || { echo "inbox-monitor hardening rows failed"; exit 1; }
echo "inbox-monitor regression tests passed"
