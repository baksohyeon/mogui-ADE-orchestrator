#!/usr/bin/env bash
# Rows for scripts/hooks/seat-peer-warn.sh against a fake ps, a fake lsof and a fake /proc.
# HOOK_OVERRIDE points the same rows at a mutated copy of the wrapper; PY_OVERRIDE at a mutated seat_peer_warn.py;
# TREE_OVERRIDE at a mutated process_tree.py (a mutant must fail at least one row).
set -u

S="$(cd "$(dirname "$0")" && pwd)"
HOOK_SRC="${HOOK_OVERRIDE:-$S/hooks/seat-peer-warn.sh}"
PY_SRC="${PY_OVERRIDE:-$S/hooks/seat_peer_warn.py}"
TREE_SRC="${TREE_OVERRIDE:-$S/lib/process_tree.py}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
F=0
ok() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; F=1; }

BIN="$T/bin"
FAKE="$T/fake"
FIRE="$T/fire.jsonl"
PROC="$T/proc"
TREE_DST="$T/ops/scripts/lib/process_tree.py"
STALL_LIMIT_SECONDS=20   # the hook is cancelled at 30 s; a stall must print well before that
STALL_SLEEP_SECONDS=60

# The hook finds lib/process_tree.py and the python helper relative to itself: build a miniature ops tree.
mkdir -p "$T/ops/scripts/hooks" "$T/ops/scripts/lib" "$BIN" "$T/home" "$PROC"
cp "$TREE_SRC" "$TREE_DST"
cp "$HOOK_SRC" "$T/ops/scripts/hooks/seat-peer-warn.sh"
cp "$PY_SRC" "$T/ops/scripts/hooks/seat_peer_warn.py"
HOOK="$T/ops/scripts/hooks/seat-peer-warn.sh"

# Fake ps: the table form and the `-o pid=,lstart= -p` form. Fake lsof: -Fpn rows for the asked pids.
cat > "$BIN/ps" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_PS_FAIL:-}" = 1 ] && { echo "ps: boom" >&2; exit 1; }
case "$*" in
  *lstart*) while IFS=$'\t' read -r pid when; do
              case ",${*: -1}," in *",$pid,"*) printf '%s %s\n' "$pid" "$when" ;; esac
            done < "$FAKE_DIR/lstart" ;;
  *) [ -n "${FAKE_PS_SLEEP:-}" ] && exec sleep "$FAKE_PS_SLEEP"
     cat "$FAKE_DIR/table" ;;
esac
EOF
cat > "$BIN/lsof" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_LSOF_FAIL:-}" = 1 ] && { echo "lsof: boom" >&2; exit "${FAKE_LSOF_FAIL_CODE:-2}"; }
[ -n "${FAKE_LSOF_SLEEP:-}" ] && exec sleep "$FAKE_LSOF_SLEEP"
echo "$*" >> "$FAKE_DIR/lsof-calls"
while IFS=$'\t' read -r pid cwd; do
  case ",$3," in *",$pid,"*) printf 'p%s\nfcwd\nn%s\n' "$pid" "$cwd" ;; esac
done < "$FAKE_DIR/cwds"
exit "${FAKE_LSOF_EXIT:-0}"
EOF
chmod +x "$BIN/ps" "$BIN/lsof"

ROOT="$T/seat root"   # a space in the root path is a row of its own
mkdir -p "$ROOT" "$ROOT/.orca/worktrees/w"
ROOT_REAL="$(cd "$ROOT" && pwd -P)"
WT_REAL="$(cd "$ROOT/.orca/worktrees/w" && pwd -P)"
SELF=103

# Base tree: 40 claude (ancestor) > 50 app > 100 this master claude > 101 bash > 102 hook bash > 103 self.
base_table() {
  cat <<EOF
40 1 ?? claude --some-ancestor
50 40 ?? /Applications/Orca.app/Contents/MacOS/Orca
100 50 s001 claude --model x
101 100 s001 -zsh
102 101 s001 bash seat-peer-warn.sh
$SELF 102 s001 python3 seat_peer_warn.py
EOF
}
base_cwds() { printf '40\t%s\n100\t%s\n' "$ROOT_REAL" "$ROOT_REAL"; }
base_lstart() { printf '100\tMon Dec 22 09:00:00 2026\n'; }

