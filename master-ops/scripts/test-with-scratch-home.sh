#!/usr/bin/env bash
# Tests scripts/with-scratch-home. HELPER overrides the script under test, so a mutant can be run to see a row fail.
# Rows run inside a throwaway git repository, so no scratch lands in the real worktree.
set -u
# The non-PTY rows must not depend on the caller's stdin: a terminal here would send the helper down its terminal branch.
# The PTY rows get their own pty from pty.fork() in python, so they are unaffected.
exec </dev/null
here=$(cd "${0%/*}/.." && pwd) || exit 2
helper=${HELPER:-$here/scripts/with-scratch-home}
# A relative override is read against the caller's directory; the rows below run from inside the throwaway repository.
case $helper in /*) ;; *) helper="$PWD/$helper";; esac
# The real, un-overridden script: the PTY timing budgets below are read from this one, never from a HELPER override,
# so a mutant HELPER with different timing constants cannot silently relax the budget the real script must meet.
real_helper="$here/scripts/with-scratch-home"
work=$(mktemp -d "${TMPDIR:-/tmp}/with-scratch-home-test.XXXXXX") || exit 2
# git reports the resolved path (macOS /var is a symlink to /private/var), so compare against the resolved one.
work=$(cd "$work" && pwd -P) || exit 2
trap 'rm -rf -- "${work:?}"' EXIT
repo="$work/repo"
git init -q "$repo" || exit 2
fail=0

ok()  { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }
# check <label> <want> <got>
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want '$2', got '$3'"; fi; }
# run <command...>: the helper from inside the throwaway repo.
run() { (cd "$repo" && "$helper" "$@"); }
leftover() { find "$repo/.review/scratch" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }

run true;           check "exit status 0 passes through" 0 $?
run sh -c 'exit 7'; check "exit status 7 passes through" 7 $?
check "dir removed after success and failure" 0 "$(leftover)"

out=$(run true 2>&1); check "prints nothing on success" "" "$out"

# A command that exits at once raced bash's own setpgid for the child, which printed "child setpgid ...: Operation not
# permitted" about once in a few hundred runs (measured 1/300 under </dev/null). One run rarely shows it, so repeat.
noisy=0
for _ in $(seq 300); do [ -z "$(run true 2>&1)" ] || noisy=$((noisy + 1)); done
check "300 instant commands print nothing on stderr" 0 "$noisy"

# The command is dispatched through bash, so it exits with bash's own conventions for a command that cannot be
# exec'd (127 not found, 126 not executable, never the raw errno) and a shell builtin runs like a direct invocation.
run totally-bogus-command-xyz-not-on-path 2>/dev/null
check "a missing command exits 127, not errno" 127 $?
noexec="$work/noexec.sh"; printf '#!/bin/sh\necho hi\n' >"$noexec"; chmod -x "$noexec"
run "$noexec" 2>/dev/null
check "a non-executable file exits 126, not errno" 126 $?
run : ; check "the : builtin runs and exits 0" 0 $?

# A Perl that is on PATH but cannot actually be used must not be picked by a plain "command -v perl": the helper
# probes with the same setpgrp call it depends on, so it treats that Perl as absent and still runs the command.
perl8_row() {
  local fakebin="$work/fakebin-item8"
  local fake="$fakebin/perl"
  mkdir -p "$fakebin"
  printf '#!/bin/sh\nexit 1\n' >"$fake"
  chmod +x "$fake"
  local rc
  (cd "$repo" && env PATH="$fakebin:$PATH" "$helper" true); rc=$?
  check "a Perl on PATH that cannot run still runs the command" 0 "$rc"
}
perl8_row

seen="$work/seen"
run sh -c 'printf "%s\n%s\n" "$HOME" "$TMPDIR" > "$0"; touch "$HOME/marker"' "$seen"
home_seen=$(sed -n 1p "$seen"); tmp_seen=$(sed -n 2p "$seen")
case $home_seen in "$repo"/.review/scratch/home.*) ok "HOME is inside the worktree";; *) bad "HOME is inside the worktree: $home_seen";; esac
case $tmp_seen in "$home_seen"/*) ok "TMPDIR is a subdirectory of HOME";; *) bad "TMPDIR is a subdirectory of HOME: $tmp_seen";; esac
if [ ! -e "$home_seen" ]; then ok "dir holding a file removed"; else bad "dir holding a file removed"; fi

fake_home="$work/fake-home"; mkdir -p "$fake_home/.local/share/mise" "$work/bare-home"
(cd "$repo" && env -u MISE_DATA_DIR HOME="$fake_home" "$helper" sh -c 'echo "$MISE_DATA_DIR" > "$0"' "$seen")
check "MISE_DATA_DIR defaults to the caller's real mise dir" "$fake_home/.local/share/mise" "$(cat "$seen")"
(cd "$repo" && env -u MISE_DATA_DIR HOME="$work/bare-home" "$helper" sh -c 'echo "${MISE_DATA_DIR-unset}" > "$0"' "$seen")
check "MISE_DATA_DIR stays unset when the caller has no mise dir" unset "$(cat "$seen")"
(cd "$repo" && MISE_DATA_DIR=/carried/in "$helper" sh -c 'echo "$MISE_DATA_DIR" > "$0"' "$seen")
check "MISE_DATA_DIR from the caller wins" /carried/in "$(cat "$seen")"

# MOGUI_RUNTIME_ROOT: the caller's value wins; the rendered fallback is the installed runtime root.
installed_runtime_root="{{RUNTIME_ROOT}}"
(cd "$repo" && MOGUI_RUNTIME_ROOT="$work" "$helper" sh -c 'echo "$MOGUI_RUNTIME_ROOT" > "$0"' "$seen")
check "MOGUI_RUNTIME_ROOT from the caller wins" "$work" "$(cat "$seen")"
(cd "$repo" && env -u MOGUI_RUNTIME_ROOT HOME="$fake_home" "$helper" sh -c 'echo "${MOGUI_RUNTIME_ROOT-unset}" > "$0"' "$seen")
case "$installed_runtime_root" in
  *'{{'*) check "an unrendered runtime placeholder stays unset" unset "$(cat "$seen")";;
  *) check "MOGUI_RUNTIME_ROOT defaults to the installed runtime root" "$installed_runtime_root" "$(cat "$seen")";;
esac
(cd "$repo" && MOGUI_RUNTIME_ROOT="$work/missing-runtime" "$helper" sh -c 'echo "${MOGUI_RUNTIME_ROOT-unset}" > "$0"' "$seen")
check "MOGUI_RUNTIME_ROOT stays unset when the selected directory is absent" unset "$(cat "$seen")"

printf 'piped' | run sh -c 'cat > "$0"' "$seen"
check "stdin reaches the command" piped "$(cat "$seen")"

# unset HOME: the mise fallback is skipped instead of aborting the helper.
(cd "$repo" && env -u HOME -u MISE_DATA_DIR "$helper" true); check "unset HOME still runs the command" 0 $?
check "dir removed after unset HOME" 0 "$(leftover)"

# A symlinked scratch base would put HOME outside the worktree, so the helper refuses it.
# symlink_row <link path inside the repository>
symlink_row() {
  local linked="$work/linked.$1" outside="$work/outside.$1" stderr_file="$work/symlink-error.$1"
  git init -q "$linked"; mkdir -p "$outside" "$(dirname "$linked/$2")"
  ln -s "$outside" "$linked/$2"
  (cd "$linked" && "$helper" true 2>"$stderr_file"); check "symlinked $2 refused with exit 2" 2 $?
  check "symlinked $2 reports the symlink refusal" \
    "with-scratch-home: $linked/$2 is a symlink; scratch must stay inside the worktree" \
    "$(cat "$stderr_file")"
  check "nothing created behind symlinked $2" 0 "$(find "$outside" -mindepth 1 | wc -l | tr -d ' ')"
}
symlink_row review .review
symlink_row scratch .review/scratch

# TERM during setup reaches the handler before any background pid exists.
prefork_row() {
  local hook="$work/prefork-hook" started="$work/started.prefork" err="$work/prefork.err" rc line
  line=$(grep -n -E '^mkdir "\$scratch(_tmp|/tmp)"' "$helper" | cut -d: -f1)
  [ -n "$line" ] || { bad "pre-fork row: no scratch setup line found"; return; }
  printf '%s\n' '[ "$1" = "'"$line"'" ] && kill -TERM "$2"' >"$hook"
  (cd "$repo" && env PREFORK_HOOK="$hook" PS4='$(sh "$PREFORK_HOOK" "$LINENO" "$$")' bash -x "$helper" sh -c 'touch "$0"' "$started" 2>"$err"); rc=$?
  check "TERM before the fork exits 143" 143 "$rc"
  check "dir removed after TERM before the fork" 0 "$(leftover)"
  if [ -e "$started" ]; then bad "TERM before the fork started the command"; else ok "TERM before the fork leaves the command unstarted"; fi
}
prefork_row

# Signal rows: the helper is signalled while its command sleeps, and the command's own child must not survive.
# set -m keeps the background job from starting with INT ignored, as a shell does for an async command without job control.
# signal_row <signal> <want exit>
signal_row() {
  local ready="$work/ready.$1" kid="$work/kid.$1" pid rc
  set -m
  (cd "$repo" && exec "$helper" sh -c 'sleep 30 & echo $! > "$1"; touch "$0"; wait' "$ready" "$kid") &
  pid=$!
  set +m
  for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || bad "$1 row: command never started"
  kill -"$1" "$pid"; wait "$pid"; rc=$?
  check "$1 exits $2" "$2" "$rc"
  check "dir removed after $1" 0 "$(leftover)"
  if kill -0 "$(cat "$kid")" 2>/dev/null; then bad "$1 leaves the command's child running"; kill "$(cat "$kid")" 2>/dev/null; else ok "$1 reaps the command's child"; fi
}
signal_row TERM 143
signal_row INT 130
# SIGHUP (a closed terminal or a dying parent) must stop the command like TERM, not run only the EXIT cleanup.
signal_row HUP 129

# A descendant that ignores TERM must be gone (KILL after the grace period) by the time the helper exits and scratch goes.
descendant_row() {
  local ready="$work/ready.desc" kid="$work/kid.desc" pid rc
  set -m
  (cd "$repo" && exec "$helper" sh -c 'sh -c "trap \"\" TERM; exec sleep 30" & echo $! > "$1"; touch "$0"; wait' "$ready" "$kid") &
  pid=$!
  set +m
  for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || bad "descendant row: command never started"
  kill -TERM "$pid"; wait "$pid"; rc=$?
  check "TERM exits 143 with a TERM-ignoring descendant" 143 "$rc"
  check "dir removed after TERM with a TERM-ignoring descendant" 0 "$(leftover)"
  if kill -0 "$(cat "$kid")" 2>/dev/null; then bad "a TERM-ignoring descendant outlives the helper"; kill -KILL "$(cat "$kid")" 2>/dev/null; else ok "a TERM-ignoring descendant is gone when the helper exits"; fi
}
descendant_row

# TERM that lands after the fork and before the pid is recorded still stops the command. The xtrace prompt of the line
# that starts the command sends the TERM, so the signal is pending exactly across that window.
prepid_row() {
  local kid="$work/kid.prepid" hook="$work/prepid-hook" rc line
  line=$(grep -n '^child=\$!$' "$helper" | cut -d: -f1)
  [ -n "$line" ] || { bad "pre-pid row: no line in the helper starts the command"; return; }
  printf '%s\n' \
    '[ "$1" = "'"$line"'" ] || exit 0' \
    'for _ in $(seq 100); do [ -s "$3" ] && break; sleep 0.05; done' \
    'kill -TERM "$2"' >"$hook"
  (cd "$repo" && env PREPID_HOOK="$hook" PREPID_KID="$kid" PS4='$(sh "$PREPID_HOOK" "$LINENO" "$$" "$PREPID_KID")' bash -x "$helper" sh -c 'echo $$ > "$0"; exec sleep 30' "$kid" 2>/dev/null); rc=$?
  check "TERM between fork and pid record exits 143" 143 "$rc"
  check "dir removed after TERM between fork and pid record" 0 "$(leftover)"
  sleep 1
  [ -s "$kid" ] || { bad "pre-pid row: command never recorded its pid"; return; }
  if kill -0 "$(cat "$kid")" 2>/dev/null; then bad "TERM between fork and pid record leaves the command running"; kill -KILL "$(cat "$kid")" 2>/dev/null; else ok "TERM between fork and pid record stops the command"; fi
}
prepid_row

# A signal before any background job exists must not abort the trap under set -u ($! unset). The xtrace prompt of the
# "set -m" line sends the TERM, which is before the command is forked.
nojob_row() {
  local hook="$work/nojob-hook" rc line
  line=$(grep -n '^set -m$' "$helper" | cut -d: -f1)
  [ -n "$line" ] || { bad "no-job row: no set -m line in the helper"; return; }
  printf '%s\n' '[ "$1" = "'"$line"'" ] && kill -TERM "$2"' >"$hook"
  (cd "$repo" && env NOJOB_HOOK="$hook" PS4='$(sh "$NOJOB_HOOK" "$LINENO" "$$")' bash -x "$helper" true 2>"$work/nojob.err"); rc=$?
  check "TERM before any background job exits 143" 143 "$rc"
  check "dir removed after TERM before any background job" 0 "$(leftover)"
  case $(cat "$work/nojob.err") in *"unbound variable"*) bad "TERM before any background job: $(tail -3 "$work/nojob.err")";; *) ok "TERM before any background job reports no unbound variable";; esac
}
nojob_row

# A signal that lands after "wait" returned, before the status is recorded, keeps the command's real status.
# The xtrace prompt of the "rc=$?" line sends the TERM, so it is pending exactly across that window.
latesignal_row() {
  local hook="$work/late-hook" rc line
  line=$(grep -n '^rc=\$?$' "$helper" | cut -d: -f1)
  [ -n "$line" ] || { bad "late-signal row: no line in the helper records the status"; return; }
  printf '%s\n' '[ "$1" = "'"$line"'" ] && kill -TERM "$2"' >"$hook"
  (cd "$repo" && env LATE_HOOK="$hook" PS4='$(sh "$LATE_HOOK" "$LINENO" "$$")' bash -x "$helper" sh -c 'exit 7' 2>/dev/null); rc=$?
  check "TERM after wait returns keeps the command's status" 7 "$rc"
  check "dir removed after TERM after wait returns" 0 "$(leftover)"
}
latesignal_row

# A test-only xtrace hook sends TERM after the command has exited and before the helper waits for its status.
# The marker and child pid make the window explicit: the child finished before the signal reaches set +m.
postexit_row() {
  local hook="$work/postexit-hook" marker="$work/postexit-marker" hook_error="$work/postexit-hook.err" rc line
  line=$(grep -n '^set +m$' "$helper" | tail -n 1 | cut -d: -f1)
  [ -n "$line" ] || { bad "post-exit row: no set +m line in the helper"; return; }
  printf '%s\n' \
    '[ "$1" = "'"$line"'" ] || exit 0' \
    'for _ in $(seq 500); do [ -s "$POSTEXIT_MARKER" ] && break; sleep 0.01; done' \
    '[ -s "$POSTEXIT_MARKER" ] || { echo "post-exit hook: marker was not observed within the bound" > "$POSTEXIT_ERROR"; exit 1; }' \
    'while kill -0 "$3" 2>/dev/null; do sleep 0.01; done' \
    'kill -TERM "$2"' >"$hook"
  (cd "$repo" && env POSTEXIT_HOOK="$hook" POSTEXIT_MARKER="$marker" POSTEXIT_ERROR="$hook_error" PS4='$(sh "$POSTEXIT_HOOK" "$LINENO" "$$" "$child")' bash -x "$helper" sh -c 'echo done > "$0"; exit 7' "$marker" 2>/dev/null); rc=$?
  if [ -s "$hook_error" ]; then
    bad "$(cat "$hook_error")"
  fi
  check "TERM after child exit before status assignment keeps exit 7" 7 "$rc"
  check "post-exit row observed child completion" 1 "$(test -s "$marker" && echo 1 || echo 0)"
  check "dir removed after TERM after child exit" 0 "$(leftover)"
}
postexit_row

# A group that survives KILL: the wait is bounded, one warning names the group, and scratch is left in place.
# KILL is made a no-op for the helper through an exported function, which stands in for a process stuck in the kernel.
survivor_row() {
  local ready="$work/ready.surv" pidfile="$work/pid.surv" err="$work/surv.err" pid rc gid
  set -m
  (cd "$repo" && kill() { case "$*" in *-KILL*) return 0;; esac; builtin kill "$@"; } && export -f kill &&
    exec "$helper" sh -c 'trap "" TERM; echo $$ > "$1"; touch "$0"; while :; do sleep 1; done' "$ready" "$pidfile" 2>"$err") &
  pid=$!
  set +m
  for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || bad "survivor row: command never started"
  gid=$(cat "$pidfile")
  kill -TERM "$pid"
  for _ in $(seq 150); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then bad "helper still waiting after the post-KILL cap"; kill -KILL "$pid" 2>/dev/null; fi
  wait "$pid"; rc=$?
  check "TERM exits 143 when the group survives KILL" 143 "$rc"
  check "scratch left in place when the group survives KILL" 1 "$(leftover)"
  case $(cat "$err") in *"process group $gid survived KILL"*) ok "warning names the surviving group";; *) bad "warning names the surviving group: $(cat "$err")";; esac
  [ "$(grep -c . "$err")" = 1 ] && ok "exactly one warning line" || bad "exactly one warning line: $(cat "$err")"
  kill -KILL -- "-$gid" 2>/dev/null
  rm -rf -- "$repo/.review/scratch"
}
survivor_row

# The KILL hook delays the real group termination, so the post-KILL wait must observe the group disappear before cleanup.
postkill_wait_row() {
  local ready="$work/ready.postkill" pidfile="$work/pid.postkill" err="$work/postkill.err" pid rc
  set -m
  (cd "$repo" && kill() {
    case "$*" in
      *-KILL*) (sleep 0.5; builtin kill -KILL -- "$3") & return 0;;
      *) builtin kill "$@";;
    esac
  } && export -f kill && exec "$helper" sh -c 'trap "" TERM; echo $$ > "$1"; touch "$0"; while :; do sleep 1; done' "$ready" "$pidfile" 2>"$err") &
  pid=$!
  set +m
  for _ in $(seq 100); do [ -e "$ready" ] && break; sleep 0.1; done
  [ -e "$ready" ] || bad "post-KILL wait row: command never started"
  kill -TERM "$pid"; wait "$pid"; rc=$?
  check "TERM exits 143 after delayed KILL" 143 "$rc"
  check "post-KILL wait removes scratch after delayed group death" 0 "$(leftover)"
  if [ -s "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    bad "post-KILL wait leaves the command running"
    kill -KILL "$(cat "$pidfile")" 2>/dev/null
  else
    ok "post-KILL wait reaps the delayed group"
  fi
}
postkill_wait_row

# TTY stdin test: a command reading stdin under a pseudo-terminal must not hang.
# Use python3 pty when available, skip otherwise (the test requirement is documented).
tty_stdin_row() {
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'skip %s\n' "TTY stdin test (python3 not available)"
    return
  fi

  local seen="$work/tty_stdin_seen"

  # Run the command under a pty; it reads a line from stdin.
  # pty.fork() makes the child a session leader with the slave as its controlling terminal (fd 0/1/2), which
  # pty.openpty()+fork()+setsid() alone does not: dup2 onto fd 0 only leaves no controlling terminal, and the
  # read() then hangs instead of failing cleanly.
  # The pty line discipline echoes whatever is written to the master back toward the master's own read side; a
  # reader that never drains that echo leaves the child's exit unnoticed by a plain waitpid for several seconds
  # on this host (measured), so the loop below drains the master instead of blocking on wait. The deadline bounds
  # a real hang (the pre-fix helper's read() that never returns) so it is reported as a failure instead of
  # hanging this test or the test runner.
  python3 - "$helper" "$seen" "$repo" <<'PYEOF'
import os, pty, select, signal, sys, time

helper, seen, repo = sys.argv[1], sys.argv[2], sys.argv[3]
DEADLINE = 2.0
KILL_GRACE = 1.0

try:
  pid, master = pty.fork()
except OSError:
  sys.exit(1)
if pid == 0:
  try:
    os.chdir(repo)
    os.execvp(helper, [helper, "sh", "-c", 'read line; echo read:$line > "$0"', seen])
  except Exception:
    pass
  os._exit(1)


def drain_until(deadline):
  reaped = None
  while time.monotonic() < deadline:
    remaining = deadline - time.monotonic()
    r, _, _ = select.select([master], [], [], max(0.0, min(0.1, remaining)))
    if r:
      try:
        os.read(master, 4096)
      except OSError:
        pass
    status = os.waitpid(pid, os.WNOHANG)
    if status != (0, 0):
      reaped = status
      break
  return reaped


time.sleep(0.05)
try:
  os.write(master, b"hello\n")
except OSError:
  pass

reaped = drain_until(time.monotonic() + DEADLINE)
if reaped is None:
  try:
    os.kill(pid, signal.SIGKILL)
  except OSError:
    pass
  reaped = drain_until(time.monotonic() + KILL_GRACE)

try:
  os.close(master)
except OSError:
  pass

sys.exit(0 if reaped is not None and reaped[1] == 0 else 1)
PYEOF

  local rc=$?
  if [ "$rc" -eq 0 ] && [ -s "$seen" ] && grep -q "read:" "$seen" 2>/dev/null; then
    ok "TTY stdin: command reads from pseudo-terminal"
  else
    bad "TTY stdin: command did not read from pseudo-terminal (exit $rc)"
  fi
  check "dir removed after TTY stdin test" 0 "$(leftover)"
}
tty_stdin_row

# PTY signal test rows: a signal must stop the wrapper without falling through to the TERM-grace wait on a pty.
# The budgets come from the helper's own timing constants, one variable each, so a slow runner's python start-up does not
# fail the row but a wrapper that waits out the grace still does. INT may spend its INT window; both signals then get the
# same fixed slack, which stays well below the grace (half of it). The python driver's deadline sits above the budget.
helper_tenths() { sed -n "s/^$1=\([0-9][0-9]*\)\([^0-9].*\)\{0,1\}\$/\1/p" "$real_helper" | head -n 1; }
stop_grace_tenths=$(helper_tenths STOP_GRACE_TENTHS)
int_window_tenths=$(helper_tenths INT_WINDOW_TENTHS)
case "$stop_grace_tenths$int_window_tenths" in
  ''|*[!0-9]*) bad "PTY signal budget: could not read STOP_GRACE_TENTHS and INT_WINDOW_TENTHS from the helper" ;;
esac
signal_slack_for() { echo $(( ($1 + 1) / 2 )); }
signal_slack_tenths=$(signal_slack_for "${stop_grace_tenths:-30}")
pty_budget_tenths() { if [ "$1" = INT ]; then echo $((${int_window_tenths:-5} + signal_slack_tenths)); else echo "$signal_slack_tenths"; fi; }

# Check each constant on its own so one missing value next to one present value is still caught.
unread_names() {
  local names=""
  case "$1" in ''|*[!0-9]*) names="STOP_GRACE_TENTHS" ;; esac
  case "$2" in ''|*[!0-9]*) names="${names:+$names }INT_WINDOW_TENTHS" ;; esac
  printf '%s' "$names"
}

# Proof rows for the budget-computation behaviours above; independent of the real helper's actual constants.
budget_source_row() {
  local dummy="$work/dummy-helper-budget-source" got saved
  printf 'STOP_GRACE_TENTHS=999\n' > "$dummy"
  saved="$helper"
  helper="$dummy"
  got=$(helper_tenths STOP_GRACE_TENTHS)
  helper="$saved"
  check "PTY signal budget reads STOP_GRACE_TENTHS from the real helper, not a HELPER override" "$stop_grace_tenths" "$got"
}
budget_source_row
check "a missing STOP_GRACE_TENTHS next to a present INT_WINDOW_TENTHS is named" STOP_GRACE_TENTHS "$(unread_names "" 5)"
check "a missing INT_WINDOW_TENTHS next to a present STOP_GRACE_TENTHS is named" INT_WINDOW_TENTHS "$(unread_names 30 "")"
check "signal slack for a 1-tenth grace does not truncate to zero" 1 "$(signal_slack_for 1)"
pty_signal_row() {
  local sig="$1" want_rc="$2"
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'skip %s\n' "PTY signal test (python3 not available)"
    return
  fi

  local ready="$work/ready.pty_$sig" child_file="$work/child.pty_$sig" rc child_pid budget_tenths budget deadline
  budget_tenths=$(pty_budget_tenths "$sig")
  budget=$(awk -v t="$budget_tenths" 'BEGIN { printf "%.1f", t / 10 }')
  deadline=$(awk -v t="$budget_tenths" 'BEGIN { printf "%.1f", t / 10 + 1.0 }')
  # A budget at or above the grace could not tell a prompt exit from waiting out the grace.
  if [ "$budget_tenths" -lt "${stop_grace_tenths:-0}" ]; then
    ok "PTY $sig: budget $budget s stays below the TERM grace (${stop_grace_tenths} tenths)"
  else
    bad "PTY $sig: budget $budget s is not below the TERM grace (${stop_grace_tenths:-unread} tenths)"
  fi
  # "python3 -" (script from stdin) with the arguments after it; without the leading "-" the first argument
  # (the helper's path) is taken as the script to run, so python3 fails parsing a bash script before
  # any of this row's logic runs. chdir lands in the throwaway repo, same as the stdin row, so the helper does
  # not refuse with "not inside a git worktree". The wait loop drains the pty master and bounds the wait the
  # same way the stdin row does, so a wrapper that never reacts to the signal fails this row instead of hanging
  # the test runner.
  python3 - "$helper" "$ready" "$sig" "$work" "$repo" "$child_file" "$deadline" <<'PYEOF'
import os, pty, select, signal, sys, time

helper, ready, sig, work, repo, child_file, deadline = sys.argv[1:]
DEADLINE = float(deadline)
KILL_GRACE = 1.0

try:
  pid, master = pty.fork()
except OSError:
  sys.exit(1)
if pid == 0:
  try:
    os.chdir(repo)
    os.execvp(helper, [helper, "sh", "-c", 'touch "$0"; (trap "" HUP; exec sleep 10) & echo $! > "$1"; wait', ready, child_file])
  except Exception:
    pass
  os._exit(1)


def drain_until(deadline):
  reaped = None
  while time.monotonic() < deadline:
    remaining = deadline - time.monotonic()
    r, _, _ = select.select([master], [], [], max(0.0, min(0.1, remaining)))
    if r:
      try:
        os.read(master, 4096)
      except OSError:
        pass
    status = os.waitpid(pid, os.WNOHANG)
    if status != (0, 0):
      reaped = status
      break
  return reaped


try:
  for _ in range(100):
    if os.path.exists(ready) and os.path.exists(child_file):
      break
    time.sleep(0.01)
  time.sleep(0.15)
  os.kill(pid, getattr(signal, "SIG" + sig))
  start = time.monotonic()
  reaped = drain_until(time.monotonic() + DEADLINE)
  if reaped is None:
    try:
      os.kill(pid, signal.SIGKILL)
    except OSError:
      pass
    reaped = drain_until(time.monotonic() + KILL_GRACE)
  if reaped is None:
    sys.exit(1)
  elapsed = time.monotonic() - start
  exitcode = os.waitstatus_to_exitcode(reaped[1])
  # Read before the master closes. The child ignores HUP: the helper is the session leader here, so its exit (and the
  # master closing) would otherwise hang up the child and hide whether the helper left it running.
  try:
    os.kill(int(open(child_file).read()), 0)
    child_alive = "1"
  except (OSError, ValueError):
    child_alive = "0"
  with open(work + "/pty_" + sig + ".alive", "w") as f:
    f.write(child_alive)
  with open(work + "/pty_" + sig + ".time", "w") as f:
    f.write(str(elapsed) + " " + str(exitcode))
except Exception:
  sys.exit(1)
finally:
  try:
    os.close(master)
  except OSError:
    pass
PYEOF

  rc=$?
  if [ "$rc" -eq 0 ] && [ -f "$work/pty_$sig.time" ]; then
    local elapsed got_rc ok_time
    elapsed=$(awk '{print $1}' "$work/pty_$sig.time")
    got_rc=$(awk '{print $2}' "$work/pty_$sig.time")
    check "PTY $sig exits $want_rc" "$want_rc" "$got_rc"
    ok_time=$(awk -v elapsed="$elapsed" -v budget="$budget" 'BEGIN { print (elapsed < budget) ? "1" : "0" }')
    [ "$ok_time" = "1" ] 2>/dev/null && ok "PTY $sig: wrapper exits within its budget ($elapsed s of $budget s)" || bad "PTY $sig: wrapper took $elapsed s (want <$budget s)"
  else
    bad "PTY $sig: test failed or timed out"
  fi
  check "scratch remains after PTY $sig test" 1 "$(leftover)"
  if [ -s "$child_file" ]; then
    child_pid=$(cat "$child_file")
    # What the helper did, sampled by the driver before the pty closed: on a terminal only the command pid is signalled,
    # so the command's own child was still running when the helper exited and scratch stays in place (checked above).
    check "PTY $sig leaves the command's child running when the helper exits" 1 "$(cat "$work/pty_$sig.alive" 2>/dev/null)"
    kill -KILL "$child_pid" 2>/dev/null
    for _ in $(seq 100); do
      kill -0 "$child_pid" 2>/dev/null || break
      sleep 0.01
    done
    if kill -0 "$child_pid" 2>/dev/null; then
      bad "PTY $sig child remains after this row's own KILL"
    fi
  else
    bad "PTY $sig descendant pid was not recorded"
  fi
  rm -rf -- "$repo/.review/scratch"
}
pty_signal_row TERM 143
pty_signal_row INT 130

# The PTY signal rows above measure elapsed time against a wall clock that a clock adjustment can move backwards.
elapsed_clock_row() {
  local wall="time${1:-.}time()"
  check "PTY signal elapsed time does not use the wall clock" 0 "$(grep -c -- "$wall" "$0")"
}
elapsed_clock_row .

# Shared driver for the rows below: runs argv under a fresh pty, optionally types Ctrl-C once the command is ready, and
# records the exit code and the pty output. usage: ptydrive.py <repo> <status> <output> <ready|-> <ctrlc|none> <argv...>
driver="$work/ptydrive.py"
cat > "$driver" <<'PYEOF'
import os, pty, select, sys, time

repo, status_file, output_file, ready, action = sys.argv[1:6]
argv = sys.argv[6:]
DEADLINE = 6.0

pid, master = pty.fork()
if pid == 0:
  try:
    os.chdir(repo)
    os.execvp(argv[0], argv)
  except Exception:
    pass
  os._exit(1)

data = bytearray()
if ready != "-":
  for _ in range(500):
    if os.path.exists(ready):
      break
    time.sleep(0.01)
  time.sleep(0.15)
  if action == "ctrlc":
    os.write(master, b"\x03")
reaped = None
end = time.monotonic() + DEADLINE
while reaped is None and time.monotonic() < end:
  r, _, _ = select.select([master], [], [], 0.1)
  if r:
    try:
      data.extend(os.read(master, 4096))
    except OSError:
      pass
  status = os.waitpid(pid, os.WNOHANG)
  if status != (0, 0):
    reaped = status
if reaped is None:
  os.kill(pid, 9)
  os.waitpid(pid, 0)
open(output_file, "wb").write(bytes(data))
open(status_file, "w").write("timeout" if reaped is None else str(os.waitstatus_to_exitcode(reaped[1])))
PYEOF

# Ctrl-C typed on the pty must reach the command: it is a reader that exits 42 on SIGINT and records that it saw one.
pty_ctrlc_row() {
  command -v python3 >/dev/null 2>&1 || { printf 'skip %s\n' "PTY Ctrl-C test (python3 not available)"; return; }
  local ready="$work/ready.ctrlc" marker="$work/marker.ctrlc" status="$work/status.ctrlc" out="$work/out.ctrlc"
  python3 "$driver" "$repo" "$status" "$out" "$ready" ctrlc "$helper" sh -c \
    'trap "echo saw-int > \"\$1\"; exit 42" INT; touch "$0"; while :; do sleep 0.1; done' "$ready" "$marker"
  check "PTY Ctrl-C reaches the command" saw-int "$(cat "$marker" 2>/dev/null)"
  check "PTY Ctrl-C ends the helper with the command's own status" 42 "$(cat "$status")"
  rm -rf -- "$repo/.review/scratch"
}
pty_ctrlc_row

# A TERM that lands after the command already exited, with terminal stdin, keeps the command's status, signals nothing,
# and removes scratch. The xtrace prompt of the "set +m" after the fork waits for the exit and then sends the TERM.
pty_postexit_row() {
  command -v python3 >/dev/null 2>&1 || { printf 'skip %s\n' "PTY post-exit test (python3 not available)"; return; }
  local hook="$work/pty-postexit-hook" marker="$work/pty-postexit-marker" status="$work/status.ptypost" out="$work/out.ptypost" line
  line=$(grep -n '^set +m$' "$helper" | tail -n 1 | cut -d: -f1)
  [ -n "$line" ] || { bad "PTY post-exit row: no set +m line in the helper"; return; }
  printf '%s\n' \
    '[ "$1" = "'"$line"'" ] || exit 0' \
    'for _ in $(seq 500); do [ -s "$POSTEXIT_MARKER" ] && break; sleep 0.01; done' \
    'while kill -0 "$3" 2>/dev/null; do sleep 0.01; done' \
    'kill -TERM "$2"' >"$hook"
  python3 "$driver" "$repo" "$status" "$out" - none env POSTEXIT_HOOK="$hook" POSTEXIT_MARKER="$marker" \
    PS4='$(sh "$POSTEXIT_HOOK" "$LINENO" "$$" "$child")' bash -x "$helper" sh -c 'echo done > "$0"; exit 7' "$marker"
  check "PTY TERM after the command exited keeps exit 7" 7 "$(cat "$status")"
  check "PTY TERM after the command exited removes scratch" 0 "$(leftover)"
  case $(cat "$out") in *"may have live descendants"*) bad "PTY TERM after the command exited warns about descendants";; *) ok "PTY TERM after the command exited warns about nothing";; esac
  rm -rf -- "$repo/.review/scratch"
}
pty_postexit_row

# A direct TERM to the helper with terminal stdin must leave scratch in place while a command child remains alive.
# Keep this row last so its intentionally retained scratch can be inspected without affecting later cleanup checks.
pty_descendant_row() {
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'skip %s\n' "PTY descendant cleanup test (python3 not available)"
    return
  fi

  local home_file="$work/pty_descendant_home" child_file="$work/pty_descendant_child"
  local output_file="$work/pty_descendant_output" status_file="$work/pty_descendant_status"
  python3 - "$helper" "$home_file" "$child_file" "$output_file" "$status_file" "$repo" <<'PYEOF'
import os, pty, select, signal, sys, time

helper, home_file, child_file, output_file, status_file, repo = sys.argv[1:]
DEADLINE = 8.0
KILL_GRACE = 1.0

try:
  pid, master = pty.fork()
except OSError:
  sys.exit(1)
if pid == 0:
  try:
    os.chdir(repo)
    command = "trap \"\" TERM; printf \"%s\\n\" \"$HOME\" > \"$0\"; sh -c 'trap \"\" TERM HUP; exec sleep 30' & echo $! > \"$1\"; wait"
    os.execvp(helper, [helper, "sh", "-c", command, home_file, child_file])
  except Exception:
    pass
  os._exit(1)


data = bytearray()


def drain_until(deadline):
  reaped = None
  while time.monotonic() < deadline:
    remaining = deadline - time.monotonic()
    readable, _, _ = select.select([master], [], [], max(0.0, min(0.1, remaining)))
    if readable:
      try:
        data.extend(os.read(master, 4096))
      except OSError:
        pass
    status = os.waitpid(pid, os.WNOHANG)
    if status != (0, 0):
      reaped = status
      break
  return reaped


try:
  for _ in range(100):
    if os.path.exists(home_file) and os.path.exists(child_file):
      break
    time.sleep(0.01)
  os.kill(pid, signal.SIGTERM)
  reaped = drain_until(time.monotonic() + DEADLINE)
  if reaped is None:
    try:
      os.kill(pid, signal.SIGKILL)
    except OSError:
      pass
    reaped = drain_until(time.monotonic() + KILL_GRACE)
  with open(output_file, "wb") as output:
    output.write(data)
  if reaped is not None:
    with open(status_file, "w") as status:
      status.write(str(os.waitstatus_to_exitcode(reaped[1])))
except Exception:
  sys.exit(1)
finally:
  try:
    os.close(master)
  except OSError:
    pass
PYEOF

  local rc=$? got_rc child_pid scratch_dir
  if [ "$rc" -eq 0 ] && [ -s "$status_file" ]; then
    got_rc=$(cat "$status_file")
    check "PTY descendant TERM exits 143" 143 "$got_rc"
  else
    bad "PTY descendant TERM test failed or timed out"
  fi
  if [ -s "$home_file" ]; then
    scratch_dir=$(cat "$home_file")
    case "$scratch_dir" in
      "$repo"/.review/scratch/home.*) ok "PTY descendant scratch path is inside the worktree";;
      *) bad "PTY descendant scratch path is inside the worktree: $scratch_dir";;
    esac
  else
    bad "PTY descendant row: command never recorded HOME"
  fi
  if [ -s "$child_file" ]; then
    child_pid=$(cat "$child_file")
    if kill -0 "$child_pid" 2>/dev/null; then
      ok "PTY descendant remains alive after helper TERM"
      kill -KILL "$child_pid" 2>/dev/null
    else
      bad "PTY descendant did not remain alive after helper TERM"
    fi
  else
    bad "PTY descendant row: command never recorded its child pid"
  fi
  if [ -n "${scratch_dir:-}" ] && grep -Fq "leaving $scratch_dir in place" "$output_file" 2>/dev/null; then
    ok "PTY descendant warning names retained scratch"
  else
    bad "PTY descendant warning names retained scratch: $(cat "$output_file" 2>/dev/null)"
  fi
  check "scratch remains after PTY descendant TERM" 1 "$(leftover)"
}
pty_descendant_row

[ "$fail" = 0 ] && echo "with-scratch-home tests passed"
exit "$fail"