# Every row runs against a fake /proc root, never the host's (a Linux host would answer from its own /proc and skip the fake lsof).
# PROC_MODE: absent (default, no /proc, lsof answers), empty (a /proc where no read works, lsof answers),
# populated (a /proc holding every fake pid from the cwds file, lsof is not needed). Rows about lsof itself pass NO_PROC.
PROC_MODE="${PROC_MODE:-absent}"
NO_PROC="$T/no-proc-here"
case "$PROC_MODE" in
  absent) ROWS_PROC="$NO_PROC" ;;
  empty | populated) ROWS_PROC="$PROC" ;;
  *) echo "PROC_MODE must be absent, empty or populated"; exit 2 ;;
esac
echo "test-seat-peer-warn: fake proc root mode $PROC_MODE"

fill_proc() { # rebuild $PROC from the cwds file when PROC_MODE=populated
  rm -rf "$PROC"; mkdir -p "$PROC"
  [ "$PROC_MODE" = populated ] || return 0
  while IFS=$'\t' read -r pid cwd; do
    [ -n "$pid" ] && { mkdir -p "$PROC/$pid"; ln -sfn "$cwd" "$PROC/$pid/cwd"; }
  done < "$FAKE/cwds"
}

setup() { # table_extra cwds_extra lstart_extra
  mkdir -p "$FAKE"; rm -f "$FAKE/lsof-calls" "$FIRE"
  { base_table; printf '%s' "$1"; } > "$FAKE/table"
  { base_cwds; printf '%s' "$2"; } > "$FAKE/cwds"
  { base_lstart; printf '%s' "$3"; } > "$FAKE/lstart"
  fill_proc
}
run_hook() { # extra env...
  (cd "$ROOT" && env -i PATH="$BIN:$PATH" HOME="$T/home" MOGUI_HOOK_FIRE_LOG="$FIRE" \
    CLAUDE_PROJECT_DIR="$ROOT" FAKE_DIR="$FAKE" MOGUI_SEAT_PEER_SELF_PID="$SELF" MOGUI_SEAT_PEER_PROC="$ROWS_PROC" "$@" bash "$HOOK"; echo "rc=$?")
}
last_verdict() { sed -n 's/.*"verdict":"\([a-z]*\)".*/\1/p' "$FIRE" | tail -1; }
lines() { grep -v '^rc=0$' <<<"$1"; }
expect_silent() { # label out
  grep -q '^rc=0$' <<<"$2" || { fail "$1: exit was not 0: $2"; return; }
  [ -z "$(lines "$2")" ] && [ "$(last_verdict)" = pass ] && ok "$1: silent, verdict pass" || fail "$1: printed [$(lines "$2")] verdict $(last_verdict)"
}
expect_line() { # label out pattern [count]
  grep -q '^rc=0$' <<<"$2" || { fail "$1: exit was not 0: $2"; return; }
  [ "$(lines "$2" | wc -l | tr -d ' ')" = "${4:-1}" ] || { fail "$1: wanted ${4:-1} line(s): $2"; return; }
  grep -qF -- "$3" <<<"$2" && [ "$(last_verdict)" = warn ] && ok "$1: $3" || fail "$1: missing '$3' (verdict $(last_verdict)): $2"
}
peer_row() { # label command resume_text
  setup "200 50 s009 $2
" "200	$ROOT_REAL
" "200	$PEER_START
"
  expect_line "$1" "$(run_hook)" "pid 200 tty s009 started $PEER_START $3 at $ROOT_REAL"
}

PEER_START='Mon Dec 22 09:39:45 2026'

setup "" "" ""
expect_silent "no peer" "$(run_hook)"

setup "200 50 s009 claude --resume 3f2a9c1e-1111-2222-3333-444455556666
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "peer with --resume" "$(run_hook)" "[seat-peer] pid 200 tty s009 started $PEER_START resume 3f2a9c1e-1111-2222-3333-444455556666 at $ROOT_REAL; this session pid 100 started Mon Dec 22 09:00:00 2026"

# What the line says about --resume, one row per spelling.
peer_row "peer without --resume" "claude --model x" "no --resume"
peer_row "--resume with no id" "claude --resume" "--resume (no id)"
peer_row "--resume then a flag" "claude --resume --model x" "--resume (no id)"
peer_row "-r <id>" "claude -r abc" "resume abc"
peer_row "--resume=<id>, absolute argv[0]" "/opt/tools/claude --resume=abc" "resume abc"
peer_row "-r inside a -p prompt is not a flag" "claude -p grep -r foo" "no --resume before -p"
peer_row "argv[0] only: ps shows no arguments" "claude" "no arguments shown by ps"
peer_row "version fixture: --resume after another flag" "claude --model x --resume 2.1.348" "resume 2.1.348"
peer_row "argv[0] with a space in its path" "/x/My Tools/claude --resume abc" "resume abc"

# The executable file name is a version number while argv[0] stays claude (lsof -c claude would miss it); a versioned argv[0] is not claude.
setup "200 50 s009 /opt/tools/2.1.348 --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_silent "argv[0] not claude is not a peer" "$(run_hook)"

setup "" "" ""
out="$(run_hook)"; expect_silent "own claude (pid 100) and ancestor claude (pid 40) at the root" "$out"

setup "110 101 s001 claude -p hello
" "110	$ROOT_REAL
" "110	x
"
expect_silent "descendant claude -p at the root" "$(run_hook)"

setup "200 50 s009 claude --resume abc
" "200	$WT_REAL
" "200	$PEER_START
"
expect_silent "claude in a worktree below the root" "$(run_hook)"

setup "200 50 s009 claude --resume abc
201 50 s010 claude --model x
" "200	$ROOT_REAL
201	$ROOT_REAL
" "200	$PEER_START
201	$PEER_START
"
out="$(run_hook)"
expect_line "two peers print two lines" "$out" "pid 201" 2
[ "$(lines "$out" | grep -c '^\[seat-peer\] pid 200 ')" = 1 ] && [ "$(lines "$out" | grep -c '^\[seat-peer\] pid 201 ')" = 1 ] \
  && ok "two peers: pid 200 and pid 201 each on their own line" || fail "two peers: both pids must appear once each: $out"

# No agent-looking ancestor: the printed session is the parent that own_session_pids treats as the master (62), not the hook's own pid.
setup "" "" ""
printf '60 1 ?? /Applications/Orca.app/Contents/MacOS/Orca\n62 60 s002 -zsh\n63 62 s002 python3 seat_peer_warn.py\n200 60 s009 claude --resume abc\n' > "$FAKE/table"
printf '200\t%s\n' "$ROOT_REAL" > "$FAKE/cwds"
printf '62\tMon Dec 22 08:00:00 2026\n200\t%s\n' "$PEER_START" > "$FAKE/lstart"
expect_line "no agent ancestor falls back to the parent" "$(run_hook MOGUI_SEAT_PEER_SELF_PID=63)" "this session pid 62 started Mon Dec 22 08:00:00 2026"

# A claude running as PID 1 (a container entrypoint) is this session's master, not a peer.
setup "" "" ""
printf '1 0 ?? claude --model x\n2 1 ?? bash seat-peer-warn.sh\n3 2 ?? python3 seat_peer_warn.py\n' > "$FAKE/table"
printf '1\t%s\n' "$ROOT_REAL" > "$FAKE/cwds"
: > "$FAKE/lstart"
expect_silent "claude as PID 1 is the session, not a peer" "$(run_hook MOGUI_SEAT_PEER_SELF_PID=3)"

setup "200 50 s009 claude --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
run_hook MOGUI_SEAT_PEER_PROC="$NO_PROC" >/dev/null
[ "$(wc -l < "$FAKE/lsof-calls" | tr -d ' ')" = 1 ] && ! grep -q '[ ,]40[ ,]\|,100\|100,\|-p 100 ' "$FAKE/lsof-calls" \
  && ok "one lsof call, only claude pids outside the own tree" || fail "lsof calls: $(cat "$FAKE/lsof-calls")"

# Linux: cwd comes from /proc and lsof is not called. The fake cwds file does not list pid 200, so only /proc can find it.
setup "200 50 s009 claude --resume abc
" "" "200	$PEER_START
"
mkdir -p "$PROC/200"; ln -sfn "$ROOT_REAL" "$PROC/200/cwd"
expect_line "cwd read from /proc" "$(run_hook MOGUI_SEAT_PEER_PROC="$PROC")" "pid 200 tty s009 started $PEER_START resume abc at $ROOT_REAL"
[ ! -e "$FAKE/lsof-calls" ] && ok "/proc present: lsof not called" || fail "lsof was called although /proc answered"
rm -rf "$PROC/200"

# lsof exit 1 with rows is a pid that ended between the two calls; exit 1 with nothing is a failed measurement.
setup "200 50 s009 claude --resume abc
201 50 s010 claude --resume def
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "lsof exit 1 with partial rows keeps the rows" "$(run_hook MOGUI_SEAT_PEER_PROC="$NO_PROC" FAKE_LSOF_EXIT=1)" "pid 200 "
setup "200 50 s009 claude --resume abc
" "" "200	$PEER_START
"
expect_line "lsof exit 1 with no rows is not measured" "$(run_hook MOGUI_SEAT_PEER_PROC="$NO_PROC" FAKE_LSOF_EXIT=1)" "the seat was not measured (lsof exited 1"

setup "" "" ""
expect_line "ps failing" "$(run_hook FAKE_PS_FAIL=1)" "the seat was not measured (ps exited"
setup "200 50 s009 claude --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "lsof failing" "$(run_hook MOGUI_SEAT_PEER_PROC="$NO_PROC" FAKE_LSOF_FAIL=1)" "the seat was not measured (lsof exited 2"
# A tool that ran and exited 127 is an exit code, not "did not start".
expect_line "lsof exiting 127 is an exit code" "$(run_hook MOGUI_SEAT_PEER_PROC="$NO_PROC" FAKE_LSOF_FAIL=1 FAKE_LSOF_FAIL_CODE=127)" "the seat was not measured (lsof exited 127"

# Linux: a /proc where no cwd can be read (hidepid, a container) must fall back to lsof, and say so when lsof fails too.
EMPTY_PROC="$T/empty-proc"; mkdir -p "$EMPTY_PROC"
setup "200 50 s009 claude --resume abc
" "200	$ROOT_REAL
" "200	$PEER_START
"
expect_line "unreadable /proc falls back to lsof" "$(run_hook MOGUI_SEAT_PEER_PROC="$EMPTY_PROC")" "pid 200 tty s009 started $PEER_START resume abc at $ROOT_REAL"
[ -e "$FAKE/lsof-calls" ] && ok "unreadable /proc: lsof was called" || fail "unreadable /proc: lsof was not called"
expect_line "unreadable /proc and lsof failing is not measured" "$(run_hook MOGUI_SEAT_PEER_PROC="$EMPTY_PROC" FAKE_LSOF_FAIL=1)" "the seat was not measured (lsof exited 2"

# argv[0] only: a later argument that names claude does not make a peer, and does not erase a real --resume.
setup "200 50 s009 python3 ./claude --help
201 50 s010 /usr/bin/python3 /opt/tools/claude --model x
" "200	$ROOT_REAL
201	$ROOT_REAL
" "200	$PEER_START
201	$PEER_START
"
expect_silent "claude as a later argument is not a peer" "$(run_hook)"
peer_row "a later argument holding claude keeps --resume" "claude --resume abc --add-dir /x/claude y" "resume abc"
peer_row "a later bare claude word keeps --resume" "claude -r abc claude" "resume abc"

# Claude Code drops the output of a UserPromptSubmit hook after 30 s: a stalled tool must still print the line before that.
STARTED=$SECONDS
out="$(run_hook MOGUI_SEAT_PEER_PROC="$NO_PROC" FAKE_LSOF_SLEEP=$STALL_SLEEP_SECONDS)"
[ $((SECONDS - STARTED)) -lt "$STALL_LIMIT_SECONDS" ] && ok "stalled lsof answered in $((SECONDS - STARTED)) s" || fail "stalled lsof took $((SECONDS - STARTED)) s"
expect_line "stalled lsof" "$out" "the seat was not measured (lsof did not start or timed out"
STARTED=$SECONDS
out="$(run_hook FAKE_PS_SLEEP=$STALL_SLEEP_SECONDS)"
[ $((SECONDS - STARTED)) -lt "$STALL_LIMIT_SECONDS" ] && ok "stalled ps answered in $((SECONDS - STARTED)) s" || fail "stalled ps took $((SECONDS - STARTED)) s"
expect_line "stalled ps" "$out" "the seat was not measured (ps did not start or timed out"

# The wrapper's own fallback: python missing, and a helper that raises.
setup "" "" ""
expect_line "python missing" "$(run_hook MOGUI_PYTHON=/nonexistent)" "the seat was not measured (the peer check exited 127)"
printf 'raise RuntimeError("boom")\n' > "$TREE_DST"
expect_line "helper raises" "$(run_hook)" "the seat was not measured (RuntimeError: boom)"
cp "$TREE_SRC" "$TREE_DST"

# The session kind in the fire log follows the working directory, like every sibling hook.
setup "" "" ""
mkdir -p "$ROOT/docs"; : > "$ROOT/docs/MASTER-OPERATIONS.md"
run_hook >/dev/null
grep -q '"session_kind":"master"' "$FIRE" && ok "fire log: session_kind master from \$PWD" || fail "fire log session_kind: $(cat "$FIRE")"

grep -q '"hook":"seat-peer-warn"' "$FIRE" && ok "fire log names the hook" || fail "fire log row missing"

[ "$F" = 0 ] && echo "test-seat-peer-warn: all rows passed" || echo "test-seat-peer-warn: FAILED"
exit "$F"
